import Foundation
import XCTest
@testable import AConsoleMobileKit

final class LoopbackConfigurationTests: XCTestCase {
    func testExportLimitsTrafficToLocalDeviceAndContainsNoDNSOverride() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try LoopbackConfiguration.export(to: directory)
        let contents = try String(contentsOf: url, encoding: .utf8)
        let fields = Dictionary(uniqueKeysWithValues: contents.split(separator: "\n").compactMap { line -> (String, String)? in
            guard let separator = line.firstIndex(of: "=") else { return nil }
            return (line[..<separator].trimmingCharacters(in: .whitespaces),
                    line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces))
        })
        XCTAssertEqual(fields["Endpoint"], "127.0.0.1:51820")
        XCTAssertEqual(fields["AllowedIPs"], "10.7.0.1/32")
        XCTAssertNil(fields["DNS"])
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(fields["PrivateKey"]))?.count, 32)
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(fields["PublicKey"]))?.count, 32)
    }
}
