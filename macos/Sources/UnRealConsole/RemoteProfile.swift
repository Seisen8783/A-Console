import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Local import is deliberately separate from server activation.
struct FriendInvitation: Codable, Equatable {
    let format: String
    let version: Int
    let displayName: String
    let enrollmentURL: URL
    let sealedInvitation: String

    func validate() throws {
        guard format == "aconsole.friend-profile", version == 1 else { throw ProfileError.unsupported }
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, !name.unicodeScalars.contains(where: { $0.value < 32 }),
              enrollmentURL.scheme == "https", enrollmentURL.host != nil,
              enrollmentURL.user == nil, enrollmentURL.password == nil,
              enrollmentURL.query == nil, enrollmentURL.fragment == nil,
              enrollmentURL.port == nil || enrollmentURL.port == 443,
              !sealedInvitation.isEmpty, sealedInvitation.utf8.count <= 131_072
        else { throw ProfileError.invalid }
    }
}

struct StoredRemoteProfile: Equatable {
    let invitation: FriendInvitation
    let canExportBackup: Bool
}

enum ProfileError: LocalizedError {
    case unsupported, invalid, wrongMachine, keychain(OSStatus), oversized, exportDisallowed, recoveryKeyRequired, invalidRecoveryKey
    var errorDescription: String? {
        switch self {
        case .unsupported: return "不支持此配置文件版本。"
        case .invalid: return "配置文件无效或已损坏。"
        case .wrongMachine: return "无法解密此备份。请在导出它的 Mac 上恢复；密钥丢失时需要重新邀请。"
        case .keychain: return "无法读取本机安全配置。"
        case .oversized: return "配置文件超过 256 KB 限制。"
        case .exportDisallowed: return "从加密备份恢复的配置不可再次导出。"
        case .recoveryKeyRequired: return "请输入备份的恢复密钥。"
        case .invalidRecoveryKey: return "恢复密钥不正确或备份已损坏。"
        }
    }
}

protocol ProfileKeyStore {
    func key() throws -> SymmetricKey
}

struct HardwareProfileKeyStore: ProfileKeyStore {
    private let service: String
    private let records: PrivateRecordStore
    init(service: String = "com.unreal.console.remote-profile.v1", records: PrivateRecordStore = .shared) { self.service = service; self.records = records }
    private struct WrappedAgreement: Codable {
        let privateRepresentation: Data
        let peerPublicKey: Data
    }
    func key() throws -> SymmetricKey {
        let authentication = LAContext(); authentication.interactionNotAllowed = true
        let data = try records.loadOrCreate(service: service, account: "backup-agreement-v1") {
            if let legacy = try SilentLegacyKeychain.load(service: service, account: "backup-agreement-v1") { return legacy }
            guard SecureEnclave.isAvailable else { throw ProfileError.invalid }
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                                               .privateKeyUsage, &error) else { throw ProfileError.invalid }
            let hardware = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access, authenticationContext: authentication)
            let peer = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
            return try JSONEncoder().encode(WrappedAgreement(privateRepresentation: hardware.dataRepresentation, peerPublicKey: peer))
        }
        let record = try JSONDecoder().decode(WrappedAgreement.self, from: data)
        let hardware = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: record.privateRepresentation, authenticationContext: authentication)
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: record.peerPublicKey)
        let secret = try hardware.sharedSecretFromKeyAgreement(with: peer)
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self,
            salt: Data("AConsole macOS backup".utf8), sharedInfo: Data("aconsole.machine-backup:1".utf8), outputByteCount: 32)
    }
}

struct ProfileCodec {
    static let limit = 262_144
    private static let backupAAD = Data("aconsole.machine-backup:1".utf8)
    private static let localAAD = Data("aconsole.local-profile:1".utf8)
    private static let portableAAD = Data("aconsole.portable-backup:1".utf8)
    private struct Backup: Codable {
        let format: String
        let version: Int
        let sealed: Data
    }
    private struct LocalPayload: Codable {
        let invitation: FriendInvitation
        let canExportBackup: Bool
    }
    let keys: any ProfileKeyStore

    func decode(_ data: Data) throws -> FriendInvitation {
        try decodeImport(data).invitation
    }

