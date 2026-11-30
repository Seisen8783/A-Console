import AppKit
import CryptoKit
import Foundation
import Security

private enum RemoteSecrets {
    static func load(_ name: String) throws -> Data? {
        var value: CFTypeRef?
        let status = SecItemCopyMatching([kSecClass: kSecClassGenericPassword,
            kSecAttrService: "com.unreal.console.friend-service", kSecAttrAccount: name,
            kSecReturnData: true] as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw ProfileError.keychain(status) }
        return value as? Data
    }
    static func save(_ name: String, _ data: Data) throws {
        let query = [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.unreal.console.friend-service",
                     kSecAttrAccount: name] as CFDictionary
        let updated = SecItemUpdate(query, [kSecValueData: data] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw ProfileError.keychain(updated) }
        let result = SecItemAdd([kSecClass: kSecClassGenericPassword,
            kSecAttrService: "com.unreal.console.friend-service", kSecAttrAccount: name,
            kSecValueData: data] as CFDictionary, nil)
        guard result == errSecSuccess else { throw ProfileError.keychain(result) }
    }
}

private extension Data {
    var urlBase64: String { base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}

struct MacDeviceIdentity {
    private let key: SecureEnclave.P256.Signing.PrivateKey
    init() throws {
        guard SecureEnclave.isAvailable else { throw ProfileError.invalid }
        if let saved = try RemoteSecrets.load("device-identity-v1") {
            key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: saved)
        } else {
            var accessError: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                                               .privateKeyUsage, &accessError) else { throw ProfileError.invalid }
            key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
            try RemoteSecrets.save("device-identity-v1", key.dataRepresentation)
        }
    }
    var publicJWK: [String: String] {
        let bytes = key.publicKey.x963Representation
        return ["kty": "EC", "crv": "P-256", "x": bytes.subdata(in: 1..<33).urlBase64,
                "y": bytes.subdata(in: 33..<65).urlBase64]
    }
    func sign(_ text: String) throws -> String { try key.signature(for: Data(text.utf8)).rawRepresentation.urlBase64 }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor
final class FriendActivation: ObservableObject {
    static let shared = FriendActivation()
    @Published private(set) var status = "未激活"
    private struct Pending {
        let invitation: FriendInvitation
        let verifier: String
        let state: String
        let expires: Date
    }
    private var pending: Pending?
    private struct Grant: Codable {
        let id: String
        let origin: URL
    }
    private func random() -> String { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).urlBase64 } }
    private func account(_ invitation: FriendInvitation) -> String {
        "grant-" + SHA256.hash(data: Data(invitation.sealedInvitation.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func cancel() { pending = nil; status = "未激活" }
    func hasGrant(_ invitation: FriendInvitation) -> Bool {
        guard let data = try? RemoteSecrets.load(account(invitation)) else { return false }
        return (try? JSONDecoder().decode(Grant.self, from: data)) != nil
    }
    func begin(_ invitation: FriendInvitation) {
        do {
            try invitation.validate()
            if hasGrant(invitation) { status = "已绑定此 Mac；公网连接待配置"; return }
            let identity = try MacDeviceIdentity(), verifier = random(), state = random()
            let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).urlBase64
            let jwk = try JSONSerialization.data(withJSONObject: identity.publicJWK)
            var fragment = URLComponents()
            fragment.queryItems = [URLQueryItem(name: "invitation", value: invitation.sealedInvitation),
                URLQueryItem(name: "challenge", value: challenge), URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "publicKey", value: String(decoding: jwk, as: UTF8.self))]
            var url = URLComponents(url: invitation.enrollmentURL, resolvingAgainstBaseURL: false)!
            url.percentEncodedFragment = fragment.percentEncodedQuery
            pending = Pending(invitation: invitation, verifier: verifier, state: state, expires: Date().addingTimeInterval(300))
            guard let address = url.url, NSWorkspace.shared.open(address) else { throw ProfileError.invalid }
            status = "请在浏览器用受邀邮箱登录，完成后返回 A Console"
        } catch { pending = nil; status = "无法准备激活，请检查配置文件及本机钥匙串权限" }
    }
    func callback(_ url: URL) {
        guard url.scheme == "aconsole", url.host == "activate", let p = pending,
              p.expires > Date(), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = parts.queryItems else { return }
        // Reject duplicates rather than letting a callback choose its own precedence.
        guard Set(items.map(\.name)).count == items.count else { return }
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        guard values["state"] == p.state, let code = values["code"], code.count <= 100,
              let id = values["grantId"], UUID(uuidString: id) != nil else { return }
        pending = nil
        status = "正在验证 Mac 绑定"
        Task {
            do {
                let identity = try MacDeviceIdentity()
                var origin = URLComponents(url: p.invitation.enrollmentURL, resolvingAgainstBaseURL: false)!
                origin.path = ""; origin.query = nil; origin.fragment = nil
                let base = origin.url!
                let body: [String: String] = ["grantId": id, "code": code, "verifier": p.verifier,
                    "signature": try identity.sign("\(id).\(code).\(p.verifier)")]
                var request = URLRequest(url: base.appendingPathComponent("v1/exchange"))
                request.httpMethod = "POST"; request.timeoutInterval = 20
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONEncoder().encode(body)
                let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
                defer { session.invalidateAndCancel() }
                let (data, response) = try await session.data(for: request)
                guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                      data.count < 16384,
                      let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      result["id"] as? String == id, result["state"] as? String == "bound" else { throw ProfileError.invalid }
                try RemoteSecrets.save(account(p.invitation), JSONEncoder().encode(Grant(id: id, origin: base)))
                status = "已绑定此 Mac；公网连接待配置"
            } catch { status = "激活未完成。请确认网络、受邀邮箱与服务端授权状态" }
        }
    }
}

