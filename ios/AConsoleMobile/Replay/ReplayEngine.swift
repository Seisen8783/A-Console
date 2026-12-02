import Foundation
import TrackCore

public enum ReplayState: Equatable, Sendable {
    case idle
    case preflight
    case blocked(String)
    case ready
    case atStart
    case playing
    case paused
    case reconnecting
    case finished
    case restoring
    case pendingRestore
}

public enum ReadbackStatus: Equatable, Sendable {
    case inactive
    case verifying
    case active(accuracyMeters: Double)
    case drifting(metersApart: Double)
    case unauthorized
}

/// Coordinates track preparation, monotonic-clock playback, pause keep-alive,
/// seek jumps, return-to-start, and pending-restore recovery on iOS.
@MainActor
public final class ReplayEngine: ObservableObject {
    @Published public private(set) var state: ReplayState = .idle
    @Published public private(set) var route: TrackRoute?
    @Published public private(set) var loop: LoopRoute?
    @Published public private(set) var timeline: [TrackPoint] = []
    @Published public private(set) var timelineCumulative: [Double] = []
    @Published public private(set) var pointIndex: Int?
    @Published public private(set) var elapsed: Double = 0
    @Published public private(set) var statusMessage = "请先完成连接检查并选择轨迹"
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var pendingRecord: PendingRestoreRecord?
    @Published public private(set) var readbackStatus: ReadbackStatus = .inactive

    @Published public var trackSource: TrackSource = .bundled
    @Published public var coordinateSystem: CoordinateSystem = .wgs84
    @Published public var reportAlignment: ReportAlignment = .asIs
    @Published public var calibration: CalibrationOffset = .zero
    @Published public var useCenterline: Bool = true
    @Published public var lengthMode: LengthMode = .laps
    @Published public var paceInput: String = ReplayPace.format(KMLRoute.defaultPace)
    @Published public var lapsInput: String = "1"
    @Published public var targetKilometers: String = ""

    private let session: DeviceSession
    private let pendingStore: any PendingRestoreStoring
    private var originalRoute: TrackRoute?
    private var geometryPace = KMLRoute.defaultPace
    private var appliedPace = KMLRoute.defaultPace
    private var playbackTask: Task<Void, Never>?
    private var lastWrittenPoint: TrackPoint?
    private var lastMatchedAt: ContinuousClock.Instant?
    private var hasConfirmedWrite = false

    public init(session: DeviceSession, pendingStore: any PendingRestoreStoring = UserDefaultsPendingRestoreStore()) {
        self.session = session
        self.pendingStore = pendingStore
        self.pendingRecord = pendingStore.load()
        if pendingRecord != nil {
            self.hasConfirmedWrite = true
            self.state = .pendingRestore
            self.statusMessage = "检测到上次模拟未正常结束，请先恢复真实定位"
        }
    }

    public var hasEstablishedPosition: Bool {
        [.atStart, .playing, .paused, .finished, .reconnecting].contains(state)
    }

    public var configurationProblem: String? {
        if originalRoute?.untimedSegments != nil && ReplayPace.parse(paceInput) == nil { return "请输入有效配速，例如 7:29。" }
        if lengthMode == .laps && lapCount == nil { return "圈数需为 1–99 的整数。" }
        if lengthMode == .kilometers && targetMeters == nil { return "请输入大于 0 且不超过 1000 的公里数。" }
        if state == .paused, let laps = lapCount, laps < currentLap { return "圈数不能少于当前圈。" }
        return nil
    }

    public var estimatedFinish: Date? {
        guard state == .playing else { return nil }
        return Date().addingTimeInterval(max(0, totalDuration - elapsed))
    }

    public var isPlayingOrPaused: Bool {
        state == .playing || state == .paused || state == .reconnecting
    }

    public var isActivelyPlaying: Bool {
        state == .playing || state == .reconnecting
    }

    public var currentLap: Int {
        let total = max(1, lapCount ?? 1)
        guard let route, total > 1 else { return 1 }
        return ReplayTimeline.lap(at: pointIndex ?? 0, pointsPerLap: route.points.count, totalLaps: total)
    }

    public var totalDuration: Double { timeline.last?.offset ?? 0 }

