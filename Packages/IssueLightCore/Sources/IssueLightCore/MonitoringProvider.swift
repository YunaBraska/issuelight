import Foundation
import Security

public enum ProviderCredential: @unchecked Sendable {
    case password(String)
    case apiKey(String)
    case clientIdentity(SecIdentity)
}

public struct ProviderSOCKSProxy: Equatable, Sendable {
    public let host: String
    public let port: Int

    public init(host: String = "127.0.0.1", port: Int) {
        self.host = host
        self.port = port
    }
}

public struct ProviderAccess: @unchecked Sendable {
    public let credential: ProviderCredential
    public let trustedServerCertificate: SecCertificate?
    public let socksProxy: ProviderSOCKSProxy?

    public init(
        credential: ProviderCredential,
        trustedServerCertificate: SecCertificate? = nil,
        socksProxy: ProviderSOCKSProxy? = nil
    ) {
        self.credential = credential
        self.trustedServerCertificate = trustedServerCertificate
        self.socksProxy = socksProxy
    }

    public func routingThroughSOCKS(host: String = "127.0.0.1", port: Int) -> ProviderAccess {
        ProviderAccess(
            credential: credential,
            trustedServerCertificate: trustedServerCertificate,
            socksProxy: ProviderSOCKSProxy(host: host, port: port)
        )
    }
}

public struct ProviderCapabilities: Equatable, Sendable {
    public let authenticationMethods: Set<AuthenticationMethod>
    public let serverTrustMethods: Set<ServerTrustMethod>
    public let actions: Set<MonitoringActionKind>
    public let actionAuthenticationMethods: Set<AuthenticationMethod>
    public let apiKeyUsernameRequirement: APIKeyUsernameRequirement

    public init(
        authenticationMethods: Set<AuthenticationMethod>,
        serverTrustMethods: Set<ServerTrustMethod>,
        actions: Set<MonitoringActionKind> = [],
        actionAuthenticationMethods: Set<AuthenticationMethod>? = nil,
        apiKeyUsernameRequirement: APIKeyUsernameRequirement = .hidden
    ) {
        self.authenticationMethods = authenticationMethods
        self.serverTrustMethods = serverTrustMethods
        self.actions = actions
        self.actionAuthenticationMethods = actions.isEmpty
            ? []
            : actionAuthenticationMethods ?? authenticationMethods
        self.apiKeyUsernameRequirement = apiKeyUsernameRequirement
    }
}

public enum APIKeyUsernameRequirement: Equatable, Sendable {
    case hidden
    case optional
    case required
}

public enum MonitoringActionKind: String, Hashable, Sendable {
    case recheck
    case acknowledge
    case scheduleDowntime
}

public enum MonitoringAction: Equatable, Sendable {
    case recheck
    case acknowledge(author: String, comment: String)
    case scheduleDowntime(author: String, comment: String, start: Date, end: Date)

    public var kind: MonitoringActionKind {
        switch self {
        case .recheck:
            return .recheck
        case .acknowledge:
            return .acknowledge
        case .scheduleDowntime:
            return .scheduleDowntime
        }
    }
}

public enum MonitoringActionResult: Equatable, Sendable {
    case completed
    case rejected(String)
    case failed(ConnectionFailure)
}

public struct ProviderDescriptor: Equatable, Sendable {
    public let id: ProviderID
    public let displayName: String
    public let endpointExample: String
    public let capabilities: ProviderCapabilities

    public init(
        id: ProviderID,
        displayName: String,
        endpointExample: String = "",
        capabilities: ProviderCapabilities
    ) {
        self.id = id
        self.displayName = displayName
        self.endpointExample = endpointExample
        self.capabilities = capabilities
    }
}

public protocol MonitoringProvider: Sendable {
    var descriptor: ProviderDescriptor { get }
    func recognizesServerAddress(_ url: URLComponents) -> Bool
    func endpointCandidates(from hint: String) -> [URL]
    func validate(_ source: MonitoringSource) -> [SourceValidationIssue]
    func supportedActions(for source: MonitoringSource) -> Set<MonitoringActionKind>
    func testConnection(
        to source: MonitoringSource,
        access: ProviderAccess
    ) async -> ConnectionTestResult
    func loadSnapshot(
        from source: MonitoringSource,
        access: ProviderAccess
    ) async -> SnapshotLoadResult
    func perform(
        _ action: MonitoringAction,
        on issue: MonitoringIssue,
        from source: MonitoringSource,
        access: ProviderAccess
    ) async -> MonitoringActionResult
    func defaultWebBaseURL(for source: MonitoringSource) -> URL?
    func webBaseHint(from input: String) -> URL?
    func detectedWebBaseURL(for source: MonitoringSource) async -> URL?
    func webURL(for issue: MonitoringIssue, from source: MonitoringSource) -> URL?
}

public extension MonitoringProvider {
    func recognizesServerAddress(_ url: URLComponents) -> Bool { false }

    func webBaseHint(from input: String) -> URL? { nil }

    func detectedWebBaseURL(for source: MonitoringSource) async -> URL? { nil }

    func endpointCandidates(from hint: String) -> [URL] {
        let value = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let url = URL(string: value) else { return [] }
        return [url]
    }

    func defaultWebBaseURL(for source: MonitoringSource) -> URL? {
        nil
    }

    func supportedActions(for source: MonitoringSource) -> Set<MonitoringActionKind> {
        let capabilities = descriptor.capabilities
        guard capabilities.actionAuthenticationMethods.contains(source.authentication.method) else {
            return []
        }
        return capabilities.actions
    }

    func webURL(for issue: MonitoringIssue, from source: MonitoringSource) -> URL? {
        nil
    }

    func perform(
        _ action: MonitoringAction,
        on issue: MonitoringIssue,
        from source: MonitoringSource,
        access: ProviderAccess
    ) async -> MonitoringActionResult {
        .rejected("This provider does not support the requested action.")
    }
}

public enum ProviderRegistryError: Error, Equatable {
    case duplicateProvider(ProviderID)
}

public struct ProviderRegistry: Sendable {
    private let providers: [ProviderID: any MonitoringProvider]

    private init(indexedProviders: [ProviderID: any MonitoringProvider]) {
        providers = indexedProviders
    }

    public init(_ providers: [any MonitoringProvider]) throws {
        var indexed: [ProviderID: any MonitoringProvider] = [:]
        for provider in providers {
            let id = provider.descriptor.id
            guard indexed[id] == nil else {
                throw ProviderRegistryError.duplicateProvider(id)
            }
            indexed[id] = provider
        }
        self.providers = indexed
    }

    public func provider(for id: ProviderID) -> (any MonitoringProvider)? {
        providers[id]
    }

    public func suggestedProvider(for input: String) -> ProviderID? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = value.hasPrefix("//") ? "https:\(value)"
            : value.contains("://") ? value : "https://\(value)"
        guard let url = URLComponents(string: address),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        let candidates = providers.values.filter { $0.recognizesServerAddress(url) }
        return candidates.count == 1 ? candidates.first?.descriptor.id : nil
    }

    public var descriptors: [ProviderDescriptor] {
        providers.values
            .map(\.descriptor)
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    public static func builtIn() -> ProviderRegistry {
        let checkmk = CheckmkProvider()
        let icinga = Icinga2Provider()
        let nagios = NagiosCoreProvider()
        let thruk = ThrukProvider()
        return ProviderRegistry(
            indexedProviders: [
                checkmk.descriptor.id: checkmk,
                icinga.descriptor.id: icinga,
                nagios.descriptor.id: nagios,
                thruk.descriptor.id: thruk,
            ]
        )
    }
}
