import Foundation
import XCTest
@testable import UnRealConsole

final class DeviceSelectionTests: XCTestCase {
    override func tearDown() {
        let model = ConsoleModel.shared
        model.setPendingForTesting(nil)
        model.simulateBridgeSessionForTesting(action: "list", serial: nil, events: [
            #"{"kind":"devices","devices":[]}"#
        ])
        super.tearDown()
    }

    /// 回归测试：历史遗留的旧设备 pendingID（如 …2001E）绝不能锁死任何新接入的 iPhone（如 …9401C）。
    func testStalePendingDeviceNeverLocksNewlyConnectedIPhone() {
        let model = ConsoleModel.shared
        model.loadBundledTrack()
        model.setPendingForTesting("00008101-000629382232001E")

        model.simulateBridgeSessionForTesting(action: "list", serial: nil, events: [
            #"{"kind":"devices","devices":[{"id":"00008140-000123456789401C","name":"iPhone 17 Pro Max","version":"27.0.1","detail":"USB 已连接"}]}"#
        ])

        XCTAssertEqual(model.deviceID, "00008140-000123456789401C")
        XCTAssertTrue(model.canAnchor, "接入任意新 iPhone 时应立即可接管定位权限")
        XCTAssertTrue(model.canPlay, "接入任意新 iPhone 时应立即可开始回放")
        XCTAssertTrue(model.canRestart, "接入任意新 iPhone 时应立即可从起点重播")
        XCTAssertTrue(model.canRestore, "接入任意新 iPhone 时应立即可重置位置")
        XCTAssertEqual(model.restoreDeviceID, "00008140-000123456789401C",
                       "重置位置必须针对当前选中的 USB 设备，而不是未插线的历史设备")
    }

    /// 当没有任何 USB 设备在线时，重置目标回退到 pendingID，且支持手动忽略提醒。
    func testRestoreFallsBackToPendingWhenNoDeviceConnectedAndSupportsDismiss() {
        let model = ConsoleModel.shared
        model.loadBundledTrack()
        model.setPendingForTesting("00008101-000629382232001E")
        model.simulateBridgeSessionForTesting(action: "list", serial: nil, events: [
            #"{"kind":"devices","devices":[]}"#
        ])

        XCTAssertEqual(model.deviceID, "")
        XCTAssertEqual(model.restoreDeviceID, "00008101-000629382232001E")
        XCTAssertTrue(model.canRestore)

        model.dismissPending()
        XCTAssertNil(model.pendingID)
        XCTAssertFalse(model.canRestore)
    }

    /// 连接阶段即失败（尚未写入任何模拟点，clean=true）时，不应把原本干净的设备标记为待重置。
    func testFailedPlayBeforeFirstWriteDoesNotLeaveCleanDevicePending() {
        let model = ConsoleModel.shared
        model.loadBundledTrack()
        model.setPendingForTesting(nil)

        model.simulateBridgeSessionForTesting(action: "play", serial: "00008140-000123456789401C", events: [
            #"{"kind":"result","clean":true,"ok":false,"message":"请解锁 iPhone"}"#
        ])

        XCTAssertNil(model.pendingID)
    }
}
