import Foundation
import TrackCore
import XCTest
@testable import AConsoleMobileKit

final class ReplayEngineTests: XCTestCase {
    private final class MockHandle: DeviceBridgeSessionHandle, @unchecked Sendable {
        let info: BridgeDeviceInfo
        var setCalls: [(Double, Double)] = []
        var clearCalls = 0
        var closeCalls = 0
        var failNextSetWithTransient = false

        init(info: BridgeDeviceInfo) {
            self.info = info
        }

        func deviceInfo() async throws -> BridgeDeviceInfo { info }
        func mountDDI(restoreDirectory: URL, timeout: Duration) async throws {}
        func openLocationChannel() async throws {}

        func setLocation(latitude: Double, longitude: Double) async throws {
            if failNextSetWithTransient {
                failNextSetWithTransient = false
                throw BridgeError(code: .tunnel, message: "simulated drop")
            }
            setCalls.append((latitude, longitude))
        }

        func clearLocation() async throws {
            clearCalls += 1
        }

        func ping() async throws {}

        func close() async {
            closeCalls += 1
        }
    }

    private final class MockConnector: DeviceBridgeConnecting, @unchecked Sendable {
        var handles: [MockHandle] = []
        var openCalls = 0
        var ddiMounted = true

        func openLoopbackSession(host: String, port: UInt16, pairingPlist: Data, timeout: Duration) async throws -> any DeviceBridgeSessionHandle {
            openCalls += 1
            let handle = MockHandle(info: BridgeDeviceInfo(productVersion: "18.3",
                                                           deviceName: "Test iPhone",
                                                           developerMode: true,
                                                           ddiMounted: ddiMounted))
            handles.append(handle)
            return handle
        }
    }

    private final class MemoryPendingStore: PendingRestoreStoring, @unchecked Sendable {
        var record: PendingRestoreRecord?
        func load() -> PendingRestoreRecord? { record }
        func save(_ record: PendingRestoreRecord) { self.record = record }
        func clear() { self.record = nil }
    }

    @MainActor
    func testDailyPreferencesRestoreWithoutStartingLocation() throws {
        let name = "AConsolePreferencesTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let connector = MockConnector()
        let engine = ReplayEngine(session: DeviceSession(connector: connector), pendingStore: MemoryPendingStore())
        engine.loadBundledTrack()
        engine.paceInput = "6:30"; engine.lapsInput = "3"; engine.useCenterline = false
        ReplayPreferences(engine).save(to: defaults)
        let restored = ReplayEngine(session: DeviceSession(connector: connector), pendingStore: MemoryPendingStore())
        restored.loadBundledTrack()
        try XCTUnwrap(ReplayPreferences.load(from: defaults)).apply(to: restored)
        XCTAssertEqual(restored.paceInput, "6:30")
        XCTAssertEqual(restored.lapCount, 3)
        XCTAssertFalse(restored.useCenterline)
        XCTAssertEqual(connector.openCalls, 0)
        restored.lengthMode = .kilometers
        restored.targetKilometers = "0"
        XCTAssertNotNil(restored.configurationProblem)
    }

    func testStartupPrioritizesRecoveryAndSeparatesVPNFromSession() {
        XCTAssertEqual(StartupStep.next(hasPairing: true, vpnReachable: true, sessionReady: true, pendingRestore: true), .restore)
        XCTAssertEqual(StartupStep.next(hasPairing: false, vpnReachable: true, sessionReady: false, pendingRestore: false), .pairing)
        XCTAssertEqual(StartupStep.next(hasPairing: true, vpnReachable: false, sessionReady: false, pendingRestore: false), .vpn)
        XCTAssertEqual(StartupStep.next(hasPairing: true, vpnReachable: true, sessionReady: false, pendingRestore: false), .connect)
        XCTAssertEqual(StartupStep.next(hasPairing: true, vpnReachable: true, sessionReady: true, pendingRestore: false), .ready)
    }