    func decodeImport(_ data: Data, recoveryKey: String? = nil) throws -> StoredRemoteProfile {
        guard data.count <= Self.limit else { throw ProfileError.oversized }
        let decoder = JSONDecoder()
        let header: [String: Any]
        do { header = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:] }
        catch { throw ProfileError.invalid }
        let invitation: FriendInvitation
        let canExportBackup: Bool
        switch header["format"] as? String {
        case "aconsole.portable-backup":
            let backup = try decodeEnvelope(data, using: decoder)
            guard let recoveryKey else { throw ProfileError.recoveryKeyRequired }
            guard let bytes = Data(base64Encoded: recoveryKey.trimmingCharacters(in: .whitespacesAndNewlines)), bytes.count == 32 else { throw ProfileError.invalidRecoveryKey }
            do {
                let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: backup.sealed),
                                             using: SymmetricKey(data: bytes), authenticating: Self.portableAAD)
                invitation = try decoder.decode(FriendInvitation.self, from: clear)
            } catch { throw ProfileError.invalidRecoveryKey }
            canExportBackup = false
        case "aconsole.machine-backup":
            let backup = try decodeEnvelope(data, using: decoder)
            let key = try keys.key()
            do {
                let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: backup.sealed),
                                             using: key, authenticating: Self.backupAAD)
                invitation = try decoder.decode(FriendInvitation.self, from: clear)
            } catch { throw ProfileError.wrongMachine }
            canExportBackup = false
        case "aconsole.local-profile":
            let backup = try decodeEnvelope(data, using: decoder)
            let key = try keys.key()
            do {
                let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: backup.sealed),
                                             using: key, authenticating: Self.localAAD)
                invitation = try decoder.decode(LocalPayload.self, from: clear).invitation
            } catch { throw ProfileError.wrongMachine }
            canExportBackup = false
        default:
            do { invitation = try decoder.decode(FriendInvitation.self, from: data) }
            catch { throw ProfileError.invalid }
            canExportBackup = true
        }
        try invitation.validate()
        return StoredRemoteProfile(invitation: invitation, canExportBackup: canExportBackup)
    }

    func decodeStored(_ data: Data) throws -> StoredRemoteProfile {
        guard data.count <= Self.limit else { throw ProfileError.oversized }
        let decoder = JSONDecoder()
        let header: [String: Any]
        do { header = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:] }
        catch { throw ProfileError.invalid }
        switch header["format"] as? String {
        case "aconsole.local-profile":
            let backup = try decodeEnvelope(data, using: decoder)
            let key = try keys.key()
            let payload: LocalPayload
            do {
                let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: backup.sealed),
                                             using: key, authenticating: Self.localAAD)
                payload = try decoder.decode(LocalPayload.self, from: clear)
            } catch { throw ProfileError.wrongMachine }
            try payload.invitation.validate()
            return StoredRemoteProfile(invitation: payload.invitation, canExportBackup: payload.canExportBackup)
        case "aconsole.machine-backup":
            let backup = try decodeEnvelope(data, using: decoder)
            let key = try keys.key()
            let invitation: FriendInvitation
            do {
                let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: backup.sealed),
                                             using: key, authenticating: Self.backupAAD)
                invitation = try decoder.decode(FriendInvitation.self, from: clear)
            } catch { throw ProfileError.wrongMachine }
            try invitation.validate()
            return StoredRemoteProfile(invitation: invitation, canExportBackup: true)
        default:
            throw ProfileError.invalid
        }
    }

    func encodeStored(_ profile: StoredRemoteProfile) throws -> Data {
        try profile.invitation.validate()
        let payload = LocalPayload(invitation: profile.invitation, canExportBackup: profile.canExportBackup)
        let sealed = try AES.GCM.seal(JSONEncoder().encode(payload), using: keys.key(),
                                      authenticating: Self.localAAD)
        guard let combined = sealed.combined else { throw ProfileError.invalid }
        let result = try JSONEncoder().encode(Backup(format: "aconsole.local-profile", version: 1, sealed: combined))
        guard result.count <= Self.limit else { throw ProfileError.oversized }
        return result
    }

    func encodeBackup(_ profile: StoredRemoteProfile) throws -> Data {
        guard profile.canExportBackup else { throw ProfileError.exportDisallowed }
        return try encodeBackup(profile.invitation)
    }

    func encodePortableBackup(_ profile: StoredRemoteProfile) throws -> (data: Data, recoveryKey: String) {
        guard profile.canExportBackup else { throw ProfileError.exportDisallowed }
        try profile.invitation.validate()
        let key = SymmetricKey(size: .bits256)
        let sealed = try AES.GCM.seal(JSONEncoder().encode(profile.invitation), using: key,
                                      authenticating: Self.portableAAD)
        guard let combined = sealed.combined else { throw ProfileError.invalid }
        let data = try JSONEncoder().encode(Backup(format: "aconsole.portable-backup", version: 1, sealed: combined))
        guard data.count <= Self.limit else { throw ProfileError.oversized }
        return (data, key.withUnsafeBytes { Data($0).base64EncodedString() })
    }

    func encodeBackup(_ invitation: FriendInvitation) throws -> Data {
        try invitation.validate()
        let sealed = try AES.GCM.seal(JSONEncoder().encode(invitation), using: keys.key(),
                                      authenticating: Self.backupAAD)
        guard let combined = sealed.combined else { throw ProfileError.invalid }
        let result = try JSONEncoder().encode(Backup(format: "aconsole.machine-backup", version: 1, sealed: combined))
        guard result.count <= Self.limit else { throw ProfileError.oversized }
        return result
    }

    private func decodeEnvelope(_ data: Data, using decoder: JSONDecoder) throws -> Backup {
        let backup: Backup
        do { backup = try decoder.decode(Backup.self, from: data) }
        catch { throw ProfileError.invalid }
        guard backup.version == 1 else { throw ProfileError.unsupported }
        return backup
    }
}
