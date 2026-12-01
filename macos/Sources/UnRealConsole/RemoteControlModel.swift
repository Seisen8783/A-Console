import AppKit
import Foundation
import CoreImage.CIFilterBuiltins

@MainActor
final class RemoteControlModel: ObservableObject {
    static let shared = RemoteControlModel()
    @Published private(set) var running = false
    @Published private(set) var starting = false
    @Published private(set) var message = "本机远控未启动"
    @Published private(set) var publicRunning = false
    @Published private(set) var publicConnecting = false
    struct PairedBrowser: Identifiable, Decodable { let id: String; let name: String; let expires: Double; let fingerprint: String }
    @Published private(set) var pairedBrowsers: [PairedBrowser] = []
    @Published private(set) var pairingQueue: [[String: Any]] = []
    private var pairingAlertID: String?
    private var pairingAlert: ConsolePairingAlert?

    private var tunnel: Process?
    private var renewal: Task<Void, Never>?
    private var localLink: URL?
    private var publicLease: Double = 0
    @Published private(set) var link: URL?
    private var backend: Process?
    private var gateway: Process?
    private var gatewayInput: FileHandle?
    private var directory: URL?
    private var activity: NSObjectProtocol?
    private var selectedDevice = ""
    private var generation = UUID()
    private var autoConnectPublic = false

    private var hasActiveGrant: Bool {
        guard let invitation = RemoteProfileModel.shared.invitation else { return false }
        return FriendActivation.shared.hasGrant(invitation)
    }

    var statusLabel: String {
        if starting { return "正在启动" }
        if publicConnecting { return "正在连接公网" }
        if publicRunning { return "公网已开启" }
        if running { return "仅本机已开启" }
        return "已停止"
    }

    func start() {
        guard !running, !starting else { return }
        guard !RemoteProfileModel.shared.loading else { message = "正在读取本机安全配置，请稍后重试"; return }
        let model = ConsoleModel.shared
        if model.deviceID.isEmpty {
            starting = true
            message = "正在检测 USB iPhone…"
            let current = UUID()
            generation = current
            Task { [weak self] in
                let found = await model.ensureDeviceSelected()
                guard let self, self.generation == current, self.starting else { return }
                self.starting = false
                guard found != nil else {
                    self.message = "未检测到 USB iPhone，请用数据线连接手机并解锁信任此 Mac"
                    return
                }
                self.startWithSelectedDevice()
            }
            return
        }
        startWithSelectedDevice()
    }

