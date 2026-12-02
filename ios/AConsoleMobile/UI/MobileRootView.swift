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
    @Environment(\.mobilePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selectedTab = PairingStore.hasPairing() ? 0 : 1
    @State private var showsSettings = false
    @State private var preparing = false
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
        VStack(spacing: 0) {
            Group { if selectedTab == 0 { replayTab } else { preparationTab } }
            Divider()
            HStack(spacing: 0) {
                navigationButton("回放", image: "play.circle", tab: 0)
                navigationButton("准备", image: "checklist", tab: 1)
            }.padding(.top, 8).padding(.bottom, 4).background(palette.background)
        }
        .sheet(isPresented: $showsSettings) {
            MobileTheme {
                SettingsMobileView(settings: settings, proxy: proxy,
                    pairingSummary: $pairingSummary, ddiSummary: $ddiSummary,
                    onImportPairing: { showsSettings = false; activeImporter = .pairing },
                    onImportDDI: { showsSettings = false; activeImporter = .ddi })
            }
        }
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--preview-preparation") { selectedTab = 1 }
            if ProcessInfo.processInfo.arguments.contains("--preview-settings") { showsSettings = true }
            #endif
            AcceptanceLog.record("app_started")
            do {
                if let imported = try PairingStore.importPendingFileIfPresent() {
                    pairingSummary = imported
                    AcceptanceLog.record("pairing_imported")
                }
            } catch {
                AcceptanceLog.record("pairing_import_error", fields: ["reason": error.localizedDescription])
                alertMessage = "配对文件更新失败：\(error.localizedDescription)"
            }
            if settings.connectionMode == .amneziaWG { proxy.start() }
            proxy.prepareConfiguration()
            engine.loadBundledTrack()
            if let name = UserDefaults.standard.string(forKey: "ac.mobile.savedTrack"), !name.contains("/"), !name.contains("..") {
                let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Tracks/" + name)
                if FileManager.default.fileExists(atPath: file.path) { engine.loadTrack(from: file, source: .localFile) }
            }
            ReplayPreferences.load()?.apply(to: engine)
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
        .onChange(of: ReplayPreferences(engine)) { _, preferences in
            if !ProcessInfo.processInfo.arguments.contains("--acceptance-log") { preferences.save() }
        }
        .onChange(of: engine.state) { _, state in
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = engine.hasEstablishedPosition
            #endif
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

    private func navigationButton(_ title: String, image: String, tab: Int) -> some View {
        Button { selectedTab = tab } label: {
            VStack(spacing: 3) {
                Image(systemName: image).font(.system(size: 22))
                Text(title).font(MobileFonts.medium(12))
            }.frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selectedTab == tab ? palette.accent : palette.text.opacity(0.6))
        }.buttonStyle(.plain).accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
    }

    private var replayTab: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TrackPreviewMap(route: engine.route, activePoint: activePoint)
                        .frame(height: typeSize.isAccessibilitySize ? 140 : 190)
                        .clipShape(RoundedRectangle(cornerRadius: 15))
                    statusCard
                    trackConfigSection
                }.padding(16)
            }
            .background(palette.background)
            .navigationTitle("A Console")
            .mobileInlineTitle()
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showsSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("设置").disabled(engine.hasEstablishedPosition || preparing)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                controlsSection.padding(.horizontal, 16).padding(.vertical, 10).background(palette.background)
            }
        }
    }

    private var preparationTab: some View {
        NavigationStack {
            List {
                Section {
                    Label(startupStep.title, systemImage: startupStep == .ready ? "checkmark.circle.fill" : "circle.dashed")
                    if startupStep == .restore {
                        Button("重置位置", role: .destructive) { Task { await resetPosition() } }
                    }
                }
                Section("1 · 配对文件") {
                    Label(pairingSummary == nil ? "未导入" : "已导入", systemImage: pairingSummary == nil ? "circle" : "checkmark.circle")
                    Button(pairingSummary == nil ? "导入配对文件" : "替换配对文件") { activeImporter = .pairing }
                    Text("首次在电脑开启开发者模式并导出 Remote Pairing 文件。")
                        .font(MobileFonts.regular(12)).foregroundStyle(.secondary)
                }
                Section("2 · 本机连接") {
                    if settings.connectionMode == .amneziaWG {
                        Link("安装 AmneziaWG", destination: URL(string: "https://apps.apple.com/cn/app/amneziawg/id6478942365")!)
                        if let url = proxy.configurationURL { ShareLink("导出连接配置", item: url) }
                        Text("在 AmneziaWG 导入配置并开启连接，然后返回 A Console。")
                            .font(MobileFonts.regular(12)).foregroundStyle(.secondary)
                    }
                    Button("检查连接") { Task { await refreshPreflight() } }
                    Label(vpnReady ? "连接可达" : "等待本机 VPN", systemImage: vpnReady ? "checkmark.circle" : "circle")
                }
                Section("3 · 定位权限") {
                    Button("允许定位与后台回读") { keepAlive.requestPermission() }
                    Text("回放、暂停及保持起点时，可切换应用；保持 VPN 开启，不要划掉 A Console。")
                        .font(MobileFonts.regular(12)).foregroundStyle(.secondary)
                    Button("连接并检查开发者服务") { Task {
                        guard !preparing else { return }; preparing = true
                        defer { preparing = false }
                        await connectSession(); await refreshPreflight()
                    } }
                        .disabled(pairingSummary == nil || preparing || engine.hasEstablishedPosition)
                    if ddiSummary == nil {
                        Button("导入重启后所需的 DDI 缓存") { activeImporter = .ddi }
                    } else { Label("DDI 已缓存", systemImage: "checkmark.circle") }
                }
                Section {
                    Button("前往回放") { selectedTab = 0 }.disabled(pairingSummary == nil)
                    DisclosureGroup("连接详情") {
                        ForEach(preflightItems) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack { statusIcon(for: item.status); Text(item.title) }
                                switch item.status {
                                case .passed: EmptyView()
                                case .warning(let detail), .failed(let detail): Text(detail).font(MobileFonts.regular(12)).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden).background(palette.background)
            .navigationTitle("准备").mobileInlineTitle()
            .toolbar { ToolbarItem(placement: .primaryAction) {
                Button { showsSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("设置")
                    .disabled(engine.hasEstablishedPosition || preparing)
            } }
            .disabled(preparing)
        }
    }

    private var vpnReady: Bool { preflightItems.first(where: { $0.id == "loopback" })?.status == .passed }
    private var startupStep: StartupStep {
        .next(hasPairing: pairingSummary != nil, vpnReachable: vpnReady,
              sessionReady: [.ready, .atStart, .playing, .paused, .finished].contains(engine.state),
              pendingRestore: engine.pendingRecord != nil && !engine.hasEstablishedPosition)
    }

    private var activePoint: TrackPoint? {
        guard let index = engine.pointIndex, engine.timeline.indices.contains(index) else { return nil }
        return engine.timeline[index]
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            if preparing { ProgressView("正在准备定位…").font(MobileFonts.regular(12)) }
            if let acceptanceStatus {
                Text(acceptanceStatus).font(MobileFonts.regular(12)).foregroundStyle(.secondary)
            }
            HStack {
                Text(engine.statusMessage)
                    .font(MobileFonts.medium(14))
                Spacer()
                Text(readbackLabel)
                    .font(MobileFonts.regular(12))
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
                .font(MobileFonts.regular(12).monospacedDigit())
                .foregroundStyle(.secondary)
            }
            if let error = engine.errorMessage {
                Text(error)
                    .font(MobileFonts.regular(12))
                    .foregroundStyle(.red)
            }
        }
        .padding(12)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 15))
    }

    private var trackConfigSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("长度模式", selection: $engine.lengthMode) {
                ForEach(LengthMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: engine.lengthMode) { _, _ in engine.rebuildRoute() }
            .disabled(engine.hasEstablishedPosition)

            HStack {
                Text("配速")
                TextField("7:29", text: $engine.paceInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                    .onChange(of: engine.paceInput) { _, _ in engine.rebuildRoute() }
                    .disabled(engine.hasEstablishedPosition && engine.state != .paused)
                if engine.lengthMode == .laps {
                    Text("圈数")
                    TextField("1", text: $engine.lapsInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 54)
                        .onChange(of: engine.lapsInput) { _, _ in engine.rebuildTimeline() }
                        .disabled(engine.hasEstablishedPosition && engine.state != .paused)
                } else {
                    Text("公里")
                    TextField("1.50", text: $engine.targetKilometers)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 72)
                        .onChange(of: engine.targetKilometers) { _, _ in engine.rebuildRoute() }
                        .disabled(engine.hasEstablishedPosition)
                }
            }
            DisclosureGroup("进阶数据设定") {
            HStack {
                Button("默认轨迹") { UserDefaults.standard.removeObject(forKey: "ac.mobile.savedTrack"); engine.loadBundledTrack() }
                    .buttonStyle(MobileButtonStyle())
                Button("导入文件") { activeImporter = .track }
                    .buttonStyle(MobileButtonStyle())
            }
            .disabled(engine.hasEstablishedPosition)


            if engine.trackSource != .bundled {
                Picker("坐标基准", selection: $engine.coordinateSystem) {
                    ForEach(CoordinateSystem.allCases) { system in
                        Text(system.shortName).tag(system)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: engine.coordinateSystem) { _, _ in engine.rebuildRoute() }
                .disabled(engine.hasEstablishedPosition)
            }

            if engine.lengthMode == .laps && engine.loop != nil {
                Toggle("单圈中线拟合", isOn: $engine.useCenterline)
                    .font(MobileFonts.regular(14))
                    .onChange(of: engine.useCenterline) { _, _ in engine.rebuildRoute() }
                    .disabled(engine.hasEstablishedPosition)
            }


                Picker("定位口径", selection: $engine.reportAlignment) {
                    ForEach(ReportAlignment.allCases) { Text($0.displayName).tag($0) }
                }.onChange(of: engine.reportAlignment) { _, _ in engine.rebuildRoute() }
                HStack {
                    Text("东 / 北偏移（米）")
                    TextField("东", value: $engine.calibration.eastMeters, format: .number)
                    TextField("北", value: $engine.calibration.northMeters, format: .number)
                }.textFieldStyle(.roundedBorder)
                    .onChange(of: engine.calibration) { _, _ in engine.rebuildRoute() }
            }.disabled(engine.hasEstablishedPosition)

        }
    }

    private var controlsSection: some View {
        VStack(spacing: 8) {
            if let finish = engine.estimatedFinish {
                Text("预计完成 \(finish.formatted(date: .omitted, time: .shortened))")
                    .font(MobileFonts.regular(12)).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("接管定位权限") { Task { await beginLocation(play: false) } }
                    .buttonStyle(MobileButtonStyle())
                    .disabled(engine.isPlayingOrPaused || engine.timeline.isEmpty || preparing || engine.state == .restoring)
                Button(engine.state == .playing ? "暂停" : engine.state == .paused ? "继续回放" : "开始回放") {
                    if engine.state == .playing { engine.pause() }
                    else { Task { await beginLocation(play: true) } }
                }.buttonStyle(MobileButtonStyle(primary: true))
                    .disabled(engine.timeline.isEmpty || preparing || engine.state == .restoring)
            }
            Button("重置位置", role: .destructive) { Task { await resetPosition() } }
                .buttonStyle(MobileButtonStyle()).disabled(preparing || engine.state == .restoring)
        }
    }

    private func beginLocation(play: Bool) async {
        guard !preparing else { return }
        if let problem = engine.configurationProblem { AcceptanceLog.record("startup_blocked", fields: ["reason": "parameters"]); alertMessage = problem; return }
        guard PairingStore.hasPairing() else { AcceptanceLog.record("startup_blocked", fields: ["reason": "pairing"]); selectedTab = 1; return }
        if engine.pendingRecord != nil && !engine.hasEstablishedPosition {
            AcceptanceLog.record("startup_blocked", fields: ["reason": "pending_restore"])
            alertMessage = "请先重置上次未结束的定位。"; return
        }
        preparing = true
        defer { preparing = false }
        keepAlive.requestPermission()
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while keepAlive.authorizationStatus == .notDetermined && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard keepAlive.hasLocationPermission else {
            alertMessage = "请在系统设置中允许 A Console 使用定位。"; return
        }
        if !engine.hasEstablishedPosition && engine.state != .ready {
            if settings.connectionMode == .amneziaWG { proxy.start() }
            let deadline = ContinuousClock.now.advanced(by: .seconds(20))
            while !(await PreflightChecker.probeLoopback(host: settings.loopbackHost, port: settings.loopbackPort)) {
                guard ContinuousClock.now < deadline else { selectedTab = 1; await refreshPreflight(); return }
                try? await Task.sleep(for: .milliseconds(500))
            }
            await connectSession()
        }
        guard engine.state == .ready || engine.hasEstablishedPosition else { return }
        keepAlive.start { lat, lon in engine.observeReadbackLocation(latitude: lat, longitude: lon) }
        if play && engine.state == .paused { engine.startPlayback(); return }
        if !play || !engine.hasEstablishedPosition { await engine.locateStart() }
        if play && engine.state == .atStart { engine.startPlayback() }
        else if play && engine.state == .finished { engine.startPlayback() }
    }

    private func resetPosition() async {
        preparing = true
        defer { preparing = false }
        await syncSessionAndProxy()
        await engine.restoreRealLocation()
        if engine.state == .ready { keepAlive.stop() }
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
        guard ["connect", "restore", "play", "anchor", "pause", "finish"].contains(action) else { return }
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
        if action == "anchor" {
            await beginLocation(play: false)
            AcceptanceLog.record("acceptance_anchor_done", fields: ["holding": engine.state == .atStart])
            return
        }
        if action == "restore" {
            acceptanceStatus = "真机测试：恢复真实定位"
            await engine.restoreRealLocation()
            keepAlive.stop()
            acceptanceStatus = "真机测试：恢复操作已结束，请查看结果"
            return
        }
        acceptanceStatus = "真机测试：验证调试会话"
        await connectSession()
        guard engine.state == .ready else { return }
        if action == "pause" || action == "finish" {
            keepAlive.start { lat, lon in engine.observeReadbackLocation(latitude: lat, longitude: lon) }
            await engine.locateStart()
            guard engine.state == .atStart else { return }
            engine.startPlayback(fromIndex: action == "finish" ? engine.timeline.count - 1 : 0)
            try? await Task.sleep(for: .seconds(1))
            if action == "pause" { engine.pause() }
            AcceptanceLog.record("acceptance_hold", fields: ["mode": action, "state": String(describing: engine.state)])
            return
        }
        guard action == "play" else { return }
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
        guard engine.errorMessage == nil else { return }
        do {
            let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Tracks")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let name = UUID().uuidString + "." + url.pathExtension.lowercased()
            try FileManager.default.copyItem(at: url, to: directory.appendingPathComponent(name))
            let previous = UserDefaults.standard.string(forKey: "ac.mobile.savedTrack")
            UserDefaults.standard.set(name, forKey: "ac.mobile.savedTrack")
            if let previous, !previous.contains("/"), !previous.contains("..") {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(previous))
            }
        } catch { alertMessage = "轨迹已载入，但未能保存供下次启动使用。" }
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

public struct SettingsMobileView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mobilePalette) private var palette
    @AppStorage("ac.mobile.appearance") private var appearance = "system"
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
                Section {
                    if let url = proxy.configurationURL {
                        ShareLink("共享 AmneziaWG 配置", item: url)
                    } else {
                        Button("共享 AmneziaWG 配置") { proxy.prepareConfiguration() }
                    }
                }
                Section {
                    NavigationLink("关于") { MobileAboutView() }
                }
                Section {
                    DisclosureGroup("开发人员设定") {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("外观").font(MobileFonts.medium())
                    Picker("主题", selection: $appearance) {
                        Text("跟随系统").tag("system")
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                        Text("纯黑").tag("black")
                    }
                            Divider()
                            Text("配对凭证").font(MobileFonts.medium())
                            if let summary = pairingSummary {
                                Text("\(summary.isRemote ? "Remote Pairing" : "HostID"): \(summary.hostIDMasked)")
                                Text("大小: \(summary.byteCount) 字节")
                                Button("替换配对文件", action: onImportPairing)
                                Button("删除配对文件", role: .destructive) {
                                    try? PairingStore.delete(); pairingSummary = nil
                                }
                            } else { Button("导入配对文件", action: onImportPairing) }
                            Divider()
                            Text("DDI 缓存").font(MobileFonts.medium())
                            if let ddi = ddiSummary {
                                if let build = ddi.productBuildVersion { Text("镜像版本: \(build)") }
                                Text("缓存文件: \(ddi.fileCount) 个（\(ByteCountFormatter.string(fromByteCount: ddi.totalBytes, countStyle: .file))）")
                                Button("替换 DDI 压缩包", action: onImportDDI)
                                Button("清除 DDI 缓存", role: .destructive) {
                                    try? DDIStore.clear(at: settings.ddiDirectoryURL); ddiSummary = nil
                                }
                            } else { Button("导入 DDI 压缩包", action: onImportDDI) }
                            Divider()
                            Picker("连接方式", selection: $settings.connectionMode) {
                                ForEach(LoopbackMode.allCases) { Text($0.title).tag($0) }
                            }
                            Link("安装 AmneziaWG（AWG）", destination: URL(string: "https://apps.apple.com/cn/app/amneziawg/id6478942365")!)
                            Text(proxy.isRunning ? "本机转发已启动" : "本机转发未启动")
                            if let error = proxy.errorMessage {
                                Text(error).foregroundStyle(.red)
                                Button("重试本机转发") { proxy.start() }
                            }
                            TextField("回环 IP", text: $settings.loopbackHost)
                            LabeledContent("设备连接端口", value: "\(settings.loopbackPort)")
                        }.padding(.vertical, 8)
                    }
                }
            }
            .scrollContentBackground(.hidden).background(palette.background)
            .navigationTitle("设置").mobileInlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.foregroundStyle(palette.text).buttonStyle(.plain) } }
            .onAppear { if proxy.configurationURL == nil { proxy.prepareConfiguration() } }
        }
    }
}

private struct MobileAboutView: View {
    @Environment(\.mobilePalette) private var palette
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—" }
    var body: some View {
        Form {
            Section {
                Text("A Console").font(MobileFonts.medium(20))
                LabeledContent("版本", value: version)
            }
            Section("仓库") {
                Link("GitHub", destination: URL(string: "https://github.com/Seisen8783/A-Console")!)
                Link("Gitee", destination: URL(string: "https://gitee.com/songxiuyu2077/A-Console")!)
            }
        }
        .scrollContentBackground(.hidden).background(palette.background)
        .navigationTitle("关于").mobileInlineTitle()
    }
}
