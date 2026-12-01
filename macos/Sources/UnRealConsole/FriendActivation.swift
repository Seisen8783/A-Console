import AppKit
import CryptoKit
import Foundation
import LocalAuthentication
import Security


private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor
final class FriendActivation: ObservableObject {
    static let shared = FriendActivation()
    @Published private(set) var status = "未激活"
    @Published private(set) var activating = false
    @Published private(set) var knownGrants: Set<String> = []
    private struct Pending {
        let invitation: FriendInvitation
        let verifier: String
        let state: String
        let expires: Date
    }
    private var pending: Pending?
    @Published private(set) var publicAddresses: [String: URL] = [:]
    private struct Grant: Codable {
        let id: String
        let origin: URL
        var publicOrigin: URL? = nil
    }
    private func random() -> String { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).urlBase64 } }
    private func account(_ invitation: FriendInvitation) -> String {
        "grant-" + SHA256.hash(data: Data(invitation.sealedInvitation.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func originAccount(_ invitation: FriendInvitation) -> String {
        var parts = URLComponents(url: invitation.enrollmentURL, resolvingAgainstBaseURL: false)!
        parts.path = ""; parts.query = nil; parts.fragment = nil
        return "bound-service-" + SHA256.hash(data: Data(parts.url!.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func loadGrant(_ invitation: FriendInvitation) async throws -> Grant? {
        for name in [originAccount(invitation), account(invitation)] {
            if let data = try await DeviceIdentityVault.shared.load(name) {
                return try JSONDecoder().decode(Grant.self, from: data)
            }
        }
        return nil
    }
    private func saveGrant(_ grant: Grant, _ invitation: FriendInvitation) async throws {
        let data = try JSONEncoder().encode(grant)
        // The service binding survives deleting/reimporting a profile.
        try await DeviceIdentityVault.shared.save(originAccount(invitation), data)
        try await DeviceIdentityVault.shared.save(account(invitation), data)
        knownGrants.insert(originAccount(invitation)); knownGrants.insert(account(invitation))
        if let address = grant.publicOrigin { publicAddresses[originAccount(invitation)] = address }
    }
    func publicAddress(for invitation: FriendInvitation?) -> URL? {
        guard let invitation else { return nil }
        return publicAddresses[originAccount(invitation)]
    }
    func cancel() { pending = nil; status = "未激活" }
    func hasGrant(_ invitation: FriendInvitation) -> Bool { knownGrants.contains(originAccount(invitation)) || knownGrants.contains(account(invitation)) }
    func refresh(_ invitation: FriendInvitation?) async {
        guard let invitation else { return }
        if !hasGrant(invitation) { status = "正在读取本机授权" }
        do {
            if let grant = try await loadGrant(invitation) {
                try await saveGrant(grant, invitation)
                status = "已绑定此 Mac，公网地址仅申请一次"
            }
        } catch { status = "旧版授权尚未迁移，原记录已保留" }
    }
    func begin(_ invitation: FriendInvitation) {
        guard !activating, !hasGrant(invitation) else { return }
        activating = true; status = "正在验证本机身份并激活"
        Task {
            defer { activating = false }
            do {
                try invitation.validate()
                let identity = try await DeviceIdentityVault.shared.identity()
                let timestamp = Int(Date().timeIntervalSince1970), nonce = random()
                let hash = Data(SHA256.hash(data: Data(invitation.sealedInvitation.utf8))).urlBase64
                var origin = URLComponents(url: invitation.enrollmentURL, resolvingAgainstBaseURL: false)!
                origin.path = ""; origin.query = nil; origin.fragment = nil
                let base = origin.url!
                var request = URLRequest(url: base.appendingPathComponent("v2/activate"))
                request.httpMethod = "POST"; request.timeoutInterval = 30
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: ["invitation": invitation.sealedInvitation,
                    "publicKey": identity.publicJWK, "timestamp": timestamp, "nonce": nonce,
                    "signature": identity.sign("aconsole.activate.v2.\(hash).\(timestamp).\(nonce)")])
                let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
                defer { session.invalidateAndCancel() }
                let (data, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 16384,
                      let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let id = result["id"] as? String, UUID(uuidString: id) != nil,
                      result["state"] as? String == "bound" else { throw ProfileError.invalid }
                try await saveGrant(Grant(id: id, origin: base), invitation)
                 status = "已绑定此 Mac，无需邮箱验证码"
            } catch { status = "激活未完成，请检查邀请有效期、是否已绑定其他 Mac，以及网络连接" }
        }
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
                let identity = try await DeviceIdentityVault.shared.identity()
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
                try await saveGrant(Grant(id: id, origin: base), p.invitation)
                status = "已绑定此 Mac；公网连接待配置"
            } catch { status = "激活未完成。请确认网络、受邀邮箱与服务端授权状态" }
        }
    }
}

struct RemoteRuntimeConfiguration: Decodable {
    let publicOrigin: URL
    let authMode: String?
    let accessAud: String?
    let accessTeamDomain: String?
    let email: String
    let tunnelToken: String
    let leaseExpires: Double
    func validate() throws {
        guard publicOrigin.scheme == "https", publicOrigin.host != nil, publicOrigin.port == nil,
              publicOrigin.user == nil, publicOrigin.password == nil, publicOrigin.query == nil,
              publicOrigin.fragment == nil, publicOrigin.path.isEmpty || publicOrigin.path == "/",
              (authMode == "pairing" || (authMode == nil && (accessTeamDomain ?? "").range(of: "^[a-z0-9-]+\\.cloudflareaccess\\.com$", options: .regularExpression) != nil && !(accessAud ?? "").isEmpty)),
              (accessAud ?? "").count <= 256, !email.isEmpty,
              !tunnelToken.isEmpty, tunnelToken.count < 16384,
              leaseExpires > Date().timeIntervalSince1970, leaseExpires <= Date().timeIntervalSince1970 + 330
        else { throw ProfileError.invalid }
    }
}

extension FriendActivation {
    func runtime(for invitation: FriendInvitation, port: Int) async throws -> RemoteRuntimeConfiguration {
        guard var grant = try await loadGrant(invitation) else { throw ProfileError.invalid }
        let identity = try await DeviceIdentityVault.shared.identity()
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
        guard grant.publicOrigin == nil || grant.publicOrigin == config.publicOrigin else { throw ProfileError.invalid }
        grant.publicOrigin = config.publicOrigin
        try await saveGrant(grant, invitation)
        return config
    }
}
