import CryptoKit
import Security
import XCTest
@testable import UnRealConsole

final class HardwareBackupTests: XCTestCase {
    func testSecureEnclaveWrappedKeyRestoresFromLoginKeychain() throws {
        guard SecureEnclave.isAvailable else { throw XCTSkip("Secure Enclave not available on this runner") }
        let service = "aconsole.disposable-qa." + UUID().uuidString
        defer {
            SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                           kSecAttrAccount: "backup-agreement-v1"] as CFDictionary)
        }
        let store = KeychainProfileKeyStore(service: service)
        let codec = ProfileCodec(keys: store)
        let invitation = FriendInvitation(format: "aconsole.friend-profile", version: 1,
            displayName: "Disposable hardware probe", enrollmentURL: URL(string: "https://example.invalid/activate")!,
            sealedInvitation: "opaque-test")
        let sealed = try codec.encodeBackup(invitation)
        // Reconstruct from the persisted Secure Enclave blob, rather than reusing the first object/key.
        let fresh = ProfileCodec(keys: KeychainProfileKeyStore(service: service))
        XCTAssertEqual(try fresh.decode(sealed), invitation)
        var result: CFTypeRef?
        let status = SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecAttrAccount: "backup-agreement-v1", kSecReturnData: true] as CFDictionary, &result)
        XCTAssertEqual(status, errSecSuccess)
        let stored = try XCTUnwrap(result as? Data)
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains(invitation.sealedInvitation))
    }
}
