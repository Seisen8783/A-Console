import Foundation
import TrackCore

public enum DDIStoreError: LocalizedError, Sendable {
    case missingBuildManifest
    case invalidBuildManifest
    case missingImagePayloads

    public var errorDescription: String? {
        switch self {
        case .missingBuildManifest:
            return "压缩包内未找到 BuildManifest.plist，请导入有效的 iOS DDI Restore 压缩包。"
        case .invalidBuildManifest:
            return "BuildManifest.plist 格式无效或缺少 BuildIdentities。"
        case .missingImagePayloads:
            return "DDI 压缩包缺少镜像负载文件（如 Image.dmg / TrustCache）。"
        }
    }
}

/// Manages the local Developer Disk Image (`Restore/`) cache inside Application Support
/// so A Console Mobile can personalize and mount DDI via Apple TSS after an iPhone reboot.
public enum DDIStore {
    public struct Summary: Sendable, Equatable {
        public let productBuildVersion: String?
        public let fileCount: Int
        public let totalBytes: Int64
    }

    public static var defaultRestoreDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return appSupport.appendingPathComponent("DDI/Restore", isDirectory: true)
    }

    public static func inspect(at restoreDirectory: URL = defaultRestoreDirectory) -> Summary? {
        try? validateDirectory(restoreDirectory)
    }

    public static func importArchive(from zipURL: URL,
                                     to restoreDirectory: URL = defaultRestoreDirectory) throws -> Summary {
        let fm = FileManager.default
        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("ddi-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stagingRoot) }

        try ZipReader.extractArchive(from: zipURL, to: stagingRoot)
        let candidateDir = try locateRestoreRoot(in: stagingRoot)
        let summary = try validateDirectory(candidateDir)

        let parentDir = restoreDirectory.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        if fm.fileExists(atPath: restoreDirectory.path) {
            try fm.removeItem(at: restoreDirectory)
        }
        try fm.moveItem(at: candidateDir, to: restoreDirectory)
        return summary
    }

    public static func clear(at restoreDirectory: URL = defaultRestoreDirectory) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: restoreDirectory.path) {
            try fm.removeItem(at: restoreDirectory)
        }
    }

    private static func locateRestoreRoot(in extractedRoot: URL) throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: extractedRoot.appendingPathComponent("BuildManifest.plist").path) {
            return extractedRoot
        }
        let restoreSubdir = extractedRoot.appendingPathComponent("Restore", isDirectory: true)
        if fm.fileExists(atPath: restoreSubdir.appendingPathComponent("BuildManifest.plist").path) {
            return restoreSubdir
        }
        let children = (try? fm.contentsOfDirectory(at: extractedRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        for child in children {
            if fm.fileExists(atPath: child.appendingPathComponent("BuildManifest.plist").path) {
                return child
            }
            let nestedRestore = child.appendingPathComponent("Restore", isDirectory: true)
            if fm.fileExists(atPath: nestedRestore.appendingPathComponent("BuildManifest.plist").path) {
                return nestedRestore
            }
        }
        throw DDIStoreError.missingBuildManifest
    }

    private static func validateDirectory(_ directory: URL) throws -> Summary {
        let fm = FileManager.default
        let manifestURL = directory.appendingPathComponent("BuildManifest.plist")
        guard fm.fileExists(atPath: manifestURL.path) else {
            throw DDIStoreError.missingBuildManifest
        }
        let data = try Data(contentsOf: manifestURL)
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = plist as? [String: Any],
              let identities = dict["BuildIdentities"] as? [[String: Any]],
              !identities.isEmpty else {
            throw DDIStoreError.invalidBuildManifest
        }

        let buildVersion = dict["ProductBuildVersion"] as? String
        var fileCount = 0
        var totalBytes: Int64 = 0
        var hasPayloadFile = false

        if let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) {
            for case let fileURL as URL in enumerator {
                let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true else { continue }
                fileCount += 1
                totalBytes += Int64(values.fileSize ?? 0)
                if fileURL.lastPathComponent != "BuildManifest.plist" {
                    hasPayloadFile = true
                }
            }
        }

        guard hasPayloadFile else {
            throw DDIStoreError.missingImagePayloads
        }
        return Summary(productBuildVersion: buildVersion, fileCount: fileCount, totalBytes: totalBytes)
    }
}