    private func startWithSelectedDevice() {
        guard !running else { return }
        guard !RemoteProfileModel.shared.loading else { message = "正在读取本机安全配置，请稍后重试"; return }
        let model = ConsoleModel.shared
        guard !model.deviceID.isEmpty else { message = "未检测到 USB iPhone，请用数据线连接手机并解锁信任此 Mac"; return }
        guard let launcher = ConsoleModel.bridgeLauncher,
              let script = Bundle.module.url(forResource: "remote_server", withExtension: "py"),
              let page = Bundle.module.url(forResource: "RemoteWeb", withExtension: nil)?.appendingPathComponent("index.html")
        else { message = "缺少远控运行资源"; return }
        let override = ProcessInfo.processInfo.environment["A_CONSOLE_REMOTE_EXECUTABLE"]
        let executable = override.map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.resourceURL?.appendingPathComponent("remote/iphone-control")
        guard let executable, FileManager.default.isExecutableFile(atPath: executable.path) else {
            message = "安装包缺少已校验的远控工具，请使用包含远控组件的新版安装包"
            return
        }
        do {
            let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("AConsole/RemoteRuntime")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let run = URL(fileURLWithPath: "/tmp/ac-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: run, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            directory = run
            selectedDevice = model.deviceID
            let socket = run.appendingPathComponent("ctl.sock")
            let daemon = Process()
            daemon.executableURL = executable
            daemon.arguments = ["--data-dir", root.appendingPathComponent("data").path, "--socket", socket.path, "daemon"]
            var env = ProcessInfo.processInfo.environment
            env["XDG_CONFIG_HOME"] = root.appendingPathComponent("config").path
            env["IPHONE_UDID"] = selectedDevice
            env["ICTL_IOS_BACKEND"] = "auto"
            // Ignore unrelated global instance and task settings.
            for key in ["IPHONE_CONTROL_INSTANCE", "IPHONE_CONTROL_TASK_TOKEN", "ICTL_SOCKET", "ICTL_DATA_DIR"] {
                env.removeValue(forKey: key)
            }
            daemon.environment = env
            daemon.standardOutput = FileHandle.nullDevice
            daemon.standardError = FileHandle.nullDevice
            try daemon.run()
            backend = daemon
            running = true
            message = "正在连接手机；iOS 26 需要预先准备 WDA"
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "A Console 本机远程控制")
            let current = UUID(); generation = current
            daemon.terminationHandler = { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == current else { return }
                    self.stop(); self.message = "手机控制后台已退出，请重新连接"
                }
            }
            Task { [weak self] in
                for _ in 0..<100 {
                    guard let self, self.running, self.generation == current else { return }
                    if FileManager.default.fileExists(atPath: socket.path) {
                        self.launchGateway(launcher: launcher, script: script, page: page, socket: socket, generation: current)
                        return
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                guard let self, self.generation == current else { return }
                self.stop(); self.message = "远控后台启动超时"
            }
        } catch { stop(); message = "远控启动失败，请检查运行资源及本机权限" }
    }

    private func launchGateway(launcher: (url: URL, prefix: [String]), script: URL, page: URL, socket: URL, generation current: UUID) {
        let task = Process(), output = Pipe(), input = Pipe()
        task.executableURL = launcher.url
        task.arguments = launcher.prefix + ["-I", "-B", "-u", script.path, "--socket", socket.path,
                                             "--udid", selectedDevice, "--page", page.path,
                                             "--trust-file", FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AConsole/RemoteRuntime/browser-pairing.json").path]
        task.standardOutput = output; task.standardInput = input; task.standardError = FileHandle.nullDevice
        gateway = task; gatewayInput = input.fileHandleForWriting
        do { try task.run() }
        catch { stop(); message = "无法启动本机网页服务"; return }
        task.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.stop(); self.message = "本机网页服务已退出"
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let reader = output.fileHandleForReading
            var buffer = Data()
            while true {
                let part = reader.availableData
                if part.isEmpty { break }
                buffer.append(part)
                if buffer.count > 6 * 1024 * 1024 { task.terminate(); break }
                while let end = buffer.firstIndex(of: 10) {
                    let line = Data(buffer.prefix(upTo: end)); buffer.removeSubrange(...end)
                    Task { @MainActor in
                        guard let self, self.generation == current else { return }
                        self.receive(line)
                    }
                }
            }
        }
    }

    private func receive(_ data: Data) {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if event["kind"] as? String == "pair-error" {
            message = "浏览器授权操作未完成，请检查本机文件权限后重试"
        } else if event["kind"] as? String == "pair-request" {
            guard let id = event["id"] as? String, id.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil,
                  let name = event["name"] as? String, name.count <= 60,
                  let code = event["code"] as? String, code.range(of: "^[0-9]{6}$", options: .regularExpression) != nil,
                  let expires = event["expires"] as? Double, expires > Date().timeIntervalSince1970,
                  expires <= Date().timeIntervalSince1970 + 130, pairingQueue.count < 3 else { return }
            pairingQueue.append(event); presentPairing()
        } else if event["kind"] as? String == "pair-devices", let values = event["devices"],
                  let data = try? JSONSerialization.data(withJSONObject: values),
                  let devices = try? JSONDecoder().decode([PairedBrowser].self, from: data), devices.count <= 100 {
            pairedBrowsers = devices
        } else if event["kind"] as? String == "ready", let address = event["url"] as? String,
           let url = URL(string: address), url.host == "127.0.0.1", url.scheme == "http" {
            localLink = url
            if autoConnectPublic, hasActiveGrant {
                autoConnectPublic = false
                link = nil
                startPublic()
            } else {
                autoConnectPublic = false
                link = url
                message = hasActiveGrant ? "本机网页已就绪；可点击“启用公网远控”生成公网地址" : "本机网页已就绪；请先在左侧导入并激活好友配置以启用公网远控"
            }
        } else if event["kind"] as? String == "host-request", let id = event["id"] as? String,
                  let action = event["action"] as? String {
            let deadline = event["expiresAt"] as? Double ?? 0
            let result = deadline > Date().timeIntervalSince1970 ? execute(action, payload: event["payload"] as? [String: Any] ?? [:]) : (ok: false, state: [String: Any]())
            if let line = try? JSONSerialization.data(withJSONObject: ["id": id, "ok": result.ok, "state": result.state]) {
                try? gatewayInput?.write(contentsOf: line + Data([10]))
            }
        }
    }

    private func execute(_ action: String, payload: [String: Any] = [:]) -> (ok: Bool, state: [String: Any]) {
        let m = ConsoleModel.shared
        let bound = m.deviceID == selectedDevice
        var allowed: [String] = []
        if bound {
            if m.canAnchor { allowed.append("anchor") }
            if m.canPlay && !m.playing { allowed.append("start") }
            if m.playing && !m.paused && !m.stopping { allowed.append("pause") }
            if m.playing && m.paused && m.canPlay { allowed.append("resume") }
            if m.canRestart { allowed.append("restart") }
            if m.canRestore { allowed.append("restore") }
            if m.canSeek { allowed.append("seek") }
            if !m.busy { allowed += ["bundled", "campus", "refresh", "dismissPending", "import"] }
            if m.canEditSettings { allowed.append("setting") }
        }
        var ok = action == "snapshot"
        if allowed.contains(action) {
            ok = true
            switch action {
            case "anchor": m.locateStart()
            case "start", "resume": m.start()
            case "pause": m.pause()
            case "restart": m.restart()
            case "restore": m.restore()
            case "seek":
                guard let seconds = payload["seconds"] as? Double, seconds.isFinite,
                      seconds >= 0, seconds <= m.totalDuration else { return (false, [:]) }
                m.seek(to: seconds)
            case "setting": ok = applyRemoteSetting(payload, model: m)
            case "bundled": m.loadBundledTrack()
            case "campus": m.applyCampusRunPreset()
            case "refresh": m.refresh()
            case "dismissPending": m.dismissPending()
            case "import":
                guard let name = payload["name"] as? String, let encoded = payload["data"] as? String,
                      let data = Data(base64Encoded: encoded), !data.isEmpty, data.count <= 4 * 1024 * 1024,
                      ["gpx", "xml", "kml", "kmz"].contains(URL(fileURLWithPath: name).pathExtension.lowercased()) else { return (false, [:]) }
                do {
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AConsole-WebTracks/" + UUID().uuidString)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    let file = folder.appendingPathComponent(URL(fileURLWithPath: name).lastPathComponent)
                    try data.write(to: file, options: .atomic)
                    m.loadLocalTrack(file)
                    ok = m.importError == nil
                } catch { ok = false }
            default: ok = false
            }
        }
        return (ok, ["route": m.route?.name ?? "", "status": bound ? m.status : "Mac 已切换设备，请停止并重新启动远控",
                     "elapsed": m.elapsed, "duration": m.totalDuration, "meters": m.simulatedMeters,
                     "totalMeters": m.totalMeters, "allowed": allowed, "paused": m.paused,
                     "playing": m.playing, "busy": m.busy, "bound": bound,
                     "device": m.devices.first(where: { $0.id == selectedDevice })?.name ?? "iPhone",
                     "deviceDetail": m.devices.first(where: { $0.id == selectedDevice })?.version ?? "",
                     "pointIndex": m.pointIndex ?? 0, "pointCount": m.timeline.count,
                     "currentLap": m.currentLap, "totalLaps": m.timelineLaps, "showsLap": m.showsLap,
                     "previewIndex": m.previewIndex ?? 0,
                     "preview": remotePreview(m),
                     "pending": m.pendingID.map { String($0.suffix(5)) } ?? "",
                     "error": m.error ?? m.importError ?? m.route?.timingIssue ?? "",
                     "settings": ["trackSource": m.trackSource.rawValue, "coordinateSystem": m.coordinateSystem.rawValue,
                                  "reportAlignment": m.reportAlignment.rawValue, "east": m.calibration.eastMeters,
                                  "north": m.calibration.northMeters, "pace": m.paceInput,
                                  "centerline": m.useCenterline, "hasLoop": m.loop != nil,
                                  "loopDetail": m.loop.map { "由 \($0.sourceLaps) 圈拟合 · 每圈约 \(Int($0.meters.rounded())) 米" } ?? "",
                                  "lengthMode": m.lengthMode.rawValue, "laps": m.lapsInput,
                                  "kilometers": m.targetKilometers, "canEdit": m.canEditSettings,
                                  "hasPace": m.route?.untimedSegments != nil]])
    }

    private func applyRemoteSetting(_ payload: [String: Any], model m: ConsoleModel) -> Bool {
        guard let key = payload["key"] as? String else { return false }
        // Match the desktop's individual controls, including edits allowed while paused.
        if m.busy && !["pace", "laps"].contains(key) { return false }
        switch key {
        case "coordinateSystem":
            guard m.trackSource != .bundled, let raw = payload["value"] as? String,
                  let value = CoordinateSystem(rawValue: raw) else { return false }
            m.setCoordinateSystem(value)
        case "reportAlignment":
            guard let raw = payload["value"] as? String, let value = ReportAlignment(rawValue: raw) else { return false }
            m.setReportAlignment(value)
        case "lengthMode":
            guard let raw = payload["value"] as? String, let value = LengthMode(rawValue: raw) else { return false }
            m.setLengthMode(value)
        case "centerline":
            guard m.loop != nil, let value = payload["value"] as? Bool else { return false }
            m.setCenterline(value)
        case "pace":
            guard m.route?.untimedSegments != nil, let value = payload["value"] as? String, ReplayPace.parse(value) != nil else { return false }
            m.setPace(value)
        case "laps", "kilometers", "east", "north":
            guard let value = payload["value"] as? Double, value.isFinite else { return false }
            switch key {
            case "laps":
                guard (1...99).contains(value), value.rounded() == value else { return false }
                m.setLaps(String(Int(value)))
            case "kilometers":
                guard (0.001...1000).contains(value) else { return false }
                m.setTargetKilometers(String(value))
            case "east", "north":
                guard abs(value) <= 100000 else { return false }
                m.setCalibration(eastMeters: key == "east" ? value : m.calibration.eastMeters,
                                 northMeters: key == "north" ? value : m.calibration.northMeters)
            default: return false
            }
        default: return false
        }
        return true
    }

    private func remotePreview(_ m: ConsoleModel) -> [[Double]] {
        guard let points = m.route?.points, !points.isEmpty else { return [] }
        // Bound polling payloads for large tracks; retain indices for locating the live marker.
        let step = max(1, Int(ceil(Double(points.count) / 1200)))
        var indices = Array(stride(from: 0, to: points.count, by: step))
        if indices.last != points.count - 1 { indices.append(points.count - 1) }
        let boundaries = m.route?.segmentStarts.sorted() ?? []
        var boundary = 0
        return indices.enumerated().map { position, index in
            let previous = position > 0 ? indices[position - 1] : -1
            while boundary < boundaries.count && boundaries[boundary] <= previous { boundary += 1 }
            let separated = boundary < boundaries.count && boundaries[boundary] <= index
            return [points[index].longitude, points[index].latitude, Double(index), separated ? 1 : 0]
        }
    }

    func startPublic() {
        guard running, !publicRunning, !publicConnecting, let localLink, let port = localLink.port,
              let invitation = RemoteProfileModel.shared.invitation else {
            message = "请先激活好友配置并启动本机远控"; return
        }
        let current = generation
        publicConnecting = true
        message = "正在验证本机授权并配置专属隧道"
        Task { [self] in
            defer { if generation == current { publicConnecting = false } }
            do {
                let config = try await FriendActivation.shared.runtime(for: invitation, port: port)
                guard running, generation == current, let directory else { return }
                let bundled = Bundle.main.resourceURL?.appendingPathComponent("remote/cloudflared")
                let dev = ProcessInfo.processInfo.environment["A_CONSOLE_CLOUDFLARED"].map { URL(fileURLWithPath: $0) }
                guard let executable = dev ?? bundled, FileManager.default.isExecutableFile(atPath: executable.path) else {
                    throw ProfileError.invalid
                }
                let tokenFile = directory.appendingPathComponent("tunnel-token")
                try Data(config.tunnelToken.utf8).write(to: tokenFile, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFile.path)
                configurePublic(config)
                let process = Process()
                process.executableURL = executable
                process.arguments = ["tunnel", "--no-autoupdate", "--protocol", "http2", "run", "--token-file", tokenFile.path]
                process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
                try process.run(); tunnel = process; publicRunning = true; presentPairing()
                process.terminationHandler = { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.generation == current else { return }
                        self.stopPublic(); self.message = "公网隧道已断开，本机控制和回放继续运行"
                    }
                }
                var address = URLComponents(url: config.publicOrigin, resolvingAgainstBaseURL: false)!
                address.fragment = nil; link = address.url
                message = "公网隧道正在连接，可打开控制网页检查"
                renewal = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 60_000_000_000)
                        guard let self, !Task.isCancelled, self.generation == current, self.publicRunning else { return }
                        do {
                            let updated = try await FriendActivation.shared.runtime(for: invitation, port: port)
                            guard self.generation == current, self.publicRunning else { return }
                            self.configurePublic(updated)
                        } catch {
                            self.message = "云端授权暂时无法刷新，本机回放继续运行"
                            if Date().timeIntervalSince1970 >= self.publicLease { self.stopPublic() }
                        }
                    }
                }
            } catch {
                guard generation == current else { return }
                stopPublic(); message = "公网连接未启用，请检查授权、云端配置和隧道运行资源"
            }
        }
    }
    private func configurePublic(_ config: RemoteRuntimeConfiguration) {
        publicLease = config.leaseExpires
        if let line = try? JSONSerialization.data(withJSONObject: ["kind": "remote-config",
            "origin": config.publicOrigin.absoluteString, "aud": config.accessAud ?? "",
            "team": config.accessTeamDomain ?? "", "mode": config.authMode ?? "access", "email": config.email, "expires": config.leaseExpires]) {
            try? gatewayInput?.write(contentsOf: line + Data([10]))
        }
    }
    func stopPublic() {
        renewal?.cancel(); renewal = nil
        if let tunnel, tunnel.isRunning { tunnel.terminate() }
        tunnel = nil; publicRunning = false; publicConnecting = false; publicLease = 0; link = localLink
        pairedBrowsers = []; pairingQueue = []
        if let alert = pairingAlert { if let parent = alert.window.sheetParent { parent.endSheet(alert.window, returnCode: .abort) }; alert.window.orderOut(nil) }; pairingAlert = nil; pairingAlertID = nil
        try? gatewayInput?.write(contentsOf: Data("{\"kind\":\"remote-config\",\"expires\":0}\n".utf8))
    }
    func revokeBrowser(_ id: String) {
        guard publicRunning else { return }
        sendPairMessage(["kind": "pair-revoke", "id": id])
    }
    private func sendPairMessage(_ value: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: value) { try? gatewayInput?.write(contentsOf: data + Data([10])) }
    }
    func decidePairing(_ id: String, approve: Bool) {
        guard let request = pairingQueue.first(where: { $0["id"] as? String == id }) else { return }
        pairingQueue.removeAll { $0["id"] as? String == id }
        let valid = (request["expires"] as? Double ?? 0) > Date().timeIntervalSince1970
        sendPairMessage(["kind": "pair-decision", "id": id, "approve": approve && valid])
        if pairingAlertID == id, let alert = pairingAlert {
            pairingAlert = nil; pairingAlertID = nil
            if let parent = alert.window.sheetParent { parent.endSheet(alert.window, returnCode: .abort) }
            alert.window.orderOut(nil)
        }
        presentPairing()
    }
    private func presentPairing() {
        guard pairingAlert == nil, publicRunning else { return }
        pairingQueue.removeAll { ($0["expires"] as? Double ?? 0) <= Date().timeIntervalSince1970 }
        guard !pairingQueue.isEmpty, var parent = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }) else { return }
        // Attach to the visible sheet rather than queueing behind the configuration sheet.
        while let sheet = parent.attachedSheet { parent = sheet }
        let request = pairingQueue[0], current = generation
        guard let id = request["id"] as? String, let name = request["name"] as? String, let code = request["code"] as? String else { return }
        let alert = ConsolePairingAlert(name: name, code: code)
        pairingAlert = alert; pairingAlertID = id
        NSApp.activate(ignoringOtherApps: true)
        alert.beginSheetModal(for: parent) { [weak self] result in
            Task { @MainActor in
                guard let self, self.generation == current, self.pairingAlertID == id else { return }
                self.pairingAlert = nil; self.pairingAlertID = nil
                self.decidePairing(id, approve: result == .alertFirstButtonReturn)
                self.presentPairing()
            }
        }
    }
    var displayLink: String {
        if publicConnecting && !publicRunning { return "正在连接公网隧道…" }
        guard let link, var url = URLComponents(url: link, resolvingAgainstBaseURL: false) else { return "" }
        url.fragment = nil
        let raw = url.string ?? ""
        return publicRunning ? raw : "仅本机：\(raw)"
    }
    var qrImage: NSImage? {
        guard publicRunning, let link else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.absoluteString.utf8)
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: 180, height: 180))
    }
    func connectPublic() {
        if running { startPublic() } else { autoConnectPublic = true; start() }
    }
    func generateLink() {
        guard FriendActivation.shared.publicAddress(for: RemoteProfileModel.shared.invitation) == nil else { return }
        if running {
            if publicRunning {
                message = "公网控制链接已生成"
            } else if publicConnecting {
                message = "公网隧道正在连接，请稍候"
            } else if hasActiveGrant {
                startPublic()
            } else {
                message = "本机控制链接已生成；请先在左侧导入并激活好友配置以启用公网远控"
            }
        } else {
            autoConnectPublic = true
            start()
        }
    }
    func copyLink() {
        guard let address = FriendActivation.shared.publicAddress(for: RemoteProfileModel.shared.invitation) ?? link else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address.absoluteString, forType: .string)
        message = publicRunning ? "已复制公网控制链接" : "已复制本机控制链接，仅可在这台 Mac 打开"
    }
    func openPage() {
        if let address = FriendActivation.shared.publicAddress(for: RemoteProfileModel.shared.invitation) ?? link { NSWorkspace.shared.open(address) }
    }
    func stop() {
        generation = UUID()
        starting = false
        autoConnectPublic = false
        stopPublic()
        localLink = nil
        try? gatewayInput?.close(); gatewayInput = nil
        if let gateway, gateway.isRunning { gateway.terminate() }
        if let backend, backend.isRunning { backend.terminate() }
        let oldGateway = gateway, oldBackend = backend, oldDirectory = directory
        gateway = nil; backend = nil; link = nil; running = false
        Task {
            for _ in 0..<100 {
                if oldGateway?.isRunning != true && oldBackend?.isRunning != true {
                    if let oldDirectory { try? FileManager.default.removeItem(at: oldDirectory) }
                    return
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        // Keep the private socket directory until processes have actually exited; next launch uses a fresh one.
        directory = nil
        message = "本机远控已停止；回放由 Mac 独立管理"
    }
}
