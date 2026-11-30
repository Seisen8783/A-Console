import CryptoKit
import XCTest
@testable import UnRealConsole

final class RemoteProfileTests: XCTestCase {
    private struct Keys: ProfileKeyStore {
        let value: SymmetricKey
        func key() throws -> SymmetricKey { value }
    }
    private func invitation(url: String = "https://example.invalid/enroll", version: Int = 1) -> FriendInvitation {
        FriendInvitation(format: "aconsole.friend-profile", version: version, displayName: "Test profile",
                         enrollmentURL: URL(string: url)!, sealedInvitation: "opaque-server-encrypted-invitation")
    }
    func testBackupRoundTripAndNoPlaintextConfiguration() throws {
        let codec = ProfileCodec(keys: Keys(value: SymmetricKey(size: .bits256)))
        let original = invitation()
        let data = try codec.encodeBackup(original)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("example.invalid"))
        XCTAssertFalse(text.contains(original.sealedInvitation))
        XCTAssertFalse(text.contains(original.displayName))
        XCTAssertEqual(try codec.decode(data), original)
        XCTAssertNotEqual(try codec.encodeBackup(original), data, "Every backup needs a fresh nonce")
    }
    func testDifferentMachineCannotDecrypt() throws {
        let first = ProfileCodec(keys: Keys(value: SymmetricKey(size: .bits256)))
        let second = ProfileCodec(keys: Keys(value: SymmetricKey(size: .bits256)))
        XCTAssertThrowsError(try second.decode(first.encodeBackup(invitation())))
    }
    func testTamperingFailsAuthentication() throws {
        let codec = ProfileCodec(keys: Keys(value: SymmetricKey(size: .bits256)))
        let data = try codec.encodeBackup(invitation())
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var sealed = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(json["sealed"] as? String)))
        sealed[sealed.count - 1] ^= 1
        json["sealed"] = sealed.base64EncodedString()
        XCTAssertThrowsError(try codec.decode(JSONSerialization.data(withJSONObject: json)))
    }
    func testImportRejectsUnsafeEndpointsAndVersions() throws {
        for url in ["http://example.invalid/enroll", "https://user:secret@example.invalid/enroll", "https://example.invalid/enroll?token=secret"] {
            XCTAssertThrowsError(try invitation(url: url).validate())
        }
        XCTAssertThrowsError(try invitation(version: 2).validate())
    }
    func testMalformedAndOversizedInputRejected() {
        let codec = ProfileCodec(keys: Keys(value: SymmetricKey(size: .bits256)))
        XCTAssertThrowsError(try codec.decode(Data("{}".utf8)))
        XCTAssertThrowsError(try codec.decode(Data(repeating: 0, count: ProfileCodec.limit + 1)))
    }
    func testOpaqueInvitationImportsWithoutClaimingActivation() throws {
        let codec = ProfileCodec(keys: Keys(value: SymmetricKey(size: .bits256)))
        XCTAssertEqual(try codec.decode(JSONEncoder().encode(invitation())), invitation())
    }
}
