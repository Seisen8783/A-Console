import CryptoKit
import XCTest
@testable import UnRealConsole

final class CloudflareSetupTests: XCTestCase {
    private func input() -> CloudflareSetup {
        CloudflareSetup(serviceOrigin: "https://service.example.com/", accountID: String(repeating: "a", count: 32),
            zoneID: String(repeating: "b", count: 32), remoteDomain: "example.com",
            adminEmails: " Admin@example.com ", deploymentToken: "private-deployment-token")
    }

    private actor Server {
        var requests: [URLRequest] = []
        let names: [String]
        let status: Int
        let routes: [[String: String]]
        init(names: [String], status: Int = 200, routes: [[String: String]] = []) {
            self.names = names; self.status = status; self.routes = routes
        }
        func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            let result: Any
            if request.url!.path.hasSuffix("/workers/routes") {
                if request.httpMethod == "GET" { result = routes } else { result = ["id": "route"] }
            } else if request.httpMethod == "GET" {
                result = names.map { ["name": $0, "type": "secret_text"] }
            } else { result = ["name": "saved"] }
            let data = try JSONSerialization.data(withJSONObject: ["success": status == 200, "result": result])
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                         headerFields: ["Location": "https://untrusted.invalid/"])!)
        }
        func bodies() throws -> [[String: String]] {
            try requests.filter { $0.url!.path.hasSuffix("/secrets") }.compactMap { r in
                try r.httpBody.map { try JSONSerialization.jsonObject(with: $0) as! [String: String] }
            }
        }
    }

    func testRejectsUnsafeInputsBeforeSendingCredentials() async throws {
        let server = Server(names: [])
        let client = CloudflareSetupClient(transport: { try await server.send($0) })
        for unsafe in ["http://example.com", "https://user:secret@example.com", "https://example.com/?key=x", "https://example.com/admin"] {
            var form = input(); form.serviceOrigin = unsafe
            do { try await client.save(form); XCTFail("Unsafe input accepted") }
            catch { XCTAssertFalse(error.localizedDescription.contains(form.deploymentToken)) }
        }
        let requests = await server.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testPreservesExistingInvitationAndRuntimeSecrets() async throws {
        let server = Server(names: ["CF_API_TOKEN", "INVITE_AES_KEY", "SIGNING_PRIVATE_JWK"])
        try await CloudflareSetupClient(transport: { try await server.send($0) }).save(input())
        let requests = await server.requests, bodies = try await server.bodies()
        XCTAssertEqual(requests.count, 9)
        XCTAssertTrue(requests.allSatisfy { $0.url?.host == "api.cloudflare.com" })
        let route = try XCTUnwrap(requests.first { $0.httpMethod == "POST" })
        let routeBody = try JSONSerialization.jsonObject(with: XCTUnwrap(route.httpBody)) as! [String: String]
        XCTAssertEqual(routeBody, ["pattern": "https://*.example.com/", "script": "aconsole-friend-service"])
        let values = Dictionary(uniqueKeysWithValues: bodies.map { ($0["name"]!, $0["text"]!) })
        XCTAssertEqual(values["SERVICE_ORIGIN"], "https://service.example.com")
        XCTAssertEqual(values["ADMIN_EMAILS"], "admin@example.com")
        XCTAssertNil(values["CF_API_TOKEN"])
        XCTAssertNil(values["INVITE_AES_KEY"])
        XCTAssertNil(values["SIGNING_PRIVATE_JWK"])
        XCTAssertFalse(values.values.contains(input().deploymentToken))
    }

    func testDoesNotOverwriteConflictingRouteOrWriteSecrets() async throws {
        let server = Server(names: ["CF_API_TOKEN"], routes: [
            ["pattern": "https://*.example.com/", "script": "another-worker"]
        ])
        do {
            try await CloudflareSetupClient(transport: { try await server.send($0) }).save(input())
            XCTFail("Conflicting route accepted")
        } catch {}
        let requests = await server.requests
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
    }

    func testFreshSetupNeedsRuntimeTokenAndGeneratesCompatibleKeys() async throws {
        let server = Server(names: [])
        let client = CloudflareSetupClient(transport: { try await server.send($0) })
        do { try await client.save(input()); XCTFail("Missing runtime token accepted") } catch {}
        let before = try await server.bodies()
        XCTAssertTrue(before.isEmpty)
        var form = input(); form.runtimeToken = "scoped-runtime-token"
        try await client.save(form)
        let values = Dictionary(uniqueKeysWithValues: try await server.bodies().map { ($0["name"]!, $0["text"]!) })
        func decode(_ text: String) -> Data {
            var padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            padded += String(repeating: "=", count: (4 - padded.count % 4) % 4)
            return Data(base64Encoded: padded)!
        }
        XCTAssertEqual(decode(try XCTUnwrap(values["INVITE_AES_KEY"])).count, 32)
        let jwk = try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(values["SIGNING_PRIVATE_JWK"]).utf8)) as! [String: Any]
        let key = try P256.Signing.PrivateKey(rawRepresentation: decode(jwk["d"] as! String))
        XCTAssertEqual(key.publicKey.x963Representation, Data([4]) + decode(jwk["x"] as! String) + decode(jwk["y"] as! String))
        XCTAssertEqual(jwk["ext"] as? Bool, true)
        XCTAssertEqual(values["CF_API_TOKEN"], form.runtimeToken)
    }

    func testRedirectAndPermissionFailuresDoNotExposeSecretOrFollowLocation() async throws {
        for status in [302, 403] {
            let server = Server(names: [], status: status)
            do {
                try await CloudflareSetupClient(transport: { try await server.send($0) }).save(input())
                XCTFail("Unexpected success")
            } catch { XCTAssertFalse(error.localizedDescription.contains(input().deploymentToken)) }
            let requests = await server.requests
            XCTAssertEqual(requests.count, 1)
        }
    }
}
