import CryptoKit
import Foundation

struct CloudflareSetup {
    var serviceOrigin = ""
    var worker = "aconsole-friend-service"
    var accountID = ""
    var zoneID = ""
    var remoteDomain = ""
    var adminEmails = ""
    var deploymentToken = ""
    var runtimeToken = ""
    var adminPublicJWK: String?

    func validated() throws -> Self {
        var value = self
        value.serviceOrigin = serviceOrigin.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.serviceOrigin.hasSuffix("/") { value.serviceOrigin.removeLast() }
        for key in [\Self.worker, \.accountID, \.zoneID, \.remoteDomain, \.adminEmails, \.deploymentToken, \.runtimeToken] {
            value[keyPath: key] = value[keyPath: key].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func matches(_ text: String, _ pattern: String) -> Bool {
            text.range(of: pattern, options: .regularExpression) != nil
        }
        guard let origin = URLComponents(string: value.serviceOrigin), origin.scheme == "https",
              let host = origin.host, host.contains("."), origin.user == nil, origin.password == nil,
              origin.path.isEmpty, origin.query == nil, origin.fragment == nil,
              origin.port == nil || origin.port == 443 else {
            throw CloudflareSetupError.input("服务地址须为 HTTPS 域名，不带路径、查询参数或账号密码。")
        }
        guard matches(value.worker, "^[a-zA-Z0-9_-]{1,63}$"),
              matches(value.accountID, "^[a-f0-9]{32}$"), matches(value.zoneID, "^[a-f0-9]{32}$") else {
            throw CloudflareSetupError.input("请检查 Worker 名称、Account ID 和 Zone ID（32 位小写十六进制）。")
        }
        guard value.remoteDomain.count <= 253,
              matches(value.remoteDomain, "^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}$") else {
            throw CloudflareSetupError.input("请检查设备域名后缀。")
        }
        let emails = value.adminEmails.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard !emails.isEmpty, emails.count <= 20,
              emails.allSatisfy({ $0.count <= 254 && matches($0, "^[^\\s@,]+@[^\\s@,]+\\.[^\\s@,]+$") }) else {
            throw CloudflareSetupError.input("请填写管理员邮箱，多个邮箱用英文逗号分隔。")
        }
        value.adminEmails = emails.joined(separator: ",")
        guard !value.deploymentToken.isEmpty,
              [value.deploymentToken, value.runtimeToken].allSatisfy({
                  $0.utf8.count <= 4096 && !$0.unicodeScalars.contains(where: { $0.value < 33 || $0.value == 127 })
              }) else { throw CloudflareSetupError.input("请填写有效的部署 Token，不要包含空格或换行。") }
        return value
    }

    var adminURL: URL? { URL(string: serviceOrigin)?.appendingPathComponent("admin") }
}

enum CloudflareSetupError: LocalizedError {
    case input(String), permission, service, network
    var errorDescription: String? {
        switch self {
        case .input(let message): return message
        case .permission: return "Cloudflare 拒绝操作，请检查部署 Token 的 Workers Scripts、Workers Routes 编辑权限和账号 / Zone 范围。"
        case .service: return "Cloudflare 返回异常，请检查 Worker 是否已部署。"
        case .network: return "连接 Cloudflare 失败，请检查网络后重试。"
        }
    }
}

private final class CloudflareNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct CloudflareSetupClient {
    typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let transport: Transport
    init(transport: Transport? = nil) {
        self.transport = transport ?? { request in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            let session = URLSession(configuration: configuration, delegate: CloudflareNoRedirect(), delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw CloudflareSetupError.service }
            return (data, http)
        }
    }

