import CryptoKit
import Foundation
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

enum ProfileError: LocalizedError {
    case unsupported, invalid, wrongMachine, keychain(OSStatus), oversized
    var errorDescription: String? {
        switch self {
        case .unsupported: return "不支持此配置文件版本。"
        case .invalid: return "配置文件无效或已损坏。"
        case .wrongMachine: return "无法解密此备份。请在导出它的 Mac 上恢复；密钥丢失时需要重新邀请。"
        case .keychain: return "无法访问本机配置密钥，请检查钥匙串权限。"
        case .oversized: return "配置文件超过 256 KB 限制。"
        }
    }
}

protocol ProfileKeyStore {
    func key() throws -> SymmetricKey
}

struct KeychainProfileKeyStore: ProfileKeyStore {
    private let service: String
    init(service: String = "com.unreal.console.remote-profile.v1") { self.service = service }
    private struct WrappedAgreement: Codable {
        let privateRepresentation: Data
        let peerPublicKey: Data
    }
    func key() throws -> SymmetricKey {
        // Ad-hoc macOS apps cannot use the iOS-style Data Protection keychain (-34018).
        // Store only a Secure Enclave wrapped key and public peer in the login keychain;
        // derive AES on demand. Copying this item to another Mac cannot restore the hardware key.
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: service,
                                  kSecAttrAccount as String: "backup-agreement-v1"]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne
        ]) { _, new in new } as CFDictionary, &result)
        let record: WrappedAgreement
        if status == errSecSuccess, let data = result as? Data {
            record = try JSONDecoder().decode(WrappedAgreement.self, from: data)
        } else {
            guard status == errSecItemNotFound else { throw ProfileError.keychain(status) }
            guard SecureEnclave.isAvailable else { throw ProfileError.invalid }
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                                               .privateKeyUsage, &error) else { throw ProfileError.invalid }
            let hardware = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
            let peer = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
            record = WrappedAgreement(privateRepresentation: hardware.dataRepresentation, peerPublicKey: peer)
            let add = query.merging([kSecValueData as String: try JSONEncoder().encode(record)]) { _, new in new }
            let added = SecItemAdd(add as CFDictionary, nil)
            if added == errSecDuplicateItem { return try self.key() }
            guard added == errSecSuccess else { throw ProfileError.keychain(added) }
        }
        let hardware = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: record.privateRepresentation)
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: record.peerPublicKey)
        let secret = try hardware.sharedSecretFromKeyAgreement(with: peer)
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self,
            salt: Data("AConsole macOS backup".utf8), sharedInfo: Data("aconsole.machine-backup:1".utf8), outputByteCount: 32)
    }
}

struct ProfileCodec {
    static let limit = 262_144
    private static let aad = Data("aconsole.machine-backup:1".utf8)
    private struct Backup: Codable {
        let format: String
        let version: Int
        let sealed: Data
    }
    let keys: any ProfileKeyStore

    func decode(_ data: Data) throws -> FriendInvitation {
        guard data.count <= Self.limit else { throw ProfileError.oversized }
        let decoder = JSONDecoder()
        let header: [String: Any]
        do { header = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:] }
        catch { throw ProfileError.invalid }
        let invitation: FriendInvitation
        if header["format"] as? String == "aconsole.machine-backup" {
            let backup: Backup
            do { backup = try decoder.decode(Backup.self, from: data) }
            catch { throw ProfileError.invalid }
            guard backup.version == 1 else { throw ProfileError.unsupported }
            let key = try keys.key()
            do {
                let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: backup.sealed),
                                             using: key, authenticating: Self.aad)
                invitation = try decoder.decode(FriendInvitation.self, from: clear)
            } catch { throw ProfileError.wrongMachine }
        } else {
            do { invitation = try decoder.decode(FriendInvitation.self, from: data) }
            catch { throw ProfileError.invalid }
        }
        try invitation.validate()
        return invitation
    }

    func encodeBackup(_ invitation: FriendInvitation) throws -> Data {
        try invitation.validate()
        let sealed = try AES.GCM.seal(JSONEncoder().encode(invitation), using: keys.key(),
                                      authenticating: Self.aad)
        guard let combined = sealed.combined else { throw ProfileError.invalid }
        let result = try JSONEncoder().encode(Backup(format: "aconsole.machine-backup", version: 1, sealed: combined))
        guard result.count <= Self.limit else { throw ProfileError.oversized }
        return result
    }
}
