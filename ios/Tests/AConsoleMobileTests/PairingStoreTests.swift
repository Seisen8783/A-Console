import CryptoKit
import Foundation
import XCTest
@testable import AConsoleMobileKit

final class PairingStoreTests: XCTestCase {
    func testRemoteRecordValidationRejectsMismatchedKeysAndEmptyIdentifier() throws {
        let key = Curve25519.Signing.PrivateKey()
        var record: [String: Any] = ["public_key": key.publicKey.rawRepresentation,
                                     "private_key": key.rawRepresentation, "identifier": "test-device-1234"]
        func data() throws -> Data { try PropertyListSerialization.data(fromPropertyList: record, format: .xml, options: 0) }
        let summary = try PairingStore.validate(data())
        XCTAssertTrue(summary.isRemote)
        XCTAssertEqual(summary.hostIDMasked, "…1234")
        record["public_key"] = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        XCTAssertThrowsError(try PairingStore.validate(data()))
        record["public_key"] = key.publicKey.rawRepresentation
        record["identifier"] = " "
        XCTAssertThrowsError(try PairingStore.validate(data()))
        record["identifier"] = "valid"
        record["private_key"] = Data(repeating: 0, count: 31)
        XCTAssertThrowsError(try PairingStore.validate(data()))
    }
}
