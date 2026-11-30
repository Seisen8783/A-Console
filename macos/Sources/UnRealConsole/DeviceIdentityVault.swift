import AppKit
import Foundation
import CryptoKit

/// Serial background access and in-process caching keep keychain reads out of view rendering.
actor DeviceIdentityVault {
    static let shared = DeviceIdentityVault()
    private var cachedIdentity: MacDeviceIdentity?
    private var cachedRecords: [String: Data] = [:]
    private var missing: Set<String> = []
    func identity() throws -> MacDeviceIdentity {
        if let cachedIdentity { return cachedIdentity }
        let identity = try MacDeviceIdentity()
        cachedIdentity = identity
        // Public key only; the Secure Enclave private key never leaves the hardware/keychain.
        let publicJSON = String(decoding: try JSONSerialization.data(withJSONObject: identity.publicJWK), as: UTF8.self)
        UserDefaults.standard.set(publicJSON, forKey: "remote-admin-public-jwk")
        return identity
    }
    func load(_ name: String) throws -> Data? {
        if let value = cachedRecords[name] { return value }
        if missing.contains(name) { return nil }
        if let value = try RemoteSecrets.load(name) { cachedRecords[name] = value; return value }
        missing.insert(name); return nil
    }
    func save(_ name: String, _ data: Data) throws {
        try RemoteSecrets.save(name, data)
        cachedRecords[name] = data; missing.remove(name)
    }
}

@MainActor
final class FriendAdministration: ObservableObject {
    static let shared = FriendAdministration()
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    func open(_ enrollment: URL?) {
        guard !busy else { return }
        guard let source = enrollment ?? UserDefaults.standard.string(forKey: "remote-admin-origin").flatMap(URL.init(string:)),
              var parts = URLComponents(url: source, resolvingAgainstBaseURL: false), parts.scheme == "https",
              parts.host != nil, parts.user == nil, parts.password == nil else { status = "请先填写管理员 CF 配置"; return }
        parts.path = ""; parts.query = nil; parts.fragment = nil
        guard let origin = parts.url else { return }
        busy = true; status = "正在读取本机管理员身份；如有钥匙串提示请在本机允许"
        Task {
            defer { busy = false }
            do {
                let identity = try await DeviceIdentityVault.shared.identity()
                let timestamp = Int(Date().timeIntervalSince1970)
                let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
                let signature = try identity.sign("aconsole.admin.v1.\(timestamp).\(nonce)")
                var request = URLRequest(url: origin.appendingPathComponent("v2/admin/session"))
                request.httpMethod = "POST"; request.timeoutInterval = 30
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: ["timestamp": timestamp, "nonce": nonce, "signature": signature])
                let configuration = URLSessionConfiguration.ephemeral
                let session = URLSession(configuration: configuration, delegate: AdminNoRedirect(), delegateQueue: nil)
                defer { session.invalidateAndCancel() }
                let (data, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 16384,
                      let payload = try JSONSerialization.jsonObject(with: data) as? [String: String],
                      let ticket = payload["ticket"], ticket.count == 43 else { throw ProfileError.invalid }
                var page = URLComponents(url: origin.appendingPathComponent("admin"), resolvingAgainstBaseURL: false)!
                page.fragment = "ticket=" + ticket
                guard let url = page.url, NSWorkspace.shared.open(url) else { throw ProfileError.invalid }
                status = "已打开好友管理页，无需邮箱验证码"
            } catch { status = "管理员验证未完成：请确认已登记此 Mac 的管理员公钥，并检查网络" }
        }
    }
}
private final class AdminNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
