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
    func testPortableBackupRestoresWithRecoveryKeyOnDifferentMachine() throws {
        let first = ProfileCodec(keys: Keys(value: SymmetricKey(size: .bits256)))
        let second = ProfileCodec(keys: Keys(value: SymmetricKey(size: .bits256)))
        let original = invitation()
        let backup = try first.encodePortableBackup(.init(invitation: original, canExportBackup: true))
        let restored = try second.decodeImport(backup.data, recoveryKey: backup.recoveryKey)
        XCTAssertEqual(restored.invitation, original)
        XCTAssertFalse(restored.canExportBackup)
        XCTAssertFalse(String(decoding: backup.data, as: UTF8.self).contains(backup.recoveryKey))
        XCTAssertFalse(String(decoding: backup.data, as: UTF8.self).contains(original.enrollmentURL.absoluteString))
        XCTAssertThrowsError(try second.decodeImport(backup.data))
        XCTAssertThrowsError(try second.decodeImport(backup.data, recoveryKey: Data(repeating: 0, count: 32).base64EncodedString()))
    }
    func testPortableBackupRejectsTamperingAndReExport() throws {
        let codec = ProfileCodec(keys: Keys(value: SymmetricKey(size: .bits256)))
        XCTAssertThrowsError(try codec.encodePortableBackup(.init(invitation: invitation(), canExportBackup: false)))
        let backup = try codec.encodePortableBackup(.init(invitation: invitation(), canExportBackup: true))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: backup.data) as? [String: Any])
        var sealed = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(json["sealed"] as? String)))
        sealed[sealed.count - 1] ^= 1
        json["sealed"] = sealed.base64EncodedString()
        XCTAssertThrowsError(try codec.decodeImport(JSONSerialization.data(withJSONObject: json), recoveryKey: backup.recoveryKey))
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
        let imported = try codec.decodeImport(JSONEncoder().encode(invitation()))
        XCTAssertEqual(imported, StoredRemoteProfile(invitation: invitation(), canExportBackup: true))
    }
    func testImportedBackupCannotBeExportedAgain() throws {
        let codec = ProfileCodec(keys: Keys(value: SymmetricKey(size: .bits256)))
        let backup = try codec.encodeBackup(StoredRemoteProfile(invitation: invitation(), canExportBackup: true))
        let restored = try codec.decodeImport(backup)
        XCTAssertEqual(restored.invitation, invitation())
        XCTAssertFalse(restored.canExportBackup)
        XCTAssertThrowsError(try codec.encodeBackup(restored)) { error in
            guard case ProfileError.exportDisallowed = error else {
                return XCTFail("Expected exportDisallowed, got \(error)")
            }
        }
    }
    func testStoredProfilePreservesExportFlagAndLegacyCompatibility() throws {
        let codec = ProfileCodec(keys: Keys(value: SymmetricKey(size: .bits256)))
        let fromInvitation = StoredRemoteProfile(invitation: invitation(), canExportBackup: true)
        let fromBackup = StoredRemoteProfile(invitation: invitation(), canExportBackup: false)

        let storedInvitation = try codec.encodeStored(fromInvitation)
        let storedBackup = try codec.encodeStored(fromBackup)
        XCTAssertEqual(try codec.decodeStored(storedInvitation), fromInvitation)
        XCTAssertEqual(try codec.decodeStored(storedBackup), fromBackup)

        // Importing a copied local storage file externally must still disallow re-export.
        XCTAssertFalse(try codec.decodeImport(storedInvitation).canExportBackup)

        // Legacy <= 2.0.59 local files used machine-backup format directly.
        let legacy = try codec.encodeBackup(invitation())
        XCTAssertEqual(try codec.decodeStored(legacy), fromInvitation)
    }
    @MainActor
    func testModelBlocksReExportAfterBackupImportAndReload() async throws {
        let suiteName = "aconsole.profile-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)

        let key = Keys(value: SymmetricKey(size: .bits256))
        let storeDir = temp.appendingPathComponent("profiles", isDirectory: true)
        let invitationURL = temp.appendingPathComponent("friend.acfriend")
        let backupURL = temp.appendingPathComponent("backup.acfriend")
        let secondBackupURL = temp.appendingPathComponent("backup-again.acfriend")
        try JSONEncoder().encode(invitation()).write(to: invitationURL)

        let model = RemoteProfileModel(directory: storeDir, keys: key, defaults: defaults, autoReload: false)
        await model.importFileNow(invitationURL)
        XCTAssertTrue(model.canExportBackup)
        XCTAssertTrue(model.writeBackup(to: backupURL))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))

        // Re-importing backup over existing profile disables re-export and persists across reload.
        await model.importFileNow(backupURL)
        XCTAssertFalse(model.canExportBackup)
        XCTAssertFalse(model.writeBackup(to: secondBackupURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondBackupURL.path))

        let reloaded = RemoteProfileModel(directory: storeDir, keys: key, defaults: defaults, autoReload: false)
        await reloaded.reloadNow()
        XCTAssertEqual(reloaded.name, "Test profile")
        XCTAssertFalse(reloaded.canExportBackup)
        XCTAssertFalse(reloaded.writeBackup(to: secondBackupURL))

        // Deleting and restoring from backup into empty store also keeps export disabled.
        reloaded.remove()
        XCTAssertNil(reloaded.name)
        XCTAssertFalse(reloaded.canExportBackup)
        await reloaded.importFileNow(backupURL)
        XCTAssertFalse(reloaded.canExportBackup)

        // Re-importing the original friend invitation restores export capability.
        await reloaded.importFileNow(invitationURL)
        XCTAssertTrue(reloaded.canExportBackup)
    }
}
