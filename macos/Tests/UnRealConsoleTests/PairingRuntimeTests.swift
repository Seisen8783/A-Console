import XCTest
@testable import UnRealConsole

final class PairingRuntimeTests: XCTestCase {
    private func configuration(_ changes: [String: Any] = [:]) throws -> RemoteRuntimeConfiguration {
        var value: [String: Any] = ["publicOrigin": "https://mac-id.web.example.invalid", "authMode": "pairing",
                                  "email": "friend@example.invalid", "tunnelToken": "scoped-token", "leaseExpires": Date().timeIntervalSince1970 + 300]
        value.merge(changes) { _, new in new }
        return try JSONDecoder().decode(RemoteRuntimeConfiguration.self, from: JSONSerialization.data(withJSONObject: value))
    }
    func testPairingRequiresNoAccessFields() throws { try configuration().validate() }
    func testUnknownAuthenticationCannotDisableVerification() throws {
        XCTAssertThrowsError(try configuration(["authMode": "none"]).validate())
        XCTAssertThrowsError(try configuration(["authMode": "access"]).validate())
    }
    func testInsecureOriginsAndExpiredLeasesRejected() throws {
        for value: [String: Any] in [["publicOrigin": "http://example.invalid"], ["publicOrigin": "https://user:secret@example.invalid"],
                                     ["leaseExpires": Date().timeIntervalSince1970 - 1], ["leaseExpires": Date().timeIntervalSince1970 + 1000]] {
            XCTAssertThrowsError(try configuration(value).validate())
        }
    }
}
