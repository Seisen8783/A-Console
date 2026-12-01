import AppKit
import Foundation
import UniformTypeIdentifiers

struct SavedRemoteProfile: Identifiable {
    let id: String
    let name: String
}

@MainActor
final class RemoteProfileModel: ObservableObject {
    static let shared = RemoteProfileModel()
    @Published private(set) var loading = false
    @Published private(set) var name: String?
    @Published private(set) var canExportBackup = false
    @Published private(set) var message: String?
    @Published private(set) var profiles: [SavedRemoteProfile] = []
    @Published private(set) var selectedID = ""
    private(set) var invitation: FriendInvitation?
    private var records: [String: StoredRemoteProfile] = [:]
    private let codec: ProfileCodec
    private let customDirectory: URL?
    private let defaults: UserDefaults
    private let selectionKey = "remote-profile-selected-id"
    private var directory: URL {
        customDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AConsole/RemoteProfiles")
    }
    private func file(_ id: String) -> URL { directory.appendingPathComponent(id + ".acfriend") }
    init(directory: URL? = nil, keys: any ProfileKeyStore = HardwareProfileKeyStore(),
         defaults: UserDefaults = .standard, autoReload: Bool = true) {
        self.customDirectory = directory
        self.codec = ProfileCodec(keys: keys)
        self.defaults = defaults
        if autoReload { reload() }
    }
    func reload() {
        guard !loading else { return }
        loading = true
        Task { await reloadFromDisk() }
    }
    func reloadNow() async {
        guard !loading else { return }
        loading = true
        await reloadFromDisk()
    }
    private func reloadFromDisk() async {
        let root = directory, codec = codec
        defer { loading = false }
        do {
            let found = try await Task.detached { () throws -> [(String, StoredRemoteProfile)] in
                let fm = FileManager.default
                guard fm.fileExists(atPath: root.path) else { return [] }
                let legacy = root.appendingPathComponent("profile.acfriend")
                if fm.fileExists(atPath: legacy.path) { try fm.moveItem(at: legacy, to: root.appendingPathComponent(UUID().uuidString + ".acfriend")) }
                let files = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "acfriend" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }.prefix(20)
                var result: [(String, StoredRemoteProfile)] = []
                for url in files {
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let data = try handle.read(upToCount: ProfileCodec.limit + 1) ?? Data()
                    result.append((url.deletingPathExtension().lastPathComponent, try codec.decodeStored(data)))
                }
                return result
            }.value
            records = [:]; profiles = []
            for (id, value) in found { records[id] = value; profiles.append(.init(id: id, name: value.invitation.displayName)) }
            if found.isEmpty {
                selectedID = ""; invitation = nil; name = nil; canExportBackup = false
                return
            }
            let saved = defaults.string(forKey: selectionKey) ?? ""
            select(records[saved] == nil ? profiles.first?.id ?? "" : saved)
        } catch { message = "旧版配置尚未迁移或本机文件无法读取；原文件已保留，本次未请求系统密码。" }
    }
    func select(_ id: String) {
        guard !RemoteControlModel.shared.running, let value = records[id] else { return }
        FriendActivation.shared.cancel()
        selectedID = id
        invitation = value.invitation
        name = value.invitation.displayName
        canExportBackup = value.canExportBackup
        defaults.set(id, forKey: selectionKey)
    }
    func importFile(_ url: URL) {
        guard !loading else { message = "正在读取本机配置，请稍候"; return }
        guard !RemoteControlModel.shared.running else { message = "请先停止远控，再导入或切换配置"; return }
        loading = true
        Task { await performImport(url) }
    }
    func importFileNow(_ url: URL) async {
        guard !loading else { message = "正在读取本机配置，请稍候"; return }
        guard !RemoteControlModel.shared.running else { message = "请先停止远控，再导入或切换配置"; return }
        loading = true
        await performImport(url)
    }
    private func performImport(_ url: URL) async {
        let codec = codec
        defer { loading = false }
        do {
            let data = try await Task.detached { () throws -> Data in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                return try handle.read(upToCount: ProfileCodec.limit + 1) ?? Data()
            }.value
            var recoveryKey: String?
            if let header = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               header["format"] as? String == "aconsole.portable-backup" {
                let alert = NSAlert()
                alert.messageText = "恢复密钥"
                let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
                input.placeholderString = "恢复密钥"
                alert.accessoryView = input
                alert.addButton(withTitle: "恢复")
                alert.addButton(withTitle: "取消")
                alert.window.initialFirstResponder = input
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                recoveryKey = input.stringValue
            }
            let importKey = recoveryKey
            let (value, encrypted) = try await Task.detached { () throws -> (StoredRemoteProfile, Data) in
                let value = try codec.decodeImport(data, recoveryKey: importKey)
                return (value, try codec.encodeStored(value))
            }.value
            if let existing = records.first(where: { $0.value.invitation == value.invitation }) {
                if existing.value.canExportBackup != value.canExportBackup {
                    try encrypted.write(to: file(existing.key), options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(existing.key).path)
                    records[existing.key] = value
                }
                select(existing.key)
                message = value.canExportBackup ? "已选择已有配置" : "已从加密备份恢复配置；导入的备份不可再次导出"
                return
            }
            guard profiles.count < 20 else { message = "最多保存 20 个配置，请先删除不用的配置"; return }
            let id = UUID().uuidString
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try encrypted.write(to: file(id), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(id).path)
            records[id] = value
            profiles.append(.init(id: id, name: value.invitation.displayName))
            select(id)
            message = value.canExportBackup
                ? "配置已加密保存，请激活授权后在 Mac 上确认浏览器配对"
                : "已从加密备份恢复配置；导入的备份不可再次导出"
        } catch let error as ProfileError { message = "导入失败：" + (error.errorDescription ?? "配置无效") }
        catch { message = "导入失败：配置无效、版本不兼容或旧密钥尚未迁移" }
    }
    func chooseImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "acfriend") ?? .data]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { importFile(url) }
    }
    func exportBackup() {
        guard let record = records[selectedID], record.canExportBackup else {
            if invitation != nil { message = "导入的备份不可再次导出" }
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "acfriend") ?? .data]
        panel.nameFieldStringValue = "AConsole-backup.acfriend"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = writePortableBackup(to: url)
    }
    @discardableResult
    func writePortableBackup(to url: URL) -> Bool {
        guard let record = records[selectedID], record.canExportBackup else {
            message = "导入的备份不可再次导出"; return false
        }
        do {
            let backup = try codec.encodePortableBackup(record)
            let keyURL = url.deletingPathExtension().appendingPathExtension("recovery-key-" + UUID().uuidString.prefix(8) + ".txt")
            guard FileManager.default.createFile(atPath: keyURL.path,
                contents: Data((backup.recoveryKey + "\n").utf8), attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try backup.data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            message = "已导出可跨 Mac 恢复的加密备份，恢复密钥已单独保存到同一文件夹"
            return true
        } catch {
            message = "无法导出备份，请检查目标目录权限"; return false
        }
    }
    @discardableResult
    func writeBackup(to url: URL) -> Bool {
        guard let record = records[selectedID], record.canExportBackup else {
            if invitation != nil { message = "导入的备份不可再次导出" }
            return false
        }
        do {
            try codec.encodeBackup(record).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            message = "已导出本机加密备份，不包含可分发的新授权"
            return true
        } catch {
            message = "无法导出备份，请检查目标目录权限"
            return false
        }
    }
    func remove() {
        guard !RemoteControlModel.shared.running, !selectedID.isEmpty else { message = "请先停止远控再删除配置"; return }
        do {
            try FileManager.default.removeItem(at: file(selectedID))
            records.removeValue(forKey: selectedID); profiles.removeAll { $0.id == selectedID }
            selectedID = ""; invitation = nil; name = nil; canExportBackup = false; FriendActivation.shared.cancel()
            if let next = profiles.first { select(next.id) }
            else { defaults.removeObject(forKey: selectionKey) }
            message = "已删除本机配置。云端授权需由管理员另行撤销"
        } catch { message = "无法删除配置，请检查文件权限" }
    }
}