    public var totalMeters: Double {
        if let target = targetMeters { return target }
        return TrackMetrics.length(route?.points ?? []) * Double(lapCount ?? 1)
    }

    public var simulatedMeters: Double {
        guard !timeline.isEmpty, !timelineCumulative.isEmpty else { return 0 }
        let idx = min(max(0, pointIndex ?? 0), min(timeline.count, timelineCumulative.count) - 1)
        return timelineCumulative[idx]
    }

    public var targetMeters: Double? {
        guard lengthMode == .kilometers else { return nil }
        let trimmed = targetKilometers.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Double(trimmed), value.isFinite, value > 0, value <= 1000 else {
            return nil
        }
        return (value * 1000).rounded()
    }

    public var lapCount: Int? {
        if lengthMode == .kilometers { return 1 }
        guard let value = Int(lapsInput), (1...99).contains(value) else { return nil }
        return value
    }

    public func loadBundledTrack() {
        guard let url = TrackSource.bundledURL else {
            errorMessage = "找不到内置默认轨迹。"
            return
        }
        trackSource = .bundled
        loadTrack(from: url)
    }

    public func loadTrack(from url: URL, source: TrackSource? = nil) {
        if let source { trackSource = source }
        do {
            let loaded = try TrackRoute.load(url)
            originalRoute = loaded
            loop = LoopRoute.fit(loaded)
            errorMessage = nil
            rebuildRoute()
            statusMessage = "已载入轨迹：\(loaded.name)"
        } catch {
            originalRoute = nil
            loop = nil
            route = nil
            setTimeline([])
            errorMessage = error.localizedDescription
        }
    }

