import SwiftUI
import TrackCore
import UniformTypeIdentifiers

@MainActor
public final class MobileSettings: ObservableObject {
    public static let defaultLoopbackPort: UInt16 = 62078

    @Published public var connectionMode: LoopbackMode {
        didSet { UserDefaults.standard.set(connectionMode.rawValue, forKey: "ac.mobile.loopback.mode") }
    }
    @Published public var loopbackHost: String {
        didSet { UserDefaults.standard.set(loopbackHost, forKey: "ac.mobile.loopback.host") }
    }

    public init() {
        self.connectionMode = UserDefaults.standard.string(forKey: "ac.mobile.loopback.mode")
            .flatMap(LoopbackMode.init(rawValue:)) ?? .amneziaWG
        self.loopbackHost = UserDefaults.standard.string(forKey: "ac.mobile.loopback.host") ?? "10.7.0.1"
    }

    public var loopbackPort: UInt16 {
        if let data = try? PairingStore.load(), let summary = try? PairingStore.validate(data), summary.isRemote {
            return 49152
        }
        return Self.defaultLoopbackPort
    }

    public var ddiDirectoryURL: URL {
        DDIStore.defaultRestoreDirectory
    }

    public func makeSessionConfiguration() -> DeviceSession.Configuration {
        let hasValidDDI = DDIStore.inspect(at: ddiDirectoryURL) != nil
        return DeviceSession.Configuration(host: loopbackHost,
                                           port: loopbackPort,
                                           timeout: .seconds(15),
                                           ddiRestoreDirectory: hasValidDDI ? ddiDirectoryURL : nil)
    }
}

public enum IncomingFileKind: Equatable, Sendable {
    case pairing
    case track
    case ddiArchive
    case unsupported

    public static func classify(_ url: URL) -> IncomingFileKind {
        switch url.pathExtension.lowercased() {
        case "mobiledevicepairing", "plist":
            return .pairing
        case "gpx", "kml", "kmz":
            return .track
        case "zip":
            return .ddiArchive
        default:
            return .unsupported
        }
    }
}

