import Foundation
import Security

enum ClientIdentitySigningAuthorization {
    static func requireNonInteractiveAccess(to identity: SecIdentity) throws {
        try KeychainInteraction.fail.withLegacyAccess(onError: KeychainIdentityCatalogError.unexpectedStatus) {
            var privateKey: SecKey?
            let privateKeyStatus = SecIdentityCopyPrivateKey(identity, &privateKey)
            if privateKeyStatus != errSecSuccess {
                throw keyAccessError(privateKeyStatus)
            }
            guard let privateKey else {
                throw KeychainIdentityCatalogError.malformedKeychainResult
            }

            let algorithms: [SecKeyAlgorithm] = [
                .rsaSignatureMessagePKCS1v15SHA256,
                .ecdsaSignatureMessageX962SHA256,
            ]
            guard let algorithm = algorithms.first(where: {
                SecKeyIsAlgorithmSupported(privateKey, .sign, $0)
            }) else {
                throw KeychainIdentityCatalogError.unexpectedStatus(errSecUnimplemented)
            }

            var signingError: Unmanaged<CFError>?
            let signature = SecKeyCreateSignature(
                privateKey,
                algorithm,
                Data("IssueLight client identity access check".utf8) as CFData,
                &signingError
            )
            guard signature != nil else {
                let status = signingError
                    .map { OSStatus(CFErrorGetCode($0.takeRetainedValue())) }
                    ?? errSecAuthFailed
                throw keyAccessError(status)
            }
        }
    }

    private static func keyAccessError(_ status: OSStatus) -> KeychainIdentityCatalogError {
        switch status {
        case errSecInteractionNotAllowed, errSecInteractionRequired, errSecAuthFailed, errSecUserCanceled,
             errAuthorizationDenied, errAuthorizationCanceled, errAuthorizationInteractionNotAllowed,
             errAuthorizationInternal:
            // A locked file-based Keychain can return errAuthorizationInternal from the signing call.
            return .interactionNotAllowed
        default:
            return .unexpectedStatus(status)
        }
    }
}
