import CryptoKit
import Foundation
import LocalAuthentication
import Security

extension Data {
    var urlBase64: String { base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}

struct MacDeviceIdentity {
    private let key: SecureEnclave.P256.Signing.PrivateKey
    init() throws {
        let authentication = LAContext(); authentication.interactionNotAllowed = true
        guard SecureEnclave.isAvailable else { throw ProfileError.invalid }
        if let saved = try RemoteSecrets.load("device-identity-v1") {
            key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: saved, authenticationContext: authentication)
        } else {
            var accessError: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                                               .privateKeyUsage, &accessError) else { throw ProfileError.invalid }
            key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access, authenticationContext: authentication)
            try RemoteSecrets.save("device-identity-v1", key.dataRepresentation)
        }
    }
    var publicJWK: [String: String] {
        let bytes = key.publicKey.x963Representation
        return ["kty": "EC", "crv": "P-256", "x": bytes.subdata(in: 1..<33).urlBase64,
                "y": bytes.subdata(in: 33..<65).urlBase64]
    }
    func sign(_ text: String) throws -> String { try key.signature(for: Data(text.utf8)).rawRepresentation.urlBase64 }
}
