import CryptoKit
import Security
import XCTest
@testable import UnRealConsole

final class HardwareBackupTests: XCTestCase {
    func testSecureEnclaveWrappedKeyRestoresFromPrivateFile() throws {
        guard SecureEnclave.isAvailable else { throw XCTSkip("Secure Enclave not available on this runner") }
        let service = "aconsole.disposable-qa." + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(service)
        defer { try? FileManager.default.removeItem(at: directory) }
        let records = PrivateRecordStore(directory: directory)
        let store = HardwareProfileKeyStore(service: service, records: records)
        let codec = ProfileCodec(keys: store)
        let invitation = FriendInvitation(format: "aconsole.friend-profile", version: 1,
            displayName: "Disposable hardware probe", enrollmentURL: URL(string: "https://example.invalid/activate")!,
            sealedInvitation: "opaque-test")
        let sealed = try codec.encodeBackup(invitation)
        // Reconstruct from the persisted Secure Enclave blob, rather than reusing the first object/key.
        let fresh = ProfileCodec(keys: HardwareProfileKeyStore(service: service, records: records))
        XCTAssertEqual(try fresh.decode(sealed), invitation)
        let stored = try XCTUnwrap(records.load(service: service, account: "backup-agreement-v1"))
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains(invitation.sealedInvitation))
    }
}
