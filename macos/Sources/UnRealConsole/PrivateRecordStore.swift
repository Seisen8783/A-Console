import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import Security

/// App-owned records contain hardware-wrapped key blobs or grant identifiers, never CF API credentials.
/// The login keychain is read only for migration, with interaction disabled: upgrades never open its dialogs.
struct PrivateRecordStore {
    static let shared = PrivateRecordStore()
    let directory: URL
    init(directory: URL? = nil) {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AConsole/PrivateVault", isDirectory: true)
        if let generation = Self.freshGeneration {
            self.directory = directory ?? root.appendingPathComponent(generation, isDirectory: true)
        } else { self.directory = directory ?? root }
    }
    static var freshGeneration: String? {
        guard let value = UserDefaults.standard.persistentDomain(forName: "com.unreal.console")?["remote-vault-generation"] as? String,
              UUID(uuidString: value) != nil else { return nil }
        return value
    }
    enum StoreError: Error { case inaccessible, invalidRecord, legacyAuthorizationRequired }
    private let limit = 65_536
    private func filename(_ service: String, _ account: String) -> String {
        SHA256.hash(data: Data((service + "\n" + account).utf8)).map { String(format: "%02x", $0) }.joined() + ".record"
    }
    private func locked<T>(_ body: (Int32) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw StoreError.inaccessible }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), fchmod(fd, 0o700) == 0 else { throw StoreError.inaccessible }
        let lock = openat(fd, ".lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw StoreError.inaccessible }
        defer { close(lock) }
        guard fstat(lock, &info) == 0, info.st_uid == geteuid(), (info.st_mode & S_IFMT) == S_IFREG,
              fchmod(lock, 0o600) == 0, flock(lock, LOCK_EX) == 0 else { throw StoreError.inaccessible }
        defer { flock(lock, LOCK_UN) }
        return try body(fd)
    }
    private func read(_ name: String, in fd: Int32) throws -> Data? {
        let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if file < 0 { if errno == ENOENT { return nil }; throw StoreError.inaccessible }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_uid == geteuid(), (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0, info.st_size <= limit, fchmod(file, 0o600) == 0 else { throw StoreError.invalidRecord }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: false)
        let value = try handle.read(upToCount: limit + 1) ?? Data()
        guard value.count <= limit else { throw StoreError.invalidRecord }
        return value
    }
    private func write(_ value: Data, name: String, in fd: Int32) throws {
        guard !value.isEmpty, value.count <= limit else { throw StoreError.invalidRecord }
        let temporary = "." + UUID().uuidString
        let file = openat(fd, temporary, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard file >= 0 else { throw StoreError.inaccessible }
        defer { close(file); unlinkat(fd, temporary, 0) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: false)
        try handle.write(contentsOf: value)
        guard fsync(file) == 0, renameat(fd, temporary, fd, name) == 0, fsync(fd) == 0 else { throw StoreError.inaccessible }
    }
    func load(service: String, account: String, legacy: () throws -> Data? = { nil }) throws -> Data? {
        try locked { fd in
            let name = filename(service, account)
            if let existing = try read(name, in: fd) { return existing }
            guard let migrated = try legacy() else { return nil }
            try write(migrated, name: name, in: fd)
            return migrated
        }
    }
    func loadOrCreate(service: String, account: String, create: () throws -> Data) throws -> Data {
        try locked { fd in
            let name = filename(service, account)
            if let existing = try read(name, in: fd) { return existing }
            let value = try create()
            try write(value, name: name, in: fd)
            return value
        }
    }
    func save(_ value: Data, service: String, account: String) throws {
        try locked { try write(value, name: filename(service, account), in: $0) }
    }
}

enum SilentLegacyKeychain {
    private static let lock = NSLock()
    static func load(service: String, account: String) throws -> Data? {
        if PrivateRecordStore.freshGeneration != nil { return nil }
        lock.lock(); defer { lock.unlock() }
        // Also disable interaction for the macOS login keychain, which predates the per-query UI option.
        guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { throw PrivateRecordStore.StoreError.inaccessible }
        let context = LAContext(); context.interactionNotAllowed = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching([kSecClass: kSecClassGenericPassword,
            kSecAttrService: service, kSecAttrAccount: account,
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne,
            kSecUseAuthenticationContext: context] as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw PrivateRecordStore.StoreError.legacyAuthorizationRequired }
        guard let data = value as? Data else { throw PrivateRecordStore.StoreError.invalidRecord }
        return data
    }
}

enum RemoteSecrets {
    static func load(_ name: String) throws -> Data? {
        try PrivateRecordStore.shared.load(service: "com.unreal.console.friend-service", account: name) {
            try SilentLegacyKeychain.load(service: "com.unreal.console.friend-service", account: name)
        }
    }
    static func save(_ name: String, _ data: Data) throws {
        try PrivateRecordStore.shared.save(data, service: "com.unreal.console.friend-service", account: name)
    }

}

