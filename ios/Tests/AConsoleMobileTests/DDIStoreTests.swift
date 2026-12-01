import Foundation
import XCTest
@testable import AConsoleMobileKit

final class DDIStoreTests: XCTestCase {
    func testIncomingFileClassification() {
        XCTAssertEqual(IncomingFileKind.classify(URL(fileURLWithPath: "/tmp/iphone.mobiledevicepairing")), .pairing)
        XCTAssertEqual(IncomingFileKind.classify(URL(fileURLWithPath: "/tmp/pair.plist")), .pairing)
        XCTAssertEqual(IncomingFileKind.classify(URL(fileURLWithPath: "/tmp/run.gpx")), .track)
        XCTAssertEqual(IncomingFileKind.classify(URL(fileURLWithPath: "/tmp/run.KML")), .track)
        XCTAssertEqual(IncomingFileKind.classify(URL(fileURLWithPath: "/tmp/run.kmz")), .track)
        XCTAssertEqual(IncomingFileKind.classify(URL(fileURLWithPath: "/tmp/iOS-DDI-Restore.zip")), .ddiArchive)
        XCTAssertEqual(IncomingFileKind.classify(URL(fileURLWithPath: "/tmp/notes.txt")), .unsupported)
    }

    func testImportInspectAndClearDDIZip() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("ddistore-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let sourceRestore = tempRoot.appendingPathComponent("src/Restore", isDirectory: true)
        try fm.createDirectory(at: sourceRestore, withIntermediateDirectories: true)

        let manifestDict: [String: Any] = [
            "ProductBuildVersion": "21A329",
            "BuildIdentities": [
                ["Manifest": ["PersonalizedDMG": ["Info": ["Path": "Image.dmg"]]]]
            ],
        ]
        let manifestData = try PropertyListSerialization.data(fromPropertyList: manifestDict, format: .xml, options: 0)
        try manifestData.write(to: sourceRestore.appendingPathComponent("BuildManifest.plist"))
        try Data(repeating: 0x5A, count: 4096).write(to: sourceRestore.appendingPathComponent("Image.dmg"))
        try Data(repeating: 0xA5, count: 512).write(to: sourceRestore.appendingPathComponent("Image.dmg.trustcache"))

        let zipURL = tempRoot.appendingPathComponent("iOS-DDI-Restore.zip")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = tempRoot.appendingPathComponent("src", isDirectory: true)
        proc.arguments = ["-qry", zipURL.path, "Restore"]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        let targetRestore = tempRoot.appendingPathComponent("AppSupport/DDI/Restore", isDirectory: true)
        let summary = try DDIStore.importArchive(from: zipURL, to: targetRestore)
        XCTAssertEqual(summary.productBuildVersion, "21A329")
        XCTAssertEqual(summary.fileCount, 3)
        XCTAssertGreaterThan(summary.totalBytes, 4600)

        let inspected = DDIStore.inspect(at: targetRestore)
        XCTAssertEqual(inspected, summary)

        try DDIStore.clear(at: targetRestore)
        XCTAssertNil(DDIStore.inspect(at: targetRestore))
    }

    func testRejectsArchiveWithoutValidBuildManifest() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("ddistore-bad-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let dummyDir = tempRoot.appendingPathComponent("dummy", isDirectory: true)
        try fm.createDirectory(at: dummyDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: dummyDir.appendingPathComponent("readme.txt"))

        let zipURL = tempRoot.appendingPathComponent("bad.zip")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = dummyDir
        proc.arguments = ["-qry", zipURL.path, "readme.txt"]
        try proc.run()
        proc.waitUntilExit()

        let targetRestore = tempRoot.appendingPathComponent("Restore", isDirectory: true)
        XCTAssertThrowsError(try DDIStore.importArchive(from: zipURL, to: targetRestore))
    }
}
