import CryptoKit
import Foundation
import XCTest
@testable import UnRealConsole

final class PrivateRecordStoreTests: XCTestCase {
    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("private-vault-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    func testMigrationIsPersistedWithoutReadingLegacyAgain() throws {
        let root = try temporary(), store = PrivateRecordStore(directory: root)
        let record = Data("hardware-wrapped-key".utf8)
        var calls = 0
        XCTAssertEqual(try store.load(service: "s", account: "a") { calls += 1; return record }, record)
        XCTAssertEqual(try PrivateRecordStore(directory: root).load(service: "s", account: "a") { XCTFail("must not ask keychain after migration"); return nil }, record)
        XCTAssertEqual(calls, 1)
        let permissions = try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o700)
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
    }
    func testDeniedMigrationDoesNotReplaceExistingKeyOrCreateRecord() throws {
        let root = try temporary(), store = PrivateRecordStore(directory: root)
        XCTAssertThrowsError(try store.load(service: "s", account: "a") { throw PrivateRecordStore.StoreError.legacyAuthorizationRequired })
        XCTAssertNil(try store.load(service: "s", account: "a"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.pathExtension == "record" }.count, 0)
    }
    func testCreateIsAtomicAndServiceAccountsRemainSeparate() throws {
        let store = PrivateRecordStore(directory: try temporary())
        XCTAssertEqual(try store.loadOrCreate(service: "one", account: "key") { Data([1]) }, Data([1]))
        XCTAssertEqual(try store.loadOrCreate(service: "one", account: "key") { XCTFail("must preserve original hardware key"); return Data([2]) }, Data([1]))
        try store.save(Data([3]), service: "two", account: "key")
        XCTAssertEqual(try store.load(service: "one", account: "key"), Data([1]))
        XCTAssertEqual(try store.load(service: "two", account: "key"), Data([3]))
        XCTAssertThrowsError(try store.save(Data(repeating: 0, count: 65_537), service: "one", account: "key"))
        XCTAssertEqual(try store.load(service: "one", account: "key"), Data([1]))
    }
    func testSymlinkRootAndRecordAreRejected() throws {
        let parent = try temporary(), target = parent.appendingPathComponent("target"), link = parent.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try PrivateRecordStore(directory: link).save(Data([1]), service: "s", account: "a"))
        let filename = SHA256.hash(data: Data("s\na".utf8)).map { String(format: "%02x", $0) }.joined() + ".record"
        let external = parent.appendingPathComponent("untouched")
        try Data([9]).write(to: external)
        try FileManager.default.createSymbolicLink(at: target.appendingPathComponent(filename), withDestinationURL: external)
        XCTAssertThrowsError(try PrivateRecordStore(directory: target).load(service: "s", account: "a"))
        XCTAssertEqual(try Data(contentsOf: external), Data([9]))
    }
}
