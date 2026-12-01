import Foundation

/// Opt-in evidence for device acceptance, with no location coordinates or credentials.
@MainActor
enum AcceptanceLog {
    private static var handle: FileHandle?
    private static var started = false

    static func importTestPairingIfRequested() throws {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("--acceptance-import-pairing") else { return }
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("device.mobiledevicepairing")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        _ = try PairingStore.save(Data(contentsOf: file))
        try FileManager.default.removeItem(at: file)
        record("pairing_imported")
        #endif
    }

    static func importTestDDIIfRequested() async throws -> DDIStore.Summary? {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("--acceptance-import-ddi") else { return nil }
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("iOS-DDI-Restore.zip")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let summary = try await Task.detached(priority: .utility) {
            try DDIStore.importArchive(from: file)
        }.value
        try? FileManager.default.removeItem(at: file)
        record("ddi_imported", fields: ["files": summary.fileCount, "bytes": summary.totalBytes])
        return summary
        #else
        return nil
        #endif
    }

    static func record(_ event: String, fields: [String: Any] = [:]) {
        guard ProcessInfo.processInfo.arguments.contains("--acceptance-log") else { return }
        do {
            if !started {
                started = true
                let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("Acceptance", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let file = directory.appendingPathComponent("run-\(UUID().uuidString).jsonl")
                var attributes: [FileAttributeKey: Any] = [:]
                #if os(iOS)
                attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
                #endif
                guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: attributes) else { return }
                handle = try FileHandle(forWritingTo: file)
            }
            var entry = fields
            entry["event"] = event
            entry["time"] = Date().timeIntervalSince1970
            entry["uptime"] = ProcessInfo.processInfo.systemUptime
            var data = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])
            data.append(0x0a)
            try handle?.write(contentsOf: data)
        } catch {
            NSLog("Acceptance log write failed: %@", error.localizedDescription)
        }
    }
}
