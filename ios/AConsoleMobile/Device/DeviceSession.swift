import Foundation

/// Serializes device session operations and handles exponential-backoff reconnection
/// on transient loopback or RemoteXPC tunnel drops.
public actor DeviceSession {
    public struct Configuration: Sendable {
        public var host: String
        public var port: UInt16
        public var timeout: Duration
        public var ddiRestoreDirectory: URL?

        public init(host: String = "10.7.0.1",
                    port: UInt16 = 62078,
                    timeout: Duration = .seconds(8),
                    ddiRestoreDirectory: URL? = nil) {
            self.host = host
            self.port = port
            self.timeout = timeout
            self.ddiRestoreDirectory = ddiRestoreDirectory
        }
    }

    private let connector: any DeviceBridgeConnecting
    private var configuration: Configuration
    private var pairingPlist: Data?
    private var handle: (any DeviceBridgeSessionHandle)?
    private var channelOpen = false
    private var hasEstablishedSession = false

    public init(connector: any DeviceBridgeConnecting, configuration: Configuration = .init()) {
        self.connector = connector
        self.configuration = configuration
    }

    public func updateConfiguration(_ configuration: Configuration, pairingPlist: Data?) {
        self.configuration = configuration
        self.pairingPlist = pairingPlist
    }

    public func connect(pairingPlist: Data) async throws -> BridgeDeviceInfo {
        self.pairingPlist = pairingPlist
        await close()

        let session: any DeviceBridgeSessionHandle
        do {
            session = try await connector.openLoopbackSession(host: configuration.host,
                                                              port: configuration.port,
                                                              pairingPlist: pairingPlist,
                                                              timeout: configuration.timeout)
        } catch let error as BridgeError where error.code == .unreachable || error.code == .timeout {
            throw BridgeError(
                code: error.code,
                message: "无法完成本机连接（\(configuration.host):\(configuration.port)）。请确认所选 VPN 已开启；如端口预检通过但仍失败，请导出测试日志检查调试会话。",
                diagnostic: error.diagnostic ?? error.message
            )
        } catch let error as BridgeError where error.code == .pairing {
            throw BridgeError(
                code: .pairing,
                message: "配对凭证无效或已失效（\(error.message)）。请重新导出并导入本机配对文件。"
            )
        }
        self.handle = session
        var info = try await session.deviceInfo()
        guard info.developerMode else {
            await close()
            throw BridgeError(code: .developerModeDisabled, message: "请在 iPhone「设置 → 隐私与安全性」开启开发者模式。")
        }

        if !info.ddiMounted {
            guard let ddiDir = configuration.ddiRestoreDirectory else {
                await close()
                throw BridgeError(
                    code: .ddi,
                    message: "手机重启后尚未挂载开发者磁盘镜像（DDI）。请先在「设置」中导入 DDI 压缩包并保持联网重试，或连一次电脑完成挂载。"
                )
            }
            try await session.mountDDI(restoreDirectory: ddiDir, timeout: .seconds(90))
            info = try await session.deviceInfo()
        }

        try await session.openLocationChannel()
        channelOpen = true
        hasEstablishedSession = true
        return info
    }

    public func setLocation(latitude: Double, longitude: Double) async throws {
        if let handle, channelOpen {
            do {
                try await handle.setLocation(latitude: latitude, longitude: longitude)
                return
            } catch let error as BridgeError where error.isTransientConnectionError {
                try await reconnectWithBackoff()
            }
        } else if hasEstablishedSession {
            try await reconnectWithBackoff()
        } else {
            try await connectOnceUsingStoredOrKeychainPairing()
        }

        guard let handle else {
            throw BridgeError(code: .tunnel, message: "设备会话未连接。")
        }
        try await handle.setLocation(latitude: latitude, longitude: longitude)
    }

    public func clearLocation() async throws {
        if handle == nil {
            if hasEstablishedSession {
                try await reconnectWithBackoff()
            } else {
                try await connectOnceUsingStoredOrKeychainPairing()
            }
        }
        guard let handle else {
            throw BridgeError(code: .tunnel, message: "无法连接设备以恢复真实定位。")
        }
        if !channelOpen {
            try await handle.openLocationChannel()
            channelOpen = true
        }
        try await handle.clearLocation()
    }

    public func ping() async throws {
        guard let handle else {
            throw BridgeError(code: .tunnel, message: "设备会话未连接。")
        }
        try await handle.ping()
    }

    public func close() async {
        channelOpen = false
        if let handle {
            self.handle = nil
            await handle.close()
        }
    }

    private func resolvePairingPlist() throws -> Data {
        if let pairingPlist {
            return pairingPlist
        }
        if let loaded = try PairingStore.load() {
            self.pairingPlist = loaded
            return loaded
        }
        throw BridgeError(code: .pairing, message: "缺少配对文件，请先在「设置」中导入 .mobiledevicepairing 文件。")
    }

    private func connectOnceUsingStoredOrKeychainPairing() async throws {
        let plist = try resolvePairingPlist()
        _ = try await connect(pairingPlist: plist)
    }

    private func reconnectWithBackoff() async throws {
        let plist = try resolvePairingPlist()
        let delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)]
        var lastError: Error?

        for delay in delays {
            try Task.checkCancellation()
            do {
                _ = try await connect(pairingPlist: plist)
                return
            } catch let error as BridgeError where !error.isTransientConnectionError {
                throw error
            } catch {
                lastError = error
                try await Task.sleep(for: delay)
            }
        }
        throw lastError ?? BridgeError(code: .unreachable, message: "回环重连失败，请确认所选的本机 VPN 已开启，并检查 Wi-Fi 或热点连接。")
    }
}