    @MainActor
    func testAnchorAndFinishedPlaybackKeepHoldingUntilExplicitReset() async throws {
        let connector = MockConnector()
        let store = MemoryPendingStore()
        let engine = ReplayEngine(session: DeviceSession(connector: connector), pendingStore: store)
        engine.loadBundledTrack()
        engine.useCenterline = false
        engine.lapsInput = "2"
        engine.rebuildRoute()
        XCTAssertEqual(engine.lapCount, 2)
        await engine.connect(pairingPlist: Data([1]), configuration: .init())
        await engine.locateStart()
        let handle = try XCTUnwrap(connector.handles.last)
        await engine.seek(to: engine.totalDuration / 2)
        let heldPoint = try XCTUnwrap(handle.setCalls.last)
        try await Task.sleep(for: .milliseconds(5200))
        XCTAssertGreaterThanOrEqual(handle.setCalls.count, 3)
        XCTAssertEqual(handle.setCalls.last?.0, heldPoint.0)
        XCTAssertEqual(handle.setCalls.last?.1, heldPoint.1)
        engine.startPlayback(fromIndex: engine.timeline.count - 1)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(engine.state, .finished)
        let finishedCount = handle.setCalls.count
        try await Task.sleep(for: .milliseconds(5200))
        XCTAssertGreaterThan(handle.setCalls.count, finishedCount)
        XCTAssertNotNil(store.record)
        XCTAssertEqual(handle.clearCalls, 0, "Natural completion must keep the simulated start location")
        await engine.restoreRealLocation()
        XCTAssertEqual(engine.state, .ready)
        XCTAssertEqual(handle.clearCalls, 1)
        XCTAssertNil(store.record)
    }

    func testPairingStoreValidationRejectsIncompletePlist() throws {
        let incomplete = try PropertyListSerialization.data(fromPropertyList: ["HostID": "abc"],
                                                            format: .xml,
                                                            options: 0)
        XCTAssertThrowsError(try PairingStore.validate(incomplete))

        let validDict: [String: Any] = [
            "HostID": "HOST-1234-ABCD",
            "SystemBUID": "BUID-5678",
            "HostCertificate": Data([1, 2, 3]),
            "HostPrivateKey": Data([4, 5, 6]),
            "RootCertificate": Data([7, 8, 9]),
            "DeviceCertificate": Data([10, 11, 12]),
        ]
        let valid = try PropertyListSerialization.data(fromPropertyList: validDict, format: .xml, options: 0)
        let summary = try PairingStore.validate(valid)
        XCTAssertEqual(summary.hostIDMasked, "…ABCD")
        XCTAssertEqual(summary.systemBUID, "BUID-5678")
    }

    @MainActor
    func testLocateStartReplayAndRestoreLifecycle() async throws {
        let connector = MockConnector()
        let session = DeviceSession(connector: connector)
        let pendingStore = MemoryPendingStore()
        let engine = ReplayEngine(session: session, pendingStore: pendingStore)
        engine.loadBundledTrack()

        XCTAssertFalse(engine.timeline.isEmpty)

        await engine.connect(pairingPlist: Data([1]), configuration: .init())
        XCTAssertEqual(engine.state, .ready)

        await engine.locateStart()
        XCTAssertEqual(engine.state, .atStart)
        XCTAssertNotNil(pendingStore.load())
        XCTAssertEqual(connector.handles.last?.setCalls.count, 1)

        // Simulate readback matching written start coordinate.
        let startPoint = try XCTUnwrap(engine.timeline.first)
        engine.observeReadbackLocation(latitude: startPoint.latitude, longitude: startPoint.longitude)
        if case let .active(accuracy) = engine.readbackStatus {
            XCTAssertLessThan(accuracy, 1.0)
        } else {
            XCTFail("Expected active readback status, got \(engine.readbackStatus)")
        }

        // Simulate transient connection drop triggering automatic reconnect on next write.
        connector.handles.last?.failNextSetWithTransient = true
        await engine.seek(to: engine.totalDuration / 2)
        XCTAssertEqual(connector.openCalls, 2)
        XCTAssertEqual(connector.handles.last?.setCalls.count, 1)

        await engine.restoreRealLocation()
        XCTAssertEqual(engine.state, .ready)
        XCTAssertNil(pendingStore.load())
        XCTAssertEqual(connector.handles.last?.clearCalls, 1)
    }

