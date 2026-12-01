import Combine
import Foundation
#if os(iOS)
import UIKit
#endif
#if canImport(ACBridge)
import ACBridge
#endif

public enum LoopbackMode: String, CaseIterable, Identifiable {
    case amneziaWG
    case localDevVPN
    public var id: String { rawValue }
    public var title: String { self == .amneziaWG ? "AmneziaWG（国区）" : "LocalDevVPN" }
}

public enum LoopbackConfiguration {
    /// Upstream EMProxy's public development key pair. This is a local relay,
    /// not a security boundary. Device access still requires lockdown pairing.
    public static let text = """
    [Interface]
    PrivateKey = AIIeeUDvk3NeAFJ9BWCQvPJize/9WZibMnGJ/0rt5k4=
    Address = 10.7.0.10/24

    [Peer]
    PublicKey = kHDoekeYhBvfW9a9UQ+UCmpbG423eejTjcjW+DT+JF0=
    AllowedIPs = 10.7.0.1/32
    Endpoint = 127.0.0.1:51820
    PersistentKeepalive = 5
    """ + "\n"

    public static func export(to directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("AConsole-Local.conf")
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }
}

@MainActor
public final class LoopbackProxyModel: ObservableObject {
    @Published public private(set) var isRunning = false
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var configurationURL: URL?
    #if os(iOS)
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif

    public init() {}

    public func holdBackgroundWindowForHandshake() {
        #if os(iOS)
        guard isRunning, backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "AConsoleWireGuardHandshake") { [weak self] in
            Task { @MainActor in
                self?.endBackgroundWindow()
            }
        }
        #endif
    }

    public func endBackgroundWindow() {
        #if os(iOS)
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
        #endif
    }

    public func start() {
        guard !isRunning else { return }
        #if canImport(ACBridge)
        let status = ac_loopback_start()
        isRunning = status == 0
        errorMessage = isRunning ? nil : "本机转发启动失败（\(status)），请重新打开 App 后重试。"
        #else
        errorMessage = "当前构建未包含本机连接库。"
        #endif
        AcceptanceLog.record("proxy_start", fields: ["running": isRunning])
    }

    public func stop() {
        guard isRunning else { return }
        #if canImport(ACBridge)
        let status = ac_loopback_stop()
        if status != 0 && status != -1 {
            errorMessage = "停止本机转发失败（\(status)）。"
            return
        }
        #endif
        isRunning = false
        AcceptanceLog.record("proxy_stop")
    }

    public func prepareConfiguration() {
        do {
            configurationURL = try LoopbackConfiguration.export(
                to: FileManager.default.temporaryDirectory.appendingPathComponent("Loopback", isDirectory: true))
            errorMessage = nil
        } catch {
            errorMessage = "无法导出连接配置：\(error.localizedDescription)"
        }
    }
}
