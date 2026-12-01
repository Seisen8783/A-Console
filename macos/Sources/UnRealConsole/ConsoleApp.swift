import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct ConsoleApp: App {
    @AppStorage("consoleAppearance") private var appearance = "system"
    init() { ConsoleFonts.register() }
    @NSApplicationDelegateAdaptor(ConsoleDelegate.self) private var delegate

    var body: some Scene {
        Window(AppInfo.name, id: "console") {
            ConsoleThemeHost { StartupView(model: .shared) }
                .frame(minWidth: 780, minHeight: 510)
        }
        .defaultSize(width: 960, height: 590)
        .windowStyle(.hiddenTitleBar)
        .commands { CommandMenu("外观") { Picker("外观", selection: $appearance) { Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark"); Text("纯黑").tag("black") } } }
    }
}

final class ConsoleDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        RemoteControlModel.shared.stop()
        if ConsoleModel.shared.prepareToQuit({ sender.reply(toApplicationShouldTerminate: true) }) {
            return .terminateLater
        }
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !RemoteControlModel.shared.running }
}

struct ConsoleView: View {
    @ObservedObject var model: ConsoleModel
    @Environment(\.consolePalette) private var palette
    @State private var advancedExpanded = false
    @State private var importing = false
    @State private var showingGuide = false
    @State private var showingRemote = false
    @State private var dragTarget = false
    @State private var scrubTime: Double?
    private let trackTypes = ["gpx", "kmz", "kml"].compactMap { UTType(filenameExtension: $0) } + [.xml]

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if showingRemote {
                RemoteProfileView(embedded: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) { sidebar; Divider(); workspace }
            }
        }
        .font(ConsoleFonts.regular(12))
        .buttonStyle(ConsoleButtonStyle())
        .background(palette.window)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $showingGuide) {
            OnboardingView(firstLaunch: false) { showingGuide = false }
                .frame(width: 620)
        }

        .onOpenURL { url in
            if url.scheme == "aconsole" { FriendActivation.shared.callback(url); return }
            guard url.pathExtension.lowercased() == "acfriend" else { return }
            RemoteProfileModel.shared.importFile(url)
            showingRemote = true
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: trackTypes) { result in
            if case let .success(url) = result { open(url) }
        }
        .task {
            model.loadBundledTrack()
            model.refresh()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(AppInfo.name).font(ConsoleFonts.semibold(15)).foregroundStyle(palette.text)
            Spacer()
            Button { showingGuide = true } label: { Image(systemName: "questionmark.circle").font(.system(size: 16)) }
                .buttonStyle(.plain).help("使用引导")
            Link(destination: AppInfo.repositoryURL) { GitHubMark().frame(width: 16, height: 16) }.buttonStyle(.plain).help("GitHub")
        }
        .overlay { navigationTabs }
        .foregroundStyle(palette.secondary)
        .padding(.leading, 84).padding(.trailing, 22)
        .frame(height: 52)
    }

    @ViewBuilder
    private var navigationTabs: some View {
        HStack(spacing: 4) {
            navigationTab("轨迹回放", selected: !showingRemote) { showingRemote = false }
            navigationTab("远程连接配置", selected: showingRemote) { showingRemote = true }
        }
        .padding(4)
        .background {
            if #available(macOS 26.0, *) {
                Capsule().fill(palette.sidebar.opacity(0.28))
                    .glassEffect(.regular, in: Capsule())
            } else {
                Capsule().fill(palette.sidebar)
            }
        }
    }

    private func navigationTab(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(ConsoleFonts.medium(12))
                .foregroundStyle(palette.dark ? Color.white : Color.black)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(
                    selected
                        ? (palette.dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08))
                        : Color.clear,
                    in: Capsule()
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("USB 设备").font(ConsoleFonts.medium(13))
                    Spacer()
                    Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain)
                        .help("刷新设备列表")
                        .accessibilityLabel("刷新设备列表")
                        .disabled(model.busy)
                }
                if model.devices.isEmpty {
                    // 未连接设备时不显示提示文字，列表区留白。
                    HStack { Image(systemName: "iphone"); Text("—"); Spacer() }
                        .foregroundStyle(.secondary).padding(8)
                        .background(palette.field, in: RoundedRectangle(cornerRadius: 8))
                } else {
                    Picker("iPhone", selection: $model.deviceID) {
                        ForEach(model.devices) { device in
                            Text(device.name + " · " + String(device.id.suffix(5))).tag(device.id)
                        }
                    }
                    .labelsHidden()
                    .disabled(model.busy)
                    if let device = model.devices.first(where: { $0.id == model.deviceID }) {
                        Text([device.version.isEmpty ? nil : "iOS " + device.version, device.detail]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(ConsoleFonts.regular(11))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("轨迹文件").font(ConsoleFonts.medium(13))
                if model.route?.untimedSegments != nil {
                    HStack {
                        Text("回放配速")
                        TextField("7:29", text: Binding(get: { model.paceInput }, set: { model.setPace($0) }))
                            .textFieldStyle(.roundedBorder)
                            .monospacedDigit()
                            .frame(width: 60)
                            .accessibilityLabel("回放配速，分秒")
                            .disabled(!model.canEditSettings)
                        Text("分/公里").foregroundStyle(.secondary)
                    }
                    if model.invalidPace {
                        Text("请输入分:秒，例如 7:29。")
                            .font(ConsoleFonts.regular(11))
                            .foregroundStyle(.orange)
                    }
                }
                lengthModeFields
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        advancedExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: advancedExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                        Text("进阶数据设定").font(ConsoleFonts.medium(13))
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.text)
                .accessibilityLabel("进阶数据设定")

                if advancedExpanded {
                    VStack(alignment: .leading, spacing: 8) {
                Picker("轨迹来源", selection: trackSourceBinding) {
                    ForEach(TrackSource.allCases) { source in
                        Text(source.displayName).tag(source)
                    }
                }
                .disabled(model.busy)
                .help("默认路径为内置的校园跑走廊；本地导入会打开文件选择器。")
                Picker("坐标基准", selection: Binding(get: { model.coordinateSystem },
                                                   set: { model.setCoordinateSystem($0) })) {
                    ForEach(CoordinateSystem.allCases) { system in
                        Text(system.shortName).tag(system)
                    }
                }
                .disabled(model.busy || model.trackSource == .bundled)
                .help(model.trackSource == .bundled
                      ? "内置默认轨迹的基准固定为 WGS-84。导入自己的轨迹后才能选择基准。"
                      : "轨迹文件使用的坐标系：\(model.coordinateSystem.displayName)。设备只接受 WGS-84，选错会导致位置整体偏移。")
                Picker("上报口径", selection: Binding(get: { model.reportAlignment },
                                                  set: { model.setReportAlignment($0) })) {
                    ForEach(ReportAlignment.allCases) { alignment in
                        Text(alignment.displayName).tag(alignment)
                    }
                }
                .disabled(model.busy)
                .help(model.reportAlignment.help)
                calibrationFields
                if let loop = model.loop {
                    Toggle("使用单圈中线", isOn: Binding(get: { model.useCenterline }, set: { model.setCenterline($0) })).toggleStyle(.switch).controlSize(.mini)
                        .disabled(model.busy)
                    if model.useCenterline {
                        Text("\(loop.sourceLaps) 圈 · \(Int(loop.meters.rounded())) m")
                            .font(ConsoleFonts.regular(11))
                            .foregroundStyle(.secondary)
                    }
                }
                    }
                    .padding(.top, 8)
                }
                if model.paused && model.settingsChanged && !model.invalidPace &&
                    model.lapCount != nil && !model.lapBelowCurrent && !model.lapLimitExceeded {
                    Text("正在同步设置…")
                        .font(ConsoleFonts.regular(11))
                        .foregroundStyle(.secondary)
                }
                if let issue = model.importError ?? model.route?.timingIssue {
                    Text(issue).font(ConsoleFonts.regular(11)).foregroundStyle(.orange)
                }
            }

            Spacer()
            if let serial = model.pendingID, !model.busy {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Label("设备 …\(serial.suffix(5)) 待重置", systemImage: "exclamationmark.triangle")
                        .font(ConsoleFonts.regular(12))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("忽略") { model.dismissPending() }
                        .buttonStyle(.borderless)
                        .font(ConsoleFonts.regular(11))
                        .foregroundStyle(.secondary)
                        .help("清除该设备的待重置提醒，不影响当前连接的 iPhone")
                }
            }
            HStack(spacing: 8) {
                Button("接管定位权限") { model.locateStart() }
                    .buttonStyle(ConsoleButtonStyle(primary: true)).disabled(!model.canAnchor)
                Button("重置位置") { model.restore() }
                    .buttonStyle(ConsoleButtonStyle()).disabled(!model.canRestore)
            }

        }
        .padding(20)
        .frame(width: 262)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(palette.sidebar)
    }

    /// 轨迹来源下拉框。
    ///
    /// 选「本地导入」时唤起 Finder 选文件；选「默认路径」时载入内置轨迹。
    /// 选完之后下拉框回到「默认路径」——否则无法再次触发同一个选项。
    private var trackSourceBinding: Binding<TrackSource> {
        Binding(get: { model.trackSource },
                set: { source in
                    switch source {
                    case .bundled:
                        model.loadBundledTrack()
                    case .localFile:
                        importing = true
                    }
                })
    }

    /// 长度计量：下拉选「总圈数 / 公里数」，右侧填对应数值。
    ///
    /// 原来用两行复选框互斥，侧栏宽度不够时文字和输入框互相挤压；
    /// 改成一行 Picker + 一个输入框，宽度稳定，也不会出现两个都勾选的歧义。
    private var lengthModeFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker("长度计量", selection: Binding(
                    get: { model.lengthMode },
                    set: { model.setLengthMode($0) })) {
                    ForEach(LengthMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 88)
                .disabled(model.busy)
                .accessibilityLabel("长度计量方式")

                if model.lengthMode == .laps {
                    TextField("1", text: Binding(get: { model.lapsInput }, set: { model.setLaps($0) }))
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                        .frame(width: 50)
                        .accessibilityLabel("总圈数")
                        .disabled(!model.canEditSettings)
                    Text("圈").foregroundStyle(.secondary)
                } else {
                    TextField("1.50", text: Binding(get: { model.targetKilometers },
                                                    set: { model.setTargetKilometers($0) }))
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                        .frame(width: 64)
                        .accessibilityLabel("目标公里数")
                        .disabled(model.busy)
                    Text("km").foregroundStyle(.secondary)
                }
            }
            if model.lengthMode == .laps {
                if model.lapBelowCurrent {
                    Text("至少为当前第 \(model.currentLap) 圈。")
                        .font(ConsoleFonts.regular(11))
                        .foregroundStyle(.orange)
                } else if model.lapCount == nil || model.lapLimitExceeded {
                    Text(model.lapLimitExceeded ? "轨迹过长，请减少圈数。" : "请输入 1 至 99 圈。")
                        .font(ConsoleFonts.regular(11))
                        .foregroundStyle(.orange)
                }
            } else if model.invalidKilometers {
                Text("请输入 0 以上的公里数，最多 1000。")
                    .font(ConsoleFonts.regular(11))
                    .foregroundStyle(.orange)
            }
        }
    }

    /// 米数进度：已模拟 / 本次总计。
    ///
    /// 格式按距离大小自适应：
    /// - 一千米以内：`111.2m/400.0m`
    /// - 超过一千米：`1.23km/1.50km`
    private var meterProgress: some View {
        Text("\(formatMeters(model.simulatedMeters))/\(formatMeters(model.totalMeters))")
            .foregroundStyle(.secondary)
            .accessibilityLabel("已模拟 \(formatMeters(model.simulatedMeters))，总计 \(formatMeters(model.totalMeters))")
    }

    /// 米数的显示格式。千米以下保留一位小数，更长的用公里。
    private func formatMeters(_ meters: Double) -> String {
        guard meters.isFinite, meters >= 0 else { return "0m" }
        if meters < 1000 {
            return String(format: "%.1fm", meters)
        }
        return String(format: "%.2fkm", meters / 1000)
    }


    private var calibrationFields: some View {
        HStack(spacing: 4) {
            Text("标定偏移").foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text("东").foregroundStyle(.secondary)
            TextField("东", text: eastBinding).frame(width: 48)
                .accessibilityLabel("标定偏移东向，米")
            Text("北").foregroundStyle(.secondary)
            TextField("北", text: northBinding).frame(width: 48)
                .accessibilityLabel("标定偏移北向，米")
        }.textFieldStyle(.roundedBorder).disabled(model.busy)
    }

    private var eastBinding: Binding<String> {
        Binding(get: { format(model.calibration.eastMeters) },
                set: { value in
                    model.setCalibration(eastMeters: parse(value) ?? model.calibration.eastMeters,
                                         northMeters: model.calibration.northMeters)
                })
    }

    private var northBinding: Binding<String> {
        Binding(get: { format(model.calibration.northMeters) },
                set: { value in
                    model.setCalibration(eastMeters: model.calibration.eastMeters,
                                         northMeters: parse(value) ?? model.calibration.northMeters)
                })
    }

    private func format(_ value: Double) -> String {
        value == 0 ? "0" : String(format: "%.1f", value)
    }

    private func parse(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value.isFinite, abs(value) <= 100_000 else { return nil }
        return value
    }

    private var workspace: some View {
        VStack(alignment: .leading, spacing: 16) {

            HStack {
                Text("轨迹回放").font(ConsoleFonts.semibold(18))
                Spacer()
                if model.showsLap { Text("第 \(model.currentLap) / \(model.timelineLaps) 圈").foregroundStyle(.secondary) }
                Text(model.status).font(ConsoleFonts.regular(11)).foregroundStyle(.secondary).lineLimit(1)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(palette.surface)
                if let route = model.route {
                    RouteCanvas(route: route, activeIndex: model.previewIndex)
                        .accessibilityLabel("轨迹折线预览")
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                            .font(.system(size: 34))
                            .foregroundStyle(.secondary)
                        Text("将 GPX、KMZ 或 KML 拖到这里").font(ConsoleFonts.medium(13))
                        Button("选择文件") { importing = true }.disabled(model.busy)
                    }
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(dragTarget ? Color.accentColor : Color(nsColor: .separatorColor))
                    .allowsHitTesting(false)
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !model.busy, let url = urls.first, url.isFileURL else { return false }
                open(url)
                return true
            } isTargeted: { dragTarget = $0 && !model.busy }

            HStack(spacing: 16) {
                replayMetric("已模拟", "\(formatMeters(model.simulatedMeters)) / \(formatMeters(model.totalMeters))")
                replayMetric("配速", "\(model.paceInput) /km")
                replayMetric("总时长", duration(model.totalDuration))
                replayMetric("轨迹点", "\((model.pointIndex ?? -1) + 1) / \(model.timeline.count)")
            }
            VStack(alignment: .leading, spacing: 7) {
                if !model.timeline.isEmpty {
                    let completed = model.pointIndex.map { $0 + 1 } ?? 0
                    Slider(value: Binding(get: { scrubTime ?? model.elapsed }, set: { value in
                        if scrubTime != nil { scrubTime = value }
                        else { model.seek(to: value) }
                    }), in: 0...max(0.001, model.totalDuration), onEditingChanged: { editing in
                        if editing {
                            scrubTime = model.elapsed
                        } else if let selected = scrubTime {
                            model.seek(to: selected)
                            scrubTime = nil
                        }
                    })
                    .disabled(!model.canSeek)
                    .accessibilityLabel("回放时间")
                    HStack {
                        Text("\(duration(scrubTime ?? model.elapsed)) / \(duration(model.totalDuration))")
                        Spacer()
                        if let index = model.pointIndex, model.timeline.indices.contains(index) {
                            let point = model.timeline[index]
                            Text(String(format: "%.6f, %.6f", point.latitude, point.longitude))
                        }
                        Text("\(completed) / \(model.timeline.count)")
                    }
                    .font(ConsoleFonts.regular(11).monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                HStack {
                    Button { model.restart() } label: { Label("从起点重播", systemImage: "arrow.counterclockwise") }
                        .buttonStyle(.plain).disabled(!model.canRestart)
                    Spacer()
                    if model.playing && !model.paused {
                        Button("暂停") { model.pause() }
                            .buttonStyle(ConsoleButtonStyle(primary: true)).disabled(model.stopping)
                    } else {
                        Button(model.paused && model.hasStarted ? "继续回放" : "开始回放") { model.start() }
                            .buttonStyle(ConsoleButtonStyle(primary: true)).disabled(!model.canPlay)
                    }
                }.padding(8).background(palette.surface, in: RoundedRectangle(cornerRadius: 15))
                if let error = model.error {
                    Text(error)
                        .font(ConsoleFonts.regular(11))
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(20)
    }

    private func replayMetric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(ConsoleFonts.regular(11)).foregroundStyle(.secondary)
            Text(value).font(ConsoleFonts.medium(17)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func open(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        model.loadLocalTrack(url)
    }

    private func duration(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%02d:%02d", total / 60, total % 60)
    }
}

private struct CampusRunChecklist: View {
    @ObservedObject var model: ConsoleModel
    @State private var done: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("校园跑流程", systemImage: "flag.checkered")
                    .font(ConsoleFonts.medium(13))
                Spacer()
                Text("点一下勾掉已完成的步骤")
                    .font(ConsoleFonts.regular(11))
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(CampusRunPreset.steps.enumerated()), id: \.offset) { index, step in
                Button { toggle(index) } label: {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: done.contains(index) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(done.contains(index) ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(step.title)
                                .strikethrough(done.contains(index))
                                .font(ConsoleFonts.regular(12))
                            Text(step.detail)
                                .font(ConsoleFonts.regular(11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                ForEach(CampusRunPreset.cautions, id: \.self) { caution in
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(caution)
                            .font(ConsoleFonts.regular(11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack(spacing: 14) {
                setting("偏移", "东 \(format(model.calibration.eastMeters)) / 北 \(format(model.calibration.northMeters)) m")
                setting("口径", model.reportAlignment.displayName)
                setting("配速", "\(model.paceInput)\" / 公里")
                setting("目标", "\(model.targetKilometers.isEmpty ? "—" : model.targetKilometers) km")
            }
            .font(ConsoleFonts.regular(11))
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private func setting(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.tertiary)
            Text(value).monospacedDigit()
        }
    }

    private func format(_ value: Double) -> String {
        value == 0 ? "0" : String(format: "%.1f", value)
    }

    private func toggle(_ index: Int) {
        if done.contains(index) { done.remove(index) } else { done.insert(index) }
    }
}

private struct RouteCanvas: View {
    let route: TrackRoute
    let activeIndex: Int?
    @Environment(\.consolePalette) private var palette

    var body: some View {
        Canvas { context, size in
            let width = max(1, size.width - 60)
            let height = max(1, size.height - 60)
            let latitudes = route.points.map(\.latitude)
            let correction = max(0.01, cos((latitudes.min()! + latitudes.max()!) * .pi / 360))
            let firstLongitude = route.points[0].longitude
            let xs = route.points.map {
                (($0.longitude - firstLongitude + 540).truncatingRemainder(dividingBy: 360) - 180) * correction
            }
            let minX = xs.min()!, maxX = xs.max()!
            let minY = latitudes.min()!, maxY = latitudes.max()!
            let scale = min(width / max(0.000001, maxX - minX), height / max(0.000001, maxY - minY))
            let points = xs.indices.map { index in
                CGPoint(x: size.width / 2 + (xs[index] - (minX + maxX) / 2) * scale,
                        y: size.height / 2 - (latitudes[index] - (minY + maxY) / 2) * scale)
            }

            var grid = Path()
            for x in stride(from: 0.0, to: size.width, by: 64) { grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height)) }
            for y in stride(from: 0.0, to: size.height, by: 64) { grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y)) }
            context.stroke(grid, with: .color(palette.secondary.opacity(0.08)), lineWidth: 0.5)

            var track = Path()
            var completed = Path()
            for index in points.indices {
                if route.segmentStarts.contains(index) {
                    track.move(to: points[index])
                    if index <= (activeIndex ?? -1) { completed.move(to: points[index]) }
                } else {
                    track.addLine(to: points[index])
                    if index <= (activeIndex ?? -1) { completed.addLine(to: points[index]) }
                }
            }
            let stroke = StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
            context.stroke(track, with: .color(palette.accent), style: stroke)
            context.stroke(completed, with: .color(palette.accent), style: stroke)

            if activeIndex == nil {
                let point = points[0]
                context.fill(Path(ellipseIn: CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14)), with: .color(palette.accent.opacity(0.18)))
                context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)), with: .color(palette.accent))
            }
            if let activeIndex, points.indices.contains(activeIndex) {
                let point = points[activeIndex]
                let ring = Path(ellipseIn: CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14))
                context.fill(ring, with: .color(palette.accent))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
        }
    }
}