    func save(_ input: CloudflareSetup) async throws {
        let value = try input.validated()
        let endpoint = URL(string: "https://api.cloudflare.com/client/v4/accounts/\(value.accountID)/workers/scripts/\(value.worker)/secrets")!
        func request(_ secret: (String, String)? = nil, routes: Bool = false, route: [String: String]? = nil) async throws -> Any {
            let target = routes ? URL(string: "https://api.cloudflare.com/client/v4/zones/\(value.zoneID)/workers/routes")! : endpoint
            var request = URLRequest(url: target, timeoutInterval: 30)
            request.httpMethod = routes ? (route == nil ? "GET" : "POST") : (secret == nil ? "GET" : "PUT")
            if let route {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: route)
            }
            request.setValue("Bearer " + value.deploymentToken, forHTTPHeaderField: "Authorization")
            if let (name, text) = secret {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: ["name": name, "text": text, "type": "secret_text"])
            }
            let data: Data, response: HTTPURLResponse
            do { (data, response) = try await transport(request) }
            catch { throw CloudflareSetupError.network }
            if response.statusCode == 401 || response.statusCode == 403 { throw CloudflareSetupError.permission }
            guard (200..<300).contains(response.statusCode), data.count <= 1_048_576,
                  let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  result["success"] as? Bool == true, let payload = result["result"] else {
                throw CloudflareSetupError.service
            }
            return payload
        }
        guard let existing = try await request() as? [[String: Any]],
              existing.allSatisfy({ $0["name"] is String }) else { throw CloudflareSetupError.service }
        let names = Set(existing.compactMap { $0["name"] as? String })
        guard !value.runtimeToken.isEmpty || names.contains("CF_API_TOKEN") else {
            throw CloudflareSetupError.input("首次配置必须填写服务运行 Token；已有 Token 时可以留空保留。")
        }
        var secrets: [(String, String)] = [
            ("SERVICE_ORIGIN", value.serviceOrigin), ("CF_ACCOUNT_ID", value.accountID),
            ("CF_ZONE_ID", value.zoneID), ("REMOTE_ZONE_DOMAIN", value.remoteDomain),
            ("ADMIN_EMAILS", value.adminEmails)
        ]
        if let jwk = value.adminPublicJWK {
            guard let data = jwk.data(using: .utf8), let key = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  key["kty"] as? String == "EC", key["crv"] as? String == "P-256", key["d"] == nil else { throw CloudflareSetupError.input("管理员公钥无效") }
            secrets.append(("ADMIN_PUBLIC_JWK", jwk))
        }
        if !value.runtimeToken.isEmpty { secrets.append(("CF_API_TOKEN", value.runtimeToken)) }
        func base64(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        if !names.contains("INVITE_AES_KEY") {
            secrets.append(("INVITE_AES_KEY", SymmetricKey(size: .bits256).withUnsafeBytes { base64(Data($0)) }))
        }
        if !names.contains("SIGNING_PRIVATE_JWK") {
            let key = P256.Signing.PrivateKey(), bytes = key.publicKey.x963Representation
            let jwk = ["kty": "EC", "crv": "P-256", "x": base64(bytes.subdata(in: 1..<33)),
                       "y": base64(bytes.subdata(in: 33..<65)), "d": base64(key.rawRepresentation),
                       "alg": "ES256", "ext": "true"]
            var object: [String: Any] = jwk
            object["ext"] = true
            object["key_ops"] = ["sign"]
            secrets.append(("SIGNING_PRIVATE_JWK", String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)))
        }
        // Route through this Worker before the Tunnel so visits count even while the Mac is offline.
        let patterns = ["https://*.\(value.remoteDomain)/", "https://*.\(value.remoteDomain)/api/public-visit*"]
        guard let routes = try await request(routes: true) as? [[String: Any]] else { throw CloudflareSetupError.service }
        for pattern in patterns {
            if let existing = routes.first(where: { $0["pattern"] as? String == pattern }) {
                guard existing["script"] as? String == value.worker else {
                    throw CloudflareSetupError.input("设备域名已有其他 Worker 路由，请先检查 Cloudflare 路由配置。")
                }
            } else {
                _ = try await request(routes: true, route: ["pattern": pattern, "script": value.worker])
            }
        }
        // Preserve existing invitation keys. Rotating them would invalidate outstanding invitations.
        for secret in secrets { _ = try await request(secret) }
    }
}