    public func applyCampusRunPreset() {
        loadBundledTrack()
        calibration = CalibrationOffset(eastMeters: CampusRunPreset.eastMeters,
                                        northMeters: CampusRunPreset.northMeters)
        reportAlignment = .asIs
        if let pace = ReplayPace.parse(CampusRunPreset.pace) {
            geometryPace = pace
            appliedPace = pace
            paceInput = CampusRunPreset.pace
        }
        lengthMode = .kilometers
        if targetKilometers.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            targetKilometers = CampusRunPreset.kilometers
        }
        rebuildRoute()
        statusMessage = "已套用校园跑预设"
    }

    public func rebuildRoute() {
        guard let originalRoute else { return }
        if let parsedPace = ReplayPace.parse(paceInput) {
            geometryPace = parsedPace
            appliedPace = parsedPace
        }
        let effectiveSystem: CoordinateSystem = trackSource == .bundled ? .wgs84 : coordinateSystem
        let built = TrackPipeline.build(original: originalRoute,
                                        coordinateSystem: effectiveSystem,
                                        reportAlignment: reportAlignment,
                                        calibration: calibration,
                                        useCenterline: useCenterline,
                                        geometryPaceSeconds: geometryPace,
                                        targetMeters: targetMeters)
        if let fitted = built.loop {
            loop = fitted
        }
        route = built.route
        rebuildTimeline()
    }

    public func rebuildTimeline() {
        guard let route, !route.points.isEmpty else {
            pointIndex = nil
            elapsed = 0
            setTimeline([])
            return
        }
        if state == .paused, let laps = lapCount, laps < currentLap {
            errorMessage = "圈数不能少于当前圈。"
            return
        }
        let laps = max(1, lengthMode == .kilometers ? 1 : (lapCount ?? 1))
        let scale = Double(appliedPace) / Double(geometryPace)

        if state == .paused, let idx = pointIndex, timeline.indices.contains(idx) {
            let history = timeline[0...idx]
            let updated = ReplayTimeline.build(route, laps: laps, scale: scale, keeping: history)
            setTimeline(updated.isEmpty ? Array(history) : updated)
            elapsed = timeline[idx].offset
            return
        }

        pointIndex = nil
        elapsed = 0
        setTimeline(ReplayTimeline.build(route, laps: laps, scale: scale))
    }

    public func syncSessionConfiguration(pairingPlist: Data?, configuration: DeviceSession.Configuration) async {
        await session.updateConfiguration(configuration, pairingPlist: pairingPlist)
    }

    public func connect(pairingPlist: Data, configuration: DeviceSession.Configuration) async {
        state = .preflight
        errorMessage = nil
        statusMessage = "正在通过本机回环连接设备…"
        await session.updateConfiguration(configuration, pairingPlist: pairingPlist)
        do {
            let info = try await session.connect(pairingPlist: pairingPlist)
            state = pendingRecord == nil ? .ready : .pendingRestore
            statusMessage = "已连接 \(info.deviceName) (iOS \(info.productVersion))"
            AcceptanceLog.record("session_connected", fields: ["ddi_mounted": info.ddiMounted])
        } catch {
            let code = (error as? BridgeError)?.code.rawValue ?? -1
            AcceptanceLog.record("session_connect_failed", fields: ["code": code,
                "detail": (error as? BridgeError)?.diagnostic ?? error.localizedDescription])
            state = .blocked(error.localizedDescription)
            errorMessage = error.localizedDescription
            statusMessage = "连接失败"
        }
    }

    public func locateStart() async {
        guard pendingRecord == nil || hasEstablishedPosition else {
            errorMessage = "请先重置上次未结束的定位。"
            return
        }
        playbackTask?.cancel()
        guard let first = timeline.first else { return }
        errorMessage = nil
        do {
            try await writePoint(first)
            pointIndex = 0
            elapsed = 0
            state = .atStart
            statusMessage = "已接管定位，保持起点"
            playbackTask = Task { [weak self] in
                await self?.runPositionKeepAlive(holding: first, state: .atStart)
            }
        } catch {
            handleWriteFailure(error)
        }
    }

    public func startPlayback(fromIndex startIdx: Int? = nil) {
        guard !timeline.isEmpty, [.ready, .atStart, .paused, .finished].contains(state) else { return }
        AcceptanceLog.record("playback_start", fields: ["duration": totalDuration])
        playbackTask?.cancel()
        let begin = min(max(0, startIdx ?? pointIndex ?? 0), timeline.count - 1)
        state = .playing
        errorMessage = nil
        statusMessage = "正在回放轨迹"

        playbackTask = Task { [weak self] in
            await self?.runPlaybackLoop(from: begin)
        }
    }

    public func pause() {
        guard state == .playing else { return }
        playbackTask?.cancel()
        state = .paused
        statusMessage = "已暂停（保持当前位置）"
        let current = timeline[min(max(0, pointIndex ?? 0), timeline.count - 1)]
        playbackTask = Task { [weak self] in
            await self?.runPositionKeepAlive(holding: current, state: .paused)
        }
    }

    public func seek(to seconds: Double) async {
        guard !timeline.isEmpty else { return }
        var lo = 0
        var hi = timeline.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if timeline[mid].offset < seconds { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0 && seconds - timeline[lo - 1].offset < timeline[lo].offset - seconds { lo -= 1 }
        pointIndex = lo
        elapsed = timeline[lo].offset
        if isPlayingOrPaused || state == .atStart {
            if state == .playing {
                startPlayback(fromIndex: lo)
            } else {
                playbackTask?.cancel()
                let point = timeline[lo]
                do { try await writePoint(point) }
                catch { handleWriteFailure(error); return }
                let holdingState = state
                playbackTask = Task { [weak self] in
                    await self?.runPositionKeepAlive(holding: point, state: holdingState)
                }
            }
        }
    }

    public func restoreRealLocation() async {
        AcceptanceLog.record("restore_requested")
        playbackTask?.cancel()
        playbackTask = nil
        state = .restoring
        statusMessage = "正在恢复真实定位…"
        do {
            try await session.clearLocation()
            pendingStore.clear()
            pendingRecord = nil
            lastWrittenPoint = nil
            hasConfirmedWrite = false
            readbackStatus = .inactive
            pointIndex = nil
            elapsed = 0
            state = .ready
            statusMessage = "已恢复真实定位"
            AcceptanceLog.record("restore_success")
        } catch {
            let code = (error as? BridgeError)?.code.rawValue ?? -1
            AcceptanceLog.record("restore_failure", fields: ["code": code,
                "detail": (error as? BridgeError)?.diagnostic ?? error.localizedDescription])
            state = pendingRecord != nil ? .pendingRestore : .blocked(error.localizedDescription)
            errorMessage = error.localizedDescription
            statusMessage = "恢复失败，请重试"
        }
    }

    public func observeReadbackLocation(latitude: Double, longitude: Double) {
        guard let target = lastWrittenPoint else { return }
        let readback = TrackPoint(latitude: latitude, longitude: longitude, offset: 0)
        let delta = TrackMetrics.meters(readback, target)
        AcceptanceLog.record("readback", fields: ["distance_meters": delta])
        let now = ContinuousClock.now
        if delta <= 15 {
            lastMatchedAt = now
            readbackStatus = .active(accuracyMeters: delta)
        } else if let lastMatchedAt, now - lastMatchedAt > .seconds(10) {
            readbackStatus = .drifting(metersApart: delta)
        } else {
            readbackStatus = .verifying
        }
    }

    private func runPlaybackLoop(from startIndex: Int) async {
        let clock = ContinuousClock()
        let baseOffset = timeline[startIndex].offset
        let t0 = clock.now
        var cursor = startIndex

        while !Task.isCancelled && cursor < timeline.count {
            let targetElapsed = baseOffset + durationSeconds(clock.now - t0)
            while cursor + 1 < timeline.count && timeline[cursor + 1].offset <= targetElapsed {
                cursor += 1
            }

            let point = timeline[cursor]
            do {
                try await writePoint(point)
                pointIndex = cursor
                elapsed = point.offset
                if state != .playing { state = .playing }
            } catch {
                if Task.isCancelled { return }
                handleWriteFailure(error)
                return
            }

            if cursor == timeline.count - 1 {
                break
            }
            try? await Task.sleep(for: .seconds(1))
        }

        guard !Task.isCancelled else { return }
        guard let first = timeline.first else { return }
        do {
            try await writePoint(first)
        } catch {
            handleWriteFailure(error)
            return
        }
        pointIndex = 0
        elapsed = 0
        state = .finished
        statusMessage = "回放结束，保持起点"
        AcceptanceLog.record("playback_finished")
        await runPositionKeepAlive(holding: first, state: .finished)
    }

    private func runPositionKeepAlive(holding point: TrackPoint, state expectedState: ReplayState) async {
        while !Task.isCancelled && state == expectedState {
            try? await Task.sleep(for: .seconds(5))
            if Task.isCancelled || state != expectedState { break }
            do {
                try await writePoint(point)
            } catch {
                if !Task.isCancelled {
                    handleWriteFailure(error)
                }
                return
            }
        }
    }

    private func writePoint(_ point: TrackPoint) async throws {
        let previousRecord = pendingRecord
        let record = PendingRestoreRecord(writtenAt: Date(),
                                          latitude: point.latitude,
                                          longitude: point.longitude)
        pendingStore.save(record)
        pendingRecord = record
        lastWrittenPoint = point
        if readbackStatus == .inactive {
            readbackStatus = .verifying
        }
        do {
            try await session.setLocation(latitude: point.latitude, longitude: point.longitude)
            hasConfirmedWrite = true
            AcceptanceLog.record("write_success", fields: ["offset": point.offset])
        } catch {
            if !hasConfirmedWrite && previousRecord == nil {
                pendingStore.clear()
                pendingRecord = nil
                lastWrittenPoint = nil
                readbackStatus = .inactive
            }
            throw error
        }
    }

    private func handleWriteFailure(_ error: Error) {
        let code = (error as? BridgeError)?.code.rawValue ?? -1
        AcceptanceLog.record("write_failure", fields: ["kind": String(describing: type(of: error)), "code": code])
        errorMessage = error.localizedDescription
        if pendingRecord != nil {
            state = .pendingRestore
            statusMessage = "连接中断，请保持本机 VPN 开启后重连或恢复定位"
        } else {
            state = .blocked(error.localizedDescription)
            statusMessage = "连接未就绪"
        }
    }

    private func setTimeline(_ points: [TrackPoint]) {
        timeline = points
        timelineCumulative = TrackMetrics.cumulativeDistances(points)
    }

    private func durationSeconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