public struct MobileRootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var engine: ReplayEngine
    @StateObject private var keepAlive = LocationKeepAlive()
    @StateObject private var settings = MobileSettings()
    @StateObject private var proxy = LoopbackProxyModel()
    @State private var acceptanceActionStarted = false
    @State private var acceptanceStopTask: Task<Void, Never>?
    @State private var acceptanceStatus: String?
    @State private var preflightItems: [PreflightItem] = []
    @State private var activeImporter: ActiveImporter?
    @State private var pairingSummary: PairingStore.Summary?
    @State private var ddiSummary: DDIStore.Summary?
    @State private var isScrubbing = false
    @State private var scrubSeconds: Double = 0
    @State private var alertMessage: String?

    public enum ActiveImporter: Identifiable {
        case track
        case pairing
        case ddi

        public var id: Self { self }
    }

    private let trackTypes = ["gpx", "kmz", "kml"].compactMap { UTType(filenameExtension: $0) } + [.xml]
    private let pairingTypes = ([UTType(filenameExtension: "mobiledevicepairing")].compactMap { $0 }) + [.propertyList, .xml, .data]

    public init(connector: any DeviceBridgeConnecting) {
        let session = DeviceSession(connector: connector)
        _engine = StateObject(wrappedValue: ReplayEngine(session: session))
    }

    public var body: some View {
        TabView {
            replayTab
                .tabItem { Label("回放", systemImage: "play.circle.fill") }
            preflightTab
                .tabItem { Label("连接预检", systemImage: "checklist") }
            OnboardingMobileView()
                .tabItem { Label("引导", systemImage: "questionmark.circle") }
            SettingsMobileView(settings: settings,
                               proxy: proxy,
                               pairingSummary: $pairingSummary,
                               ddiSummary: $ddiSummary,
                               onImportPairing: { activeImporter = .pairing },
                               onImportDDI: { activeImporter = .ddi })
                .disabled(engine.isPlayingOrPaused)
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .task {
            AcceptanceLog.record("app_started")
            do {
                try AcceptanceLog.importTestPairingIfRequested()
            } catch {
                AcceptanceLog.record("pairing_import_error", fields: ["reason": error.localizedDescription])
                alertMessage = "测试凭证导入失败：\(error.localizedDescription)"
            }
            if settings.connectionMode == .amneziaWG { proxy.start() }
            proxy.prepareConfiguration()
            engine.loadBundledTrack()
            if let data = try? PairingStore.load() {
                pairingSummary = try? PairingStore.validate(data)
            }
            ddiSummary = DDIStore.inspect(at: settings.ddiDirectoryURL)
            await syncSessionAndProxy()
            await refreshPreflight()

            do {
                if let importedDDI = try await AcceptanceLog.importTestDDIIfRequested() {
                    ddiSummary = importedDDI
                    await syncSessionAndProxy()
                }
            } catch {
                AcceptanceLog.record("ddi_import_error", fields: ["reason": error.localizedDescription])
                alertMessage = "测试 DDI 导入失败：\(error.localizedDescription)"
            }
            await runAcceptanceActionIfRequested()
        }
        .onChange(of: scenePhase) { _, phase in
            AcceptanceLog.record("scene_phase", fields: ["phase": String(describing: phase)])
            switch phase {
            case .background:
                proxy.holdBackgroundWindowForHandshake()
            case .active:
                proxy.endBackgroundWindow()
                if settings.connectionMode == .amneziaWG { proxy.start() }
                Task { await refreshPreflight() }
            default:
                break
            }
        }
        .onChange(of: settings.connectionMode) { _, mode in
            if mode == .amneziaWG { proxy.start() } else { proxy.stop() }
            Task { await refreshPreflight() }
        }
        .onOpenURL { url in
            handleIncomingURL(url)
        }
        .fileImporter(
            isPresented: Binding(get: { activeImporter != nil }, set: { if !$0 { activeImporter = nil } }),
            allowedContentTypes: allowedTypes(for: activeImporter)
        ) { result in
            let target = activeImporter
            activeImporter = nil
            guard case let .success(url) = result, let target else { return }
            switch target {
            case .track:
                importTrack(url)
            case .pairing:
                importPairing(url)
            case .ddi:
                importDDI(url)
            }
        }
        .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func allowedTypes(for importer: ActiveImporter?) -> [UTType] {
        switch importer {
        case .track, .none:
            return trackTypes
        case .pairing:
            return pairingTypes
        case .ddi:
            return [.zip]
        }
    }

    private var replayTab: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TrackPreviewMap(route: engine.route, activePoint: activePoint)
                        .frame(height: 240)
                        .clipShape(RoundedRectangle(cornerRadius: 12))

                    statusCard

                    trackConfigSection

                    controlsSection
                }
                .padding()
            }
            .navigationTitle("A Console Mobile")
        }
    }

    private var activePoint: TrackPoint? {
        guard let index = engine.pointIndex, engine.timeline.indices.contains(index) else { return nil }
        return engine.timeline[index]
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let acceptanceStatus {
                Text(acceptanceStatus).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text(engine.statusMessage)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(readbackLabel)
                    .font(.caption)
                    .foregroundStyle(readbackColor)
            }
            if !engine.timeline.isEmpty {
                if engine.totalDuration > 0 {
                    Slider(
                        value: Binding(
                            get: { isScrubbing ? scrubSeconds : engine.elapsed },
                            set: { scrubSeconds = $0 }
                        ),
                        in: 0...engine.totalDuration
                    ) { editing in
                        if editing {
                            scrubSeconds = engine.elapsed
                            isScrubbing = true
                        } else {
                            let target = scrubSeconds
                            isScrubbing = false
                            Task { await engine.seek(to: target) }
                        }
                    }
                } else {
                    let completed = engine.pointIndex.map { $0 + 1 } ?? 0
                    ProgressView(value: Double(completed), total: Double(max(1, engine.timeline.count)))
                }
                HStack {
                    let displayElapsed = isScrubbing ? scrubSeconds : engine.elapsed
                    Text("\(TrackPipeline.formatDuration(displayElapsed)) / \(TrackPipeline.formatDuration(engine.totalDuration))")
                    if engine.lengthMode == .laps, let laps = engine.lapCount, laps > 1 {
                        Spacer()
                        Text("第 \(engine.currentLap)/\(laps) 圈")
                    }
                    Spacer()
                    Text("\(TrackPipeline.formatMeters(engine.simulatedMeters)) / \(TrackPipeline.formatMeters(engine.totalMeters))")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            if let error = engine.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var trackConfigSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("默认轨迹") { engine.loadBundledTrack() }
                    .buttonStyle(.bordered)
                Button("导入文件") { activeImporter = .track }
                    .buttonStyle(.bordered)
                Button("校园跑预设") { engine.applyCampusRunPreset() }
                    .buttonStyle(.borderedProminent)
            }
            .disabled(engine.isPlayingOrPaused)

            if engine.trackSource != .bundled {
                Picker("坐标基准", selection: $engine.coordinateSystem) {
                    ForEach(CoordinateSystem.allCases) { system in
                        Text(system.shortName).tag(system)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: engine.coordinateSystem) { _, _ in engine.rebuildRoute() }
                .disabled(engine.isPlayingOrPaused)
            }

            Picker("长度模式", selection: $engine.lengthMode) {
                ForEach(LengthMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: engine.lengthMode) { _, _ in engine.rebuildRoute() }
            .disabled(engine.isPlayingOrPaused)

            if engine.lengthMode == .laps && engine.loop != nil {
                Toggle("单圈中线拟合", isOn: $engine.useCenterline)
                    .font(.subheadline)
                    .onChange(of: engine.useCenterline) { _, _ in engine.rebuildRoute() }
                    .disabled(engine.isPlayingOrPaused)
            }

            HStack {
                Text("配速")
                TextField("7:29", text: $engine.paceInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                    .onChange(of: engine.paceInput) { _, _ in engine.rebuildRoute() }
                    .disabled(engine.isPlayingOrPaused)
                if engine.lengthMode == .laps {
                    Text("圈数")
                    TextField("1", text: $engine.lapsInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 54)
                        .onChange(of: engine.lapsInput) { _, _ in engine.rebuildTimeline() }
                        .disabled(engine.isActivelyPlaying)
                } else {
                    Text("公里")
                    TextField("1.50", text: $engine.targetKilometers)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 72)
                        .onChange(of: engine.targetKilometers) { _, _ in engine.rebuildRoute() }
                        .disabled(engine.isPlayingOrPaused)
                }
            }
        }
    }

    private var controlsSection: some View {
        VStack(spacing: 10) {
            HStack {
                Button("连接会话") {
                    Task { await connectSession() }
                }
                .buttonStyle(.bordered)
                .disabled(engine.isPlayingOrPaused)

                Button("定位到起点") {
                    keepAlive.requestPermission()
                    keepAlive.start { lat, lon in
                        engine.observeReadbackLocation(latitude: lat, longitude: lon)
                    }
                    Task {
                        await syncSessionAndProxy()
                        await engine.locateStart()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(engine.timeline.isEmpty || engine.isPlayingOrPaused)
            }

            HStack {
                if engine.state == .playing {
                    Button("暂停") { engine.pause() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(engine.state == .paused ? "继续回放" : "开始回放") {
                        keepAlive.requestPermission()
                        keepAlive.start { lat, lon in
                            engine.observeReadbackLocation(latitude: lat, longitude: lon)
                        }
                        Task {
                            await syncSessionAndProxy()
                            engine.startPlayback()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(engine.timeline.isEmpty)
                }

                Button("恢复真实定位", role: .destructive) {
                    Task {
                        await syncSessionAndProxy()
                        await engine.restoreRealLocation()
                        keepAlive.stop()
                    }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var preflightTab: some View {
        NavigationStack {
            List {
                ForEach(preflightItems) { item in
                    HStack {
                        statusIcon(for: item.status)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.body)
                            switch item.status {
                            case .passed:
                                EmptyView()
                            case .warning(let detail), .failed(let detail):
                                Text(detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("连接预检")
            .toolbar {
                Button("重新检查") {
                    Task { await refreshPreflight() }
                }
            }
        }
    }

    @ViewBuilder
    private func statusIcon(for status: PreflightItem.Status) -> some View {
        switch status {
        case .passed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .failed:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        }
    }

    private var readbackLabel: String {
        switch engine.readbackStatus {
        case .inactive: return "未校验"
        case .verifying: return "校验中"
        case .active(let m): return String(format: "生效 %.0fm", m)
        case .drifting(let m): return String(format: "偏离 %.0fm", m)
        case .unauthorized: return "未授权回读"
        }
    }

    private var readbackColor: Color {
        switch engine.readbackStatus {
        case .active: return .green
        case .drifting, .unauthorized: return .orange
        case .inactive, .verifying: return .secondary
        }
    }

    private func syncSessionAndProxy() async {
        if settings.connectionMode == .amneziaWG {
            proxy.start()
        }
        let pairingData = try? PairingStore.load()
        await engine.syncSessionConfiguration(
            pairingPlist: pairingData,
            configuration: settings.makeSessionConfiguration()
        )
    }

    private func refreshPreflight() async {
        let items = await PreflightChecker.run(
            loopbackHost: settings.loopbackHost,
            loopbackPort: settings.loopbackPort,
            connectionName: settings.connectionMode.title,
            locationAuth: keepAlive.authorizationStatus,
            sessionReady: [ReplayState.ready, .atStart, .playing, .paused, .finished].contains(engine.state),
            pendingRestore: engine.pendingRecord
        )
        preflightItems = items
        let loopbackPassed = items.first(where: { $0.id == "loopback" })?.status == .passed
        let wifiPassed = items.first(where: { $0.id == "wifi" })?.status == .passed
        AcceptanceLog.record("preflight", fields: ["loopback_ok": loopbackPassed, "wifi_ok": wifiPassed])
    }

    private func connectSession() async {
        do {
            if settings.connectionMode == .amneziaWG {
                proxy.start()
                guard proxy.isRunning else {
                    alertMessage = proxy.errorMessage
                    return
                }
            }
            guard let pairingData = try PairingStore.load() else {
                alertMessage = "请先在「设置」中导入从桌面版导出的配对文件。"
                return
            }
            await engine.connect(pairingPlist: pairingData, configuration: settings.makeSessionConfiguration())
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    /// Debug-only device acceptance entry point. It invokes the same engine and
    /// keep-alive paths as the UI and uses real elapsed time, without a debugger.
    private func runAcceptanceActionIfRequested() async {
        #if DEBUG && os(iOS)
        let args = ProcessInfo.processInfo.arguments
        guard !acceptanceActionStarted,
              let argument = args.first(where: { $0.hasPrefix("--acceptance-action=") }) else { return }
        acceptanceActionStarted = true
        let action = String(argument.dropFirst("--acceptance-action=".count))
        guard ["connect", "restore", "play"].contains(action) else { return }
        AcceptanceLog.record("acceptance_action", fields: ["action": action])
        acceptanceStatus = "真机测试：等待本机 VPN 握手…"
        AcceptanceLog.record("acceptance_waiting_loopback")
        let deadline = ContinuousClock.now.advanced(by: .seconds(150))
        while !(await PreflightChecker.probeLoopback(host: settings.loopbackHost, port: settings.loopbackPort)) {
            guard ContinuousClock.now < deadline else {
                acceptanceStatus = "真机测试：本机 VPN 握手未就绪"
                AcceptanceLog.record("acceptance_loopback_timeout")
                return
            }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
        AcceptanceLog.record("acceptance_loopback_ready")
        if action == "restore" {
            acceptanceStatus = "真机测试：恢复真实定位"
            await engine.restoreRealLocation()
            keepAlive.stop()
            acceptanceStatus = "真机测试：恢复操作已结束，请查看结果"
            return
        }
        acceptanceStatus = "真机测试：验证调试会话"
        await connectSession()
        guard action == "play", engine.state == .ready else { return }
        let durationArgument = args.first(where: { $0.hasPrefix("--acceptance-seconds=") })
        let seconds = durationArgument.flatMap { Int($0.dropFirst("--acceptance-seconds=".count)) } ?? 10800
        guard (30...10800).contains(seconds) else {
            AcceptanceLog.record("acceptance_invalid_duration")
            return
        }
        engine.loadBundledTrack()
        engine.lengthMode = .kilometers
        engine.targetKilometers = "30"
        engine.rebuildRoute()
        guard engine.totalDuration > Double(seconds) else {
            AcceptanceLog.record("acceptance_track_too_short")
            return
        }
        keepAlive.requestPermission()
        guard keepAlive.authorizationStatus == .authorizedAlways || keepAlive.authorizationStatus == .authorizedWhenInUse else {
            AcceptanceLog.record("acceptance_location_permission_required")
            return
        }
        keepAlive.start { latitude, longitude in
            engine.observeReadbackLocation(latitude: latitude, longitude: longitude)
        }
        await engine.locateStart()
        guard engine.state == .atStart else {
            keepAlive.stop()
            return
        }
        engine.startPlayback()
        acceptanceStatus = "真机测试：按真实时间运行 \(seconds) 秒"
        AcceptanceLog.record("acceptance_timed_run", fields: ["seconds": seconds])
        acceptanceStopTask = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            AcceptanceLog.record("acceptance_duration_elapsed", fields: ["seconds": seconds])
            await engine.restoreRealLocation()
            keepAlive.stop()
            acceptanceStatus = "真机测试：计时结束，请核对日志与恢复结果"
        }
        #endif
    }

    private func handleIncomingURL(_ url: URL) {
        guard !engine.isPlayingOrPaused else {
            alertMessage = "请先暂停并结束当前回放，再导入外部文件。"
            return
        }
        switch IncomingFileKind.classify(url) {
        case .pairing:
            importPairing(url)
        case .track:
            importTrack(url)
        case .ddiArchive:
            importDDI(url)
        case .unsupported:
            alertMessage = "不支持的文件格式：\(url.lastPathComponent)"
        }
    }

    private func importTrack(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        engine.loadTrack(from: url, source: .localFile)
    }

    private func importPairing(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            pairingSummary = try PairingStore.save(data)
            alertMessage = "配对文件已导入钥匙串。"
            Task {
                await syncSessionAndProxy()
                await refreshPreflight()
            }
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func importDDI(_ url: URL) {
        let targetDir = settings.ddiDirectoryURL
        Task {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let summary = try await Task.detached(priority: .userInitiated) {
                    try DDIStore.importArchive(from: url, to: targetDir)
                }.value
                ddiSummary = summary
                await syncSessionAndProxy()
                alertMessage = "DDI 镜像缓存已导入（共 \(summary.fileCount) 个文件）。设备重启后联网即可在手机上自动挂载。"
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }
}

public struct OnboardingMobileView: View {
    public init() {}

    public var body: some View {
        NavigationStack {
            List {
                Section("首次准备（仅需连一次电脑）") {
                    Label("1. 在 Mac / Windows 上使用 A Console 工具导出本机配对文件（.mobiledevicepairing）及可选 DDI 压缩包", systemImage: "1.circle")
                    Label("2. 通过 AirDrop 或文件 App 传到本机，直接用 A Console 打开或在「设置」中导入，随后删除原配对文件", systemImage: "2.circle")
                    Label("3. 国区可安装 AmneziaWG；在本 App 设置中共享连接配置，导入 AmneziaWG 并开启，然后返回本 App", systemImage: "3.circle")
                }
                Section("户外使用注意事项") {
                    Text("• 需在「设置 → 隐私与安全性 → 开发者模式」开启开发者模式。")
                    Text("• 回放期间请保持所选的本机 VPN 开启，并不要在多任务界面划掉本应用。")
                    Text("• 若设备重启，首次使用需要联网重新挂载开发者磁盘镜像（提前在设置中导入 DDI 缓存包即可单机挂载）。")
                }
                Section("撤销凭证") {
                    Text("配对文件等同于受信任电脑凭证。如需彻底撤销，请前往「设置 → 通用 → 传输或还原 iPhone → 还原 → 还原位置与隐私」。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("使用引导")
        }
    }
}

public struct SettingsMobileView: View {
    @ObservedObject var settings: MobileSettings
    @ObservedObject var proxy: LoopbackProxyModel
    @Binding var pairingSummary: PairingStore.Summary?
    @Binding var ddiSummary: DDIStore.Summary?
    private let onImportPairing: () -> Void
    private let onImportDDI: () -> Void

    public init(settings: MobileSettings,
                proxy: LoopbackProxyModel,
                pairingSummary: Binding<PairingStore.Summary?>,
                ddiSummary: Binding<DDIStore.Summary?>,
                onImportPairing: @escaping () -> Void,
                onImportDDI: @escaping () -> Void) {
        self.settings = settings
        self.proxy = proxy
        _pairingSummary = pairingSummary
        _ddiSummary = ddiSummary
        self.onImportPairing = onImportPairing
        self.onImportDDI = onImportDDI
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("配对凭证（仅存本机钥匙串）") {
                    if let summary = pairingSummary {
                        Text("\(summary.isRemote ? "Remote Pairing" : "HostID"): \(summary.hostIDMasked)")
                        Text("大小: \(summary.byteCount) 字节")
                        Button("替换配对文件", action: onImportPairing)
                        Button("删除配对文件", role: .destructive) {
                            try? PairingStore.delete()
                            pairingSummary = nil
                        }
                    } else {
                        Text("尚未导入配对文件").foregroundStyle(.secondary)
                        Button("导入 .mobiledevicepairing", action: onImportPairing)
                    }
                }
                Section("开发者磁盘镜像（DDI）缓存") {
                    if let ddi = ddiSummary {
                        if let build = ddi.productBuildVersion, !build.isEmpty {
                            Text("镜像版本: \(build)")
                        }
                        Text("缓存文件: \(ddi.fileCount) 个（\(ByteCountFormatter.string(fromByteCount: ddi.totalBytes, countStyle: .file))）")
                        Button("替换 DDI 压缩包 (.zip)", action: onImportDDI)
                        Button("清除 DDI 缓存", role: .destructive) {
                            try? DDIStore.clear(at: settings.ddiDirectoryURL)
                            ddiSummary = nil
                        }
                    } else {
                        Text("尚未缓存 DDI（手机未重启且已挂载时无需此项；导入后支持重启手机单机联网挂载）")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("导入 DDI 压缩包 (.zip)", action: onImportDDI)
                    }
                }
                Section("本机连接") {
                    Picker("连接方式", selection: $settings.connectionMode) {
                        ForEach(LoopbackMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    if settings.connectionMode == .amneziaWG {
                        Text(proxy.isRunning ? "本机转发已启动" : "本机转发未启动")
                        if let url = proxy.configurationURL {
                            ShareLink("共享 AmneziaWG 连接配置", item: url)
                        }
                        Link("安装 AmneziaWG（国区）", destination: URL(string: "https://apps.apple.com/cn/app/amneziawg/id6478942365")!)
                        Text("导入配置并开启连接，再返回本 App。此配置仅连接手机本机，无需服务器或订阅。")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let error = proxy.errorMessage {
                            Text(error).foregroundStyle(.red)
                            Button("重试启动本机转发") { proxy.start() }
                        }
                    }
                    TextField("回环 IP", text: $settings.loopbackHost)
                    LabeledContent("设备连接端口", value: "\(settings.loopbackPort)")
                }
            }
            .navigationTitle("设置")
        }
    }
}
