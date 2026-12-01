import Foundation
import LocalAuthentication
import Security

public struct BasicCredentialScope: Codable, Hashable, Sendable {
    public let sourceID: UUID
    public let server: String
    public let port: Int
    public let scheme: String
    public let account: String

    public init(source: MonitoringSource) throws {
        guard case .basic(let username) = source.authentication else {
            throw CredentialScopeError.basicAuthenticationRequired
        }
        guard let components = URLComponents(url: source.endpoint, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            throw CredentialScopeError.invalidEndpoint
        }

        sourceID = source.id
        server = host
        port = components.port ?? (scheme == "https" ? 443 : 80)
        self.scheme = scheme
        account = username
    }
}

public struct APIKeyCredentialScope: Codable, Hashable, Sendable {
    public let sourceID: UUID
    public let server: String
    public let port: Int
    public let scheme: String
    public let account: String

    public init(source: MonitoringSource) throws {
        guard case .apiKey(let username) = source.authentication else {
            throw CredentialScopeError.apiKeyAuthenticationRequired
        }
        guard let components = URLComponents(url: source.endpoint, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            throw CredentialScopeError.invalidEndpoint
        }

        sourceID = source.id
        server = host
        port = components.port ?? (scheme == "https" ? 443 : 80)
        self.scheme = scheme
        account = username.isEmpty ? "IssueLight API key" : username
    }
}

public enum CredentialScopeError: Error, Equatable {
    case basicAuthenticationRequired
    case apiKeyAuthenticationRequired
    case invalidEndpoint
}

public enum KeychainVaultError: Error, Equatable {
    case interactionNotAllowed
    case unexpectedStatus(OSStatus)
    case invalidStoredVault
}

public actor KeychainVault {
    private struct Contents: Codable, Equatable {
        var passwords: [BasicCredentialScope: String] = [:]
        var apiKeys: [APIKeyCredentialScope: String] = [:]
        var certificates: [String: Data] = [:]
    }

    private let bundleIdentifier: String
    private let keychainContext: KeychainAccessContext?

    public init(bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "berlin.yuna.issuelight") {
        self.bundleIdentifier = bundleIdentifier
        keychainContext = nil
    }

    init(
        bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "berlin.yuna.issuelight",
        keychainContext: KeychainAccessContext
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.keychainContext = keychainContext
    }

    public func password(for scope: BasicCredentialScope) throws -> String? {
        try read { $0.passwords[scope] }
    }

    public func apiKey(for scope: APIKeyCredentialScope) throws -> String? {
        try read { $0.apiKeys[scope] }
    }

    public func containsPassword(for scope: BasicCredentialScope) throws -> Bool {
        try password(for: scope) != nil
    }

    public func containsAPIKey(for scope: APIKeyCredentialScope) throws -> Bool {
        try apiKey(for: scope) != nil
    }

    public func store(_ password: String, for scope: BasicCredentialScope) throws {
        try update(interaction: .allow) { $0.passwords[scope] = password }
    }

    public func store(_ apiKey: String, for scope: APIKeyCredentialScope) throws {
        try update(interaction: .allow) { $0.apiKeys[scope] = apiKey }
    }

    public func deletePassword(for scope: BasicCredentialScope) throws {
        try update { $0.passwords[scope] = nil }
    }

    public func deleteAPIKey(for scope: APIKeyCredentialScope) throws {
        try update { $0.apiKeys[scope] = nil }
    }

    func serverCertificate(id: String) throws -> Data? {
        try read { $0.certificates[id] }
    }

    func storeServerCertificate(_ data: Data, id: String) throws {
        try update(interaction: .allow) { $0.certificates[id] = data }
    }

    func deleteServerCertificate(id: String) throws {
        try update { $0.certificates[id] = nil }
    }

    func retainServerCertificates(_ referencedIDs: Set<String>) throws -> Set<String> {
        try update { contents in
            let removedIDs = Set(contents.certificates.keys).subtracting(referencedIDs)
            for id in removedIDs {
                contents.certificates[id] = nil
            }
            return removedIDs
        }
    }

    private var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: bundleIdentifier,
            kSecAttrAccount as String: "vault",
            kSecAttrLabel as String: "IssueLight Vault",
        ]
    }

    private func read<Value>(_ select: (Contents) -> Value) throws -> Value {
        try KeychainInteraction.fail.withLegacyAccess(onError: KeychainVaultError.unexpectedStatus) {
            select(try load(interaction: .fail) ?? Contents())
        }
    }

    private func update<Value>(
        interaction: KeychainInteraction = .fail,
        _ change: (inout Contents) -> Value
    ) throws -> Value {
        // The lock spans the read and write, including calls from other vault instances.
        try interaction.withLegacyAccess(onError: KeychainVaultError.unexpectedStatus) {
            let stored = try load(interaction: interaction)
            let previous = stored ?? Contents()
            var contents = previous
            let value = change(&contents)
            guard contents != previous else { return value }

            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(contents)
            let status: OSStatus
            if stored == nil {
                var query = keychainContext?.adding(item) ?? item
                query[kSecValueData as String] = data
                status = SecItemAdd(query as CFDictionary, nil)
            } else {
                let query = keychainContext?.matching(item) ?? item
                status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            }
            try Self.check(status)
            return value
        }
    }

    private func load(interaction: KeychainInteraction) throws -> Contents? {
        var query = keychainContext?.matching(item) ?? item
        let authenticationContext = LAContext()
        authenticationContext.interactionNotAllowed = interaction == .fail
        query[kSecUseAuthenticationContext as String] = authenticationContext
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try Self.check(status)
        guard let data = result as? Data,
              let contents = try? PropertyListDecoder().decode(Contents.self, from: data) else {
            throw KeychainVaultError.invalidStoredVault
        }
        return contents
    }

    private static func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess:
            return
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            throw KeychainVaultError.interactionNotAllowed
        default:
            throw KeychainVaultError.unexpectedStatus(status)
        }
    }
}
