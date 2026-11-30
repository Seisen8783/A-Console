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
    @Published private(set) var name: String?
    @Published private(set) var message: String?
    @Published private(set) var profiles: [SavedRemoteProfile] = []
    @Published private(set) var selectedID = ""
    private(set) var invitation: FriendInvitation?
    private var records: [String: FriendInvitation] = [:]
    private let codec = ProfileCodec(keys: KeychainProfileKeyStore())
    private let selectionKey = "remote-profile-selected-id"
    private var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AConsole/RemoteProfiles")
    }
    private func file(_ id: String) -> URL { directory.appendingPathComponent(id + ".acfriend") }
    private func read(_ url: URL) throws -> FriendInvitation {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try codec.decode(handle.read(upToCount: ProfileCodec.limit + 1) ?? Data())
    }
    private init() {
        do {
            guard FileManager.default.fileExists(atPath: directory.path) else { return }
            // Migrate the earlier single-profile storage without decrypting to disk.
            let legacy = directory.appendingPathComponent("profile.acfriend")
            if FileManager.default.fileExists(atPath: legacy.path) {
                _ = try read(legacy)
                try FileManager.default.moveItem(at: legacy, to: file(UUID().uuidString))
            }
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "acfriend" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }.prefix(20)
            for url in files {
                let id = url.deletingPathExtension().lastPathComponent
                if let value = try? read(url) { records[id] = value; profiles.append(.init(id: id, name: value.displayName)) }
            }
            let saved = UserDefaults.standard.string(forKey: selectionKey) ?? ""
            select(records[saved] == nil ? profiles.first?.id ?? "" : saved)
        } catch { message = "无法读取本机加密配置，请检查钥匙串及文件权限" }
    }
    func select(_ id: String) {
        guard !RemoteControlModel.shared.running, let value = records[id] else { return }
        FriendActivation.shared.cancel()
        selectedID = id; invitation = value; name = value.displayName
        UserDefaults.standard.set(id, forKey: selectionKey)
    }
    func importFile(_ url: URL) {
        guard !RemoteControlModel.shared.running else { message = "请先停止远控，再导入或切换配置"; return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let value = try read(url)
            if let existing = records.first(where: { $0.value == value }) { select(existing.key); message = "已选择已有配置"; return }
            guard profiles.count < 20 else { message = "最多保存 20 个配置，请先删除不用的配置"; return }
            let encrypted = try codec.encodeBackup(value), id = UUID().uuidString
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try encrypted.write(to: file(id), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(id).path)
            records[id] = value; profiles.append(.init(id: id, name: value.displayName)); select(id)
            message = "配置已加密保存；未验证的邀请仍需服务端激活"
        } catch { message = "导入失败：配置无效、版本不兼容或无法在本机解密" }
    }
    func chooseImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "acfriend") ?? .data]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { importFile(url) }
    }
    func exportBackup() {
        guard let invitation else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "acfriend") ?? .data]
        panel.nameFieldStringValue = "AConsole-backup.acfriend"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try codec.encodeBackup(invitation).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            message = "已导出本机加密备份，不包含可分发的新授权"
        } catch { message = "无法导出备份，请检查目标目录权限" }
    }
    func remove() {
        guard !RemoteControlModel.shared.running, !selectedID.isEmpty else { message = "请先停止远控再删除配置"; return }
        do {
            try FileManager.default.removeItem(at: file(selectedID))
            records.removeValue(forKey: selectedID); profiles.removeAll { $0.id == selectedID }
            selectedID = ""; invitation = nil; name = nil; FriendActivation.shared.cancel()
            if let next = profiles.first { select(next.id) }
            else { UserDefaults.standard.removeObject(forKey: selectionKey) }
            message = "已删除本机配置。云端授权需由管理员另行撤销"
        } catch { message = "无法删除配置，请检查文件权限" }
    }
}