struct RemoteRuntimeConfiguration: Decodable {
    let publicOrigin: URL
    let accessAud: String
    let accessTeamDomain: String
    let email: String
    let tunnelToken: String
    let leaseExpires: Double
    func validate() throws {
        guard publicOrigin.scheme == "https", publicOrigin.host != nil, publicOrigin.port == nil,
              publicOrigin.user == nil, publicOrigin.password == nil, publicOrigin.query == nil,
              publicOrigin.fragment == nil, publicOrigin.path.isEmpty || publicOrigin.path == "/",
              accessTeamDomain.range(of: "^[a-z0-9-]+\\.cloudflareaccess\\.com$", options: .regularExpression) != nil,
              !accessAud.isEmpty, accessAud.count <= 256, !email.isEmpty,
              !tunnelToken.isEmpty, tunnelToken.count < 16384,
              leaseExpires > Date().timeIntervalSince1970, leaseExpires <= Date().timeIntervalSince1970 + 330
        else { throw ProfileError.invalid }
    }
}

extension FriendActivation {
    func runtime(for invitation: FriendInvitation, port: Int) async throws -> RemoteRuntimeConfiguration {
        guard let stored = try RemoteSecrets.load(account(invitation)) else { throw ProfileError.invalid }
        let grant = try JSONDecoder().decode(Grant.self, from: stored), identity = try MacDeviceIdentity()
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        func post(_ path: String, _ body: [String: Any]) async throws -> Data {
            var r = URLRequest(url: grant.origin.appendingPathComponent(path))
            r.httpMethod = "POST"; r.timeoutInterval = 60
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await session.data(for: r)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 65536 else { throw ProfileError.invalid }
            return data
        }
        let timestamp = Int(Date().timeIntervalSince1970), clientNonce = random()
        let challengeData = try await post("v1/challenge", ["grantId": grant.id, "timestamp": timestamp,
            "clientNonce": clientNonce, "signature": identity.sign("\(grant.id).challenge.\(timestamp).\(clientNonce)")])
        guard let result = try JSONSerialization.jsonObject(with: challengeData) as? [String: Any],
              let nonce = result["nonce"] as? String, nonce.count == 43 else { throw ProfileError.invalid }
        let data = try await post("v1/refresh", ["grantId": grant.id, "nonce": nonce,
            "signature": identity.sign("\(grant.id).\(nonce)"), "port": port])
        let config = try JSONDecoder().decode(RemoteRuntimeConfiguration.self, from: data)
        try config.validate()
        return config
    }
}
