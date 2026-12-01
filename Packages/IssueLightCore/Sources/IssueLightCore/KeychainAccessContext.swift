import Foundation
import Security

extension KeychainInteraction {
    private static let legacyAccessLock = NSLock()

    func withLegacyAccess<T>(
        onError: (OSStatus) -> Error,
        _ operation: () throws -> T
    ) throws -> T {
        try Self.legacyAccessLock.withLock {
            guard self == .fail else { return try operation() }

            // LAContext does not suppress file-based Keychain ACL dialogs.
            // Keep the process-wide setting scoped to the synchronous operation.
            var previous: DarwinBoolean = true
            let readStatus = SecKeychainGetUserInteractionAllowed(&previous)
            guard readStatus == errSecSuccess else { throw onError(readStatus) }
            let disableStatus = SecKeychainSetUserInteractionAllowed(false)
            guard disableStatus == errSecSuccess else { throw onError(disableStatus) }

            let result = Result { try operation() }
            let restoreStatus = SecKeychainSetUserInteractionAllowed(previous.boolValue)
            guard restoreStatus == errSecSuccess else { throw onError(restoreStatus) }
            return try result.get()
        }
    }
}

/// Restricts Keychain test operations to one isolated macOS Keychain.
struct KeychainAccessContext: @unchecked Sendable {
    let keychain: SecKeychain

    init(keychain: SecKeychain) {
        self.keychain = keychain
    }

    func matching(_ query: [String: Any]) -> [String: Any] {
        var scopedQuery = query
        scopedQuery[kSecMatchSearchList as String] = [keychain]
        return scopedQuery
    }

    func adding(_ query: [String: Any]) -> [String: Any] {
        var scopedQuery = query
        scopedQuery[kSecUseKeychain as String] = keychain
        return scopedQuery
    }
}
