import AppKit
import Foundation
import SwiftUI

struct DetectedApp: Equatable {
    let url: URL
    let version: String
    let bundleID: String
}

enum InstallerError: LocalizedError {
    case missingPayload
    case invalidPayloadSignature
    case copyFailed(String)
    case permissionDenied(String)

    var errorDescription: String? {
        switch self {
        case .missingPayload:
            return "安装包内缺少应用载荷，请重新下载完整 DMG。"
        case .invalidPayloadSignature:
            return "安装包内应用签名校验未通过，已中止安装。"
        case .copyFailed(let detail):
            return "写入应用程序目录失败：\(detail)"
        case .permissionDenied(let detail):
            return "需要管理员权限完成安装：\(detail)"
        }
    }
}

struct InstallerEngine {
    static let targetBundleIDs: Set<String> = ["com.unreal.console", "com.noreal.console"]
    static let appBundleName = "A Console.app"

    let payloadURL: URL
    let destinationDirectory: URL
    let searchDirectories: [URL]

    init(
        payloadURL: URL? = Bundle.main.resourceURL?.appendingPathComponent("Payload/A Console.app"),
        destinationDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        extraSearchDirectories: [URL]? = nil
    ) throws {
        guard let payloadURL, FileManager.default.fileExists(atPath: payloadURL.path) else {
            throw InstallerError.missingPayload
        }
        self.payloadURL = payloadURL
        self.destinationDirectory = destinationDirectory
        let defaultExtras = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]
        var dirs: [URL] = [destinationDirectory]
        for dir in (extraSearchDirectories ?? defaultExtras) {
            if !dirs.contains(where: { $0.standardizedFileURL == dir.standardizedFileURL }) {
                dirs.append(dir)
            }
        }
        self.searchDirectories = dirs
    }

    var payloadVersion: String {
        let plistURL = payloadURL.appendingPathComponent("Contents/Info.plist")
        let plist = NSDictionary(contentsOf: plistURL)
        return (plist?["CFBundleShortVersionString"] as? String) ?? ""
    }

    func scanInstalledVersions() -> [DetectedApp] {
        let fm = FileManager.default
        let selfURL = Bundle.main.bundleURL.standardizedFileURL
        let payloadStandard = payloadURL.standardizedFileURL
        var results: [DetectedApp] = []

        for dir in searchDirectories {
            guard let dirValues = try? dir.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
                  dirValues.isSymbolicLink != true,
                  dirValues.isDirectory == true,
                  let entries = try? fm.contentsOfDirectory(
                      at: dir,
                      includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
                      options: [.skipsHiddenFiles]
                  )
            else { continue }

            for entry in entries where entry.pathExtension.lowercased() == "app" {
                let standardized = entry.standardizedFileURL
                if standardized == selfURL || standardized == payloadStandard { continue }
                guard let values = try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]),
                      values.isSymbolicLink != true
                else { continue }

                let plistURL = entry.appendingPathComponent("Contents/Info.plist")
                guard let plist = NSDictionary(contentsOf: plistURL),
                      let bundleID = plist["CFBundleIdentifier"] as? String,
                      Self.targetBundleIDs.contains(bundleID)
                else { continue }

                let version = (plist["CFBundleShortVersionString"] as? String) ?? "未知版本"
                if !results.contains(where: { $0.url.standardizedFileURL == standardized }) {
                    results.append(DetectedApp(url: entry, version: version, bundleID: bundleID))
                }
            }
        }
        return results
    }

    func verifyBundleSignature(_ appURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--verify", "--strict", appURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw InstallerError.invalidPayloadSignature
        }
    }

    @MainActor
    func terminateRunningInstances(oldBundles: [DetectedApp]) async {
        let replacing = Set(oldBundles.map { $0.url.standardizedFileURL.resolvingSymlinksInPath() })
        let running = NSWorkspace.shared.runningApplications.filter {
            guard let id = $0.bundleIdentifier, let url = $0.bundleURL else { return false }
            return Self.targetBundleIDs.contains(id)
                && replacing.contains(url.standardizedFileURL.resolvingSymlinksInPath())
        }
        for app in running {
            _ = app.terminate()
        }
        for _ in 0..<30 {
            if running.allSatisfy(\.isTerminated) { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        for app in running where !app.isTerminated {
            _ = app.forceTerminate()
        }
        if !running.allSatisfy(\.isTerminated) {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        // Clean up any helper processes spawned from old app bundles.
        for old in oldBundles {
            let remoteDir = old.url.appendingPathComponent("Contents/Resources").path
            let pkill = Process()
            pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            pkill.arguments = ["-f", remoteDir]
            pkill.standardOutput = FileHandle.nullDevice
            pkill.standardError = FileHandle.nullDevice
            try? pkill.run()
            pkill.waitUntilExit()
        }
    }

    func install(
        allowAdminPrompt: Bool = true,
        onStage: @Sendable (String) -> Void = { _ in }
    ) async throws -> (installedURL: URL, removed: [DetectedApp]) {
        onStage("正在校验新版安装包签名…")
        try verifyBundleSignature(payloadURL)

        let existing = scanInstalledVersions()
        if !existing.isEmpty {
            onStage("正在关闭运行中的旧版本…")
            await terminateRunningInstances(oldBundles: existing)
        }

        let destinationApp = destinationDirectory.appendingPathComponent(Self.appBundleName, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        if fm.isWritableFile(atPath: destinationDirectory.path) {
            try installDirectly(existing: existing, destinationApp: destinationApp, onStage: onStage)
        } else if allowAdminPrompt {
            onStage("正在请求管理员权限以更新应用程序目录…")
            try installWithAdminPrivileges(existing: existing, destinationApp: destinationApp)
        } else {
            throw InstallerError.permissionDenied(destinationDirectory.path)
        }

        onStage("正在校验已安装应用…")
        try verifyBundleSignature(destinationApp)
        return (destinationApp, existing)
    }

    private func installDirectly(
        existing: [DetectedApp],
        destinationApp: URL,
        onStage: (String) -> Void
    ) throws {
        let fm = FileManager.default
        let staging = destinationDirectory.appendingPathComponent(".A-Console-stage-\(UUID().uuidString).app")
        defer { try? fm.removeItem(at: staging) }

        onStage("正在写入新版应用…")
        try runTool("/usr/bin/ditto", [payloadURL.path, staging.path])
        _ = try? runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staging.path])

        if !existing.isEmpty {
            onStage("正在删除旧版本应用…")
            for old in existing where fm.fileExists(atPath: old.url.path) {
                try fm.removeItem(at: old.url)
            }
        }
        // Remove broken symlink or leftover at exact destination path if present.
        if (try? destinationApp.resourceValues(forKeys: [.isSymbolicLinkKey])) != nil
            || fm.fileExists(atPath: destinationApp.path) {
            try? fm.removeItem(at: destinationApp)
        }

        do {
            try fm.moveItem(at: staging, to: destinationApp)
        } catch {
            throw InstallerError.copyFailed(error.localizedDescription)
        }
    }

    private func installWithAdminPrivileges(existing: [DetectedApp], destinationApp: URL) throws {
        func shQuote(_ s: String) -> String {
            "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let stagePath = destinationDirectory.appendingPathComponent(".A-Console-stage-\(UUID().uuidString).app").path
        var commands: [String] = [
            "set -e",
            "/usr/bin/ditto \(shQuote(payloadURL.path)) \(shQuote(stagePath))",
            "/usr/bin/xattr -dr com.apple.quarantine \(shQuote(stagePath)) || true"
        ]
        for old in existing {
            commands.append("/bin/rm -rf \(shQuote(old.url.path))")
        }
        commands.append("/bin/rm -rf \(shQuote(destinationApp.path))")
        commands.append("/bin/mv \(shQuote(stagePath)) \(shQuote(destinationApp.path))")
        let shellScript = commands.joined(separator: "; ")
        let appleScript = "do shell script " + appleScriptQuote(shellScript) + " with administrator privileges"

        let osa = Process()
        let errPipe = Pipe()
        osa.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        osa.arguments = ["-e", appleScript]
        osa.standardOutput = FileHandle.nullDevice
        osa.standardError = errPipe
        try osa.run()
        osa.waitUntilExit()
        guard osa.terminationStatus == 0 else {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "用户取消或授权失败"
            throw InstallerError.permissionDenied(errText)
        }
    }

    private func appleScriptQuote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    @discardableResult
    private func runTool(_ tool: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        let errPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(process.terminationStatus)"
            throw InstallerError.copyFailed(msg)
        }
        return process.terminationStatus
    }
}

@MainActor
final class InstallerViewModel: ObservableObject {
    enum Phase {
        case ready
        case installing(String)
        case finished(URL, [DetectedApp])
        case failed(String)
    }

    @Published private(set) var phase: Phase = .ready
    @Published private(set) var detectedOldVersions: [DetectedApp] = []
    @Published private(set) var targetVersion: String = ""
    private var engine: InstallerEngine?

    init() {
        do {
            let engine = try InstallerEngine()
            self.engine = engine
            self.targetVersion = engine.payloadVersion
            self.detectedOldVersions = engine.scanInstalledVersions()
        } catch {
            self.phase = .failed(error.localizedDescription)
        }
    }

    func startInstall() {
        guard let engine else { return }
        phase = .installing("正在准备安装…")
        Task {
            do {
                let result = try await engine.install { stage in
                    Task { @MainActor in
                        self.phase = .installing(stage)
                    }
                }
                self.phase = .finished(result.installedURL, result.removed)
            } catch {
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    func openInstalledApp(_ url: URL) {
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
            Task { @MainActor in
                NSApplication.shared.terminate(nil)
            }
        }
    }
}

struct InstallerRootView: View {
    @StateObject private var model = InstallerViewModel()

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                Text(model.targetVersion.isEmpty ? "安装 A Console" : "安装 A Console \(model.targetVersion)")
                    .font(.system(size: 18, weight: .semibold))
            }

            switch model.phase {
            case .ready:
                if model.detectedOldVersions.isEmpty {
                    Text("将自动安装到「应用程序」(/Applications/A Console.app)。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    let versions = model.detectedOldVersions.map(\.version).joined(separator: "、")
                    Text("检测到已安装旧版本（\(versions)）。\n安装时将自动关闭并删除旧版本，本机配置与授权保留不变。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    Button("取消") { NSApplication.shared.terminate(nil) }
                        .keyboardShortcut(.cancelAction)
                    Button(model.detectedOldVersions.isEmpty ? "立即安装" : "删除旧版并安装") {
                        model.startInstall()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                }

            case .installing(let stage):
                ProgressView()
                    .controlSize(.regular)
                Text(stage)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Spacer(minLength: 0)

            case .finished(let installedURL, let removed):
                Label("新版安装完成", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.green)
                Text(removed.isEmpty
                     ? "已安装至 /Applications/A Console.app"
                     : "已自动移除 \(removed.count) 个旧版本，并更新至 \(model.targetVersion)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    Button("完成") { NSApplication.shared.terminate(nil) }
                    Button("打开 A Console") { model.openInstalledApp(installedURL) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                }

            case .failed(let reason):
                Label("安装未完成", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.orange)
                Text(reason)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    Button("关闭") { NSApplication.shared.terminate(nil) }
                    Button("重试") { model.startInstall() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(26)
        .frame(width: 430, height: 270)
    }
}

final class InstallerAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct AConsoleInstallerMain {
    static func main() async {
        let args = CommandLine.arguments
        if args.contains("--headless-install") {
            await runHeadless(args: args)
            return
        }
        await MainActor.run {
            let app = NSApplication.shared
            let delegate = InstallerAppDelegate()
            app.delegate = delegate
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 430, height: 270),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "安装 A Console"
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.center()
            window.contentView = NSHostingView(rootView: InstallerRootView())
            window.makeKeyAndOrderFront(nil)
            withExtendedLifetime(delegate) {
                app.run()
            }
        }
    }

    private static func runHeadless(args: [String]) async {
        func option(_ flag: String) -> [String] {
            var values: [String] = []
            var index = 1
            while index < args.count {
                if args[index] == flag, index + 1 < args.count {
                    values.append(args[index + 1])
                    index += 2
                } else {
                    index += 1
                }
            }
            return values
        }
        let destPath = option("--applications-dir").first ?? "/Applications"
        let extraPaths = option("--extra-search-dir").map { URL(fileURLWithPath: $0, isDirectory: true) }
        let payloadPath = option("--payload").first.map { URL(fileURLWithPath: $0, isDirectory: true) }
        do {
            let engine: InstallerEngine
            if let payloadPath {
                engine = try InstallerEngine(
                    payloadURL: payloadPath,
                    destinationDirectory: URL(fileURLWithPath: destPath, isDirectory: true),
                    extraSearchDirectories: extraPaths
                )
            } else {
                engine = try InstallerEngine(
                    destinationDirectory: URL(fileURLWithPath: destPath, isDirectory: true),
                    extraSearchDirectories: extraPaths
                )
            }
            let result = try await engine.install(allowAdminPrompt: false)
            let output: [String: Any] = [
                "ok": true,
                "version": engine.payloadVersion,
                "installed": result.installedURL.path,
                "removed": result.removed.map { ["path": $0.url.path, "version": $0.version, "bundleID": $0.bundleID] }
            ]
            let data = try JSONSerialization.data(withJSONObject: output)
            FileHandle.standardOutput.write(data + Data([10]))
        } catch {
            let output: [String: Any] = ["ok": false, "error": error.localizedDescription]
            if let data = try? JSONSerialization.data(withJSONObject: output) {
                FileHandle.standardOutput.write(data + Data([10]))
            }
            exit(1)
        }
    }
}