    @MainActor
    func testUnmountedDDIWithoutCachedRestoreDirectoryBlocksWithGuidance() async {
        let connector = MockConnector()
        connector.ddiMounted = false
        let session = DeviceSession(connector: connector)
        let engine = ReplayEngine(session: session, pendingStore: MemoryPendingStore())

        await engine.connect(pairingPlist: Data([1]), configuration: .init(ddiRestoreDirectory: nil))
        if case let .blocked(message) = engine.state {
            XCTAssertTrue(message.contains("DDI"))
        } else {
            XCTFail("Expected blocked state when DDI is unmounted and uncached, got \(engine.state)")
        }
    }

    @MainActor
    func testUpdatingLapsWhilePausedPreservesPlaybackPosition() async throws {
        let connector = MockConnector()
        let session = DeviceSession(connector: connector)
        let engine = ReplayEngine(session: session, pendingStore: MemoryPendingStore())
        engine.loadBundledTrack()
        await engine.connect(pairingPlist: Data([1]), configuration: .init())

        let singleLapCount = engine.timeline.count
        XCTAssertGreaterThan(singleLapCount, 2)

        engine.startPlayback(fromIndex: 0)
        await engine.seek(to: engine.totalDuration / 2)
        engine.pause()
        let pausedIdx = try XCTUnwrap(engine.pointIndex)
        let pausedElapsed = engine.elapsed

        engine.lapsInput = "3"
        engine.rebuildTimeline()

        XCTAssertEqual(engine.pointIndex, pausedIdx)
        XCTAssertEqual(engine.elapsed, pausedElapsed, accuracy: 0.001)
        XCTAssertGreaterThan(engine.timeline.count, singleLapCount * 2)
        XCTAssertEqual(engine.currentLap, 1)
        XCTAssertEqual(connector.handles.last?.clearCalls, 0, "Pause must never reset location")
        XCTAssertEqual(engine.state, .paused)
        await engine.restoreRealLocation()
    }

    @MainActor
    func testDirectLocateStartAutoConnectsAndInitialFailureDoesNotPollutePendingStore() async {
        final class FailingOnceConnector: DeviceBridgeConnecting, @unchecked Sendable {
            var shouldFail = true
            func openLoopbackSession(host: String, port: UInt16, pairingPlist: Data, timeout: Duration) async throws -> any DeviceBridgeSessionHandle {
                if shouldFail {
                    throw BridgeError(code: .unreachable, message: "vpn off")
                }
                return MockHandle(info: BridgeDeviceInfo(productVersion: "18.3",
                                                         deviceName: "Test iPhone",
                                                         developerMode: true,
                                                         ddiMounted: true))
            }
        }

        let connector = FailingOnceConnector()
        let pendingStore = MemoryPendingStore()
        let session = DeviceSession(connector: connector)
        let engine = ReplayEngine(session: session, pendingStore: pendingStore)
        engine.loadBundledTrack()
        await engine.syncSessionConfiguration(pairingPlist: Data([1]), configuration: .init())

        // Initial failure before any point was ever written must NOT mark pendingRestore.
        await engine.locateStart()
        XCTAssertNil(pendingStore.load())
        if case .blocked = engine.state {
            // expected
        } else {
            XCTFail("Expected blocked state on initial unreachable error, got \(engine.state)")
        }

        // Once VPN is turned on, tapping locateStart directly succeeds without explicit connect().
        connector.shouldFail = false
        await engine.locateStart()
        XCTAssertEqual(engine.state, .atStart)
        XCTAssertNotNil(pendingStore.load())
        await engine.restoreRealLocation()
    }
}
