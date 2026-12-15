import Security
import XCTest
@testable import IssueLightCore

final class Icinga2LiveConnectionTests: XCTestCase {
    private var testKeychain: TemporaryTestKeychain!

    override func setUpWithError() throws {
        testKeychain = try TemporaryTestKeychain()
    }

    override func tearDownWithError() throws {
        try testKeychain.delete()
        testKeychain = nil
    }

    func testPinnedLiveServerCertificateAcceptsExactLeaf() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              let endpoint = URL(string: endpointValue),
              let password = environment["ISSUELIGHT_ICINGA_BASIC_PASSWORD"],
              let certificatePath = environment["ISSUELIGHT_LIVE_ICINGA_SERVER_CERT_PATH"] else {
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }
        let fingerprint = try ServerCertificateFingerprint.sha256(
            at: URL(fileURLWithPath: certificatePath)
        )
        let source = MonitoringSource(
            name: "Pinned live server",
            providerID: Icinga2Provider.id,
            endpoint: endpoint,
            authentication: .basic(username: "issuelight-basic"),
            serverTrust: .pinnedCertificate(sha256: fingerprint)
        )
        let provider = try XCTUnwrap(ProviderRegistry.builtIn().provider(for: source.providerID))

        let result = await provider.testConnection(
            to: source,
            access: ProviderAccess(credential: .password(password))
        )

        XCTAssertEqual(result, .connected)
    }

    func testPresentedCertificateFetcherReadsTheLiveSelfSignedCertificate() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              let endpoint = URL(string: endpointValue),
              let certificatePath = environment["ISSUELIGHT_LIVE_ICINGA_SERVER_CERT_PATH"] else {
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }
        let expectedFingerprint = try ServerCertificateFingerprint.sha256(
            at: URL(fileURLWithPath: certificatePath)
        )

        let result = await PresentedServerCertificateFetcher.fetch(from: endpoint)

        guard case .fetched(let certificate) = result else {
            return XCTFail("Expected the live server certificate, got \(result)")
        }
        XCTAssertEqual(certificate.endpoint, endpoint)
        XCTAssertEqual(certificate.sha256Fingerprint, expectedFingerprint)
        XCTAssertFalse(certificate.subject.isEmpty)
        XCTAssertFalse(certificate.issuer?.isEmpty ?? true)
        XCTAssertNotNil(certificate.validFrom)
        XCTAssertNotNil(certificate.validUntil)
        if let validFrom = certificate.validFrom, let validUntil = certificate.validUntil {
            XCTAssertLessThan(validFrom, validUntil)
        }
    }

    func testPinnedLiveServerCertificateRejectsDifferentCertificate() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              let endpoint = URL(string: endpointValue),
              let password = environment["ISSUELIGHT_ICINGA_BASIC_PASSWORD"] else {
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }
        let unrelatedCertificate = try XCTUnwrap(
            Bundle.module.url(
                forResource: "issuelight-test-root",
                withExtension: "crt",
                subdirectory: "Fixtures"
            )
        )
        let fingerprint = try ServerCertificateFingerprint.sha256(at: unrelatedCertificate)
        let source = MonitoringSource(
            name: "Mismatched pinned server",
            providerID: Icinga2Provider.id,
            endpoint: endpoint,
            authentication: .basic(username: "issuelight-basic"),
            serverTrust: .pinnedCertificate(sha256: fingerprint)
        )
        let provider = try XCTUnwrap(ProviderRegistry.builtIn().provider(for: source.providerID))

        let result = await provider.testConnection(
            to: source,
            access: ProviderAccess(credential: .password(password))
        )

        XCTAssertEqual(result, .failed(.serverTrust))
    }

    func testPinnedLiveServerCertificateRetainsHostnameVerification() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              var endpointComponents = URLComponents(string: endpointValue),
              let password = environment["ISSUELIGHT_ICINGA_BASIC_PASSWORD"],
              let certificatePath = environment["ISSUELIGHT_LIVE_ICINGA_SERVER_CERT_PATH"] else {
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }
        endpointComponents.host = "127.0.0.1"
        let endpoint = try XCTUnwrap(endpointComponents.url)
        let fingerprint = try ServerCertificateFingerprint.sha256(
            at: URL(fileURLWithPath: certificatePath)
        )
        let source = MonitoringSource(
            name: "Pinned server with mismatched host",
            providerID: Icinga2Provider.id,
            endpoint: endpoint,
            authentication: .basic(username: "issuelight-basic"),
            serverTrust: .pinnedCertificate(sha256: fingerprint)
        )
        let provider = try XCTUnwrap(ProviderRegistry.builtIn().provider(for: source.providerID))

        let result = await provider.testConnection(
            to: source,
            access: ProviderAccess(credential: .password(password))
        )

        XCTAssertEqual(result, .failed(.serverTrust))
    }

    func testUnrelatedPrivateCAIsRejectedAsServerTrustFailure() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              let endpoint = URL(string: endpointValue),
              let password = environment["ISSUELIGHT_ICINGA_BASIC_PASSWORD"] else {
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }
        let keychain = try TemporaryTestKeychain()
        addTeardownBlock { try? keychain.delete() }
        let fileURL = try XCTUnwrap(
            Bundle.module.url(
                forResource: "issuelight-test-root",
                withExtension: "crt",
                subdirectory: "Fixtures"
            )
        )
        let certificateCatalog = KeychainServerCertificateCatalog(vault: KeychainVault(
            bundleIdentifier: "berlin.yuna.issuelight.live-core-tests.\(UUID().uuidString)",
            keychainContext: keychain.context
        ))
        let descriptor = try await certificateCatalog.importCertificate(at: fileURL)
        addTeardownBlock {
            try? await certificateCatalog.deleteCertificate(id: descriptor.id)
        }
        let resolvedCertificate = try await certificateCatalog.certificate(id: descriptor.id)
        let certificate = try XCTUnwrap(resolvedCertificate)
        let source = MonitoringSource(
            name: "Unrelated private CA",
            providerID: Icinga2Provider.id,
            endpoint: endpoint,
            authentication: .basic(username: "issuelight-basic"),
            serverTrust: .customCertificate(certificateID: descriptor.id)
        )
        let provider = try XCTUnwrap(ProviderRegistry.builtIn().provider(for: source.providerID))

        let result = await provider.testConnection(
            to: source,
            access: ProviderAccess(
                credential: .password(password),
                trustedServerCertificate: certificate
            )
        )

        XCTAssertEqual(result, .failed(.serverTrust))
    }

    func testSystemTrustRejectsLivePrivateCA() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              let endpoint = URL(string: endpointValue),
              let password = environment["ISSUELIGHT_ICINGA_BASIC_PASSWORD"] else {
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }
        let source = MonitoringSource(
            name: "Live system trust",
            providerID: Icinga2Provider.id,
            endpoint: endpoint,
            authentication: .basic(username: "issuelight-basic"),
            serverTrust: .system
        )
        let provider = try XCTUnwrap(ProviderRegistry.builtIn().provider(for: source.providerID))

        let result = await provider.testConnection(
            to: source,
            access: ProviderAccess(credential: .password(password))
        )

        XCTAssertEqual(result, .failed(.serverTrust))
    }

    func testImportedPrivateCAKeepsVerificationEnabledForLiveIcingaSnapshot() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              let endpoint = URL(string: endpointValue),
              let password = environment["ISSUELIGHT_ICINGA_BASIC_PASSWORD"],
              let certificatePath = environment["ISSUELIGHT_LIVE_ICINGA_CA_PATH"] else {
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }
        let keychain = try TemporaryTestKeychain()
        addTeardownBlock { try? keychain.delete() }
        let passwordVault = KeychainVault(keychainContext: keychain.context)
        let certificateCatalog = KeychainServerCertificateCatalog(vault: passwordVault)
        let descriptor = try await certificateCatalog.importCertificate(
            at: URL(fileURLWithPath: certificatePath)
        )
        addTeardownBlock {
            try? await certificateCatalog.deleteCertificate(id: descriptor.id)
        }
        let source = MonitoringSource(
            name: "Live private CA",
            providerID: Icinga2Provider.id,
            endpoint: endpoint,
            authentication: .basic(username: "issuelight-basic"),
            serverTrust: .customCertificate(certificateID: descriptor.id)
        )
        let passwordScope = try BasicCredentialScope(source: source)
        addTeardownBlock {
            try? await passwordVault.deletePassword(for: passwordScope)
        }
        try await passwordVault.store(password, for: passwordScope)
        let resolver = ProviderAccessResolver(
            passwordVault: passwordVault,
            identityCatalog: KeychainIdentityCatalog(accessContext: keychain.context),
            certificateCatalog: certificateCatalog
        )
        let resolution = await resolver.resolve(source: source)
        guard case .resolved(let access) = resolution else {
            return XCTFail("Expected Keychain-backed provider access")
        }
        let provider = try XCTUnwrap(ProviderRegistry.builtIn().provider(for: source.providerID))

        let connection = await provider.testConnection(to: source, access: access)
        guard connection == .connected else {
            return XCTFail("Expected private-CA connection, got \(connection)")
        }
        let result = await provider.loadSnapshot(from: source, access: access)

        guard case .loaded(let snapshot) = result else {
            return XCTFail("Expected the private-CA snapshot to load, got \(result)")
        }
        XCTAssertEqual(snapshot.sourceID, source.id)
        XCTAssertEqual(snapshot.highestAttentionSeverity, .critical)
    }

    func testLiveBasicAuthenticationLoadsHostAndServiceProblems() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              let endpoint = URL(string: endpointValue),
              let password = environment["ISSUELIGHT_ICINGA_BASIC_PASSWORD"] else {
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }
        let source = MonitoringSource(
            name: "Live Basic",
            providerID: Icinga2Provider.id,
            endpoint: endpoint,
            authentication: .basic(username: "issuelight-basic"),
            serverTrust: .disabled
        )

        let provider = try XCTUnwrap(ProviderRegistry.builtIn().provider(for: source.providerID))
        let result = await provider.loadSnapshot(
            from: source,
            access: ProviderAccess(credential: .password(password))
        )

        guard case .loaded(let snapshot) = result else {
            return XCTFail("Expected the live Icinga 2 snapshot to load, got \(result)")
        }
        XCTAssertEqual(snapshot.sourceID, source.id)
        XCTAssertEqual(snapshot.issues.count, 2)
        XCTAssertTrue(snapshot.issues.contains {
            $0.kind == .host && $0.hostName == "down-host" && $0.severity == .critical
        })
        XCTAssertTrue(snapshot.issues.contains {
            $0.kind == .service
                && $0.hostName == "down-host"
                && $0.serviceName == "cascaded-service"
                && $0.severity == .critical
        })
        XCTAssertEqual(snapshot.highestAttentionSeverity, .critical)
        snapshot.issues.forEach { assertSourceRulesForIssue($0) }
        XCTAssertTrue(snapshot.issues.allSatisfy { $0.nextCheckAt != nil })
        XCTAssertTrue(snapshot.issues.allSatisfy { $0.activity.isFlapping == false && $0.activity.isSoftState != nil })
        _ = try await assertPendingChecksFromLiveProvider(
            provider, source: source, access: ProviderAccess(credential: .password(password)),
            initialSnapshot: snapshot, host: "healthy-host", service: "pending-service"
        )
    }

    func testDisabledTrustAcceptsLiveServerWithMismatchedHostname() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              var endpointComponents = URLComponents(string: endpointValue),
              let password = environment["ISSUELIGHT_ICINGA_BASIC_PASSWORD"] else {
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }
        endpointComponents.host = "127.0.0.1"
        let source = MonitoringSource(
            name: "Live server with mismatched host",
            providerID: Icinga2Provider.id,
            endpoint: try XCTUnwrap(endpointComponents.url),
            authentication: .basic(username: "issuelight-basic"),
            serverTrust: .disabled
        )
        let provider = try XCTUnwrap(ProviderRegistry.builtIn().provider(for: source.providerID))

        let result = await provider.testConnection(
            to: source,
            access: ProviderAccess(credential: .password(password))
        )

        XCTAssertEqual(result, .connected)
    }

    func testLiveDisabledTrustSeparatesAuthenticationFromObjectPermissions() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              let endpoint = URL(string: endpointValue),
              let forbiddenPassword = environment["ISSUELIGHT_ICINGA_FORBIDDEN_PASSWORD"] else {
            throw XCTSkip("The live Icinga 2 permissions fixture is not configured")
        }
        var source = MonitoringSource(
            name: "Live permissions",
            providerID: Icinga2Provider.id,
            endpoint: endpoint,
            authentication: .basic(username: "issuelight-basic"),
            serverTrust: .disabled
        )
        let provider = try XCTUnwrap(ProviderRegistry.builtIn().provider(for: source.providerID))

        let invalidLogin = await provider.testConnection(
            to: source,
            access: ProviderAccess(credential: .password(UUID().uuidString))
        )
        XCTAssertEqual(invalidLogin, .failed(.authentication))

        source.authentication = .basic(username: "issuelight-forbidden")
        let forbiddenAccess = ProviderAccess(credential: .password(forbiddenPassword))
        let forbiddenConnection = await provider.testConnection(to: source, access: forbiddenAccess)
        let forbiddenSnapshot = await provider.loadSnapshot(from: source, access: forbiddenAccess)

        XCTAssertEqual(forbiddenConnection, .failed(.authorization))
        XCTAssertEqual(forbiddenSnapshot, .failed(.authorization))
    }

    func testLiveBasicAuthenticationRechecksARealService() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              let endpoint = URL(string: endpointValue),
              let password = environment["ISSUELIGHT_ICINGA_BASIC_PASSWORD"] else {
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }
        let source = MonitoringSource(
            name: "Live action",
            providerID: Icinga2Provider.id,
            endpoint: endpoint,
            authentication: .basic(username: "issuelight-basic"),
            serverTrust: .disabled
        )
        let provider = try XCTUnwrap(ProviderRegistry.builtIn().provider(for: source.providerID))
        let access = ProviderAccess(credential: .password(password))
        let snapshotResult = await provider.loadSnapshot(from: source, access: access)
        guard case .loaded(let snapshot) = snapshotResult,
              let service = snapshot.issues.first(where: { $0.serviceName == "cascaded-service" }) else {
            return XCTFail("Expected the live service fixture")
        }

        let result = await provider.perform(.recheck, on: service, from: source, access: access)

        XCTAssertEqual(result, .completed)
    }

    func testLiveRulesHideAcknowledgedHostsAndTwoKindsOfServiceDowntime() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["ISSUELIGHT_LIVE_ICINGA_URL"].flatMap(URL.init(string:)),
              url.host == "localhost",
              let password = env["ISSUELIGHT_ICINGA_BASIC_PASSWORD"] else {
            throw XCTSkip("Requires the local Icinga 2 lab")
        }
        var source = MonitoringSource(
            name: "Live source filters",
            providerID: Icinga2Provider.id,
            endpoint: url,
            authentication: .basic(username: "issuelight-basic"),
            serverTrust: .disabled
        )
        var pendingChecks = SourceIssueFilter()
        pendingChecks.showPendingChecks = true
        source.issueFilter = pendingChecks
        let provider = Icinga2Provider()
        let access = ProviderAccess(credential: .password(password))
        guard case .loaded(let original) = await provider.loadSnapshot(from: source, access: access) else {
            return XCTFail("Expected a live snapshot")
        }
        let host = try XCTUnwrap(original.issues.first { $0.kind == .host && $0.hostName == "down-host" })
        let service = try XCTUnwrap(original.issues.first { $0.serviceName == "cascaded-service" })
        let healthyHost = MonitoringIssue(
            sourceID: source.id, nativeID: "healthy-host", kind: .host, hostName: "healthy-host",
            serviceName: nil, displayName: "healthy-host", severity: .critical, summary: "",
            isAcknowledged: false, isInDowntime: false
        )
        let session = try ProviderHTTPSession(
            source: source,
            authentication: .basic(username: "issuelight-basic", password: password),
            trustedServerCertificate: nil,
            configuration: .ephemeral
        )
        addTeardownBlock {
            defer { session.close() }
            for (action, type, filter) in [
                ("remove-acknowledgement", "Host", #"host.name=="down-host""#),
                ("remove-downtime", "Service", #"host.name=="down-host" && service.name=="cascaded-service""#),
                ("remove-downtime", "Host", #"host.name=="healthy-host""#),
            ] {
                var request = URLRequest(url: url.appendingPathComponent("v1/actions/\(action)"))
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: ["type": type, "filter": filter])
                _ = try await session.data(for: request)
            }
        }
        let ack = await provider.perform(.acknowledge(author: "test", comment: "Source filters"),
                                         on: host, from: source, access: access)
        let now = Date()
        let schedule = MonitoringAction.scheduleDowntime(
            author: "test", comment: "Source filters",
            start: now.addingTimeInterval(-1), end: now.addingTimeInterval(120)
        )
        let serviceDowntime = await provider.perform(schedule, on: service, from: source, access: access)
        let hostDowntime = await provider.perform(schedule, on: healthyHost, from: source, access: access)
        XCTAssertEqual(ack, .completed)
        XCTAssertEqual(serviceDowntime, .completed)
        XCTAssertEqual(hostDowntime, .completed)

        for _ in 0..<20 {
            if case .loaded(let snapshot) = await provider.loadSnapshot(from: source, access: access),
               let acknowledged = snapshot.issues.first(where: { $0.id == host.id && $0.isAcknowledged }),
               let inDowntime = snapshot.issues.first(where: { $0.id == service.id && $0.isInDowntime }),
               let inherited = snapshot.issues.first(where: { $0.serviceName == "pending-service" && $0.activity.hostIsInDowntime == true }) {
                assertSourceRulesForIssue(acknowledged)
                assertSourceRulesForIssue(inDowntime)
                XCTAssertFalse(inherited.isInDowntime)
                XCTAssertFalse(snapshot.issues.contains { $0.kind == .host && $0.hostName == "healthy-host" })
                var filter = SourceIssueFilter()
                filter.hideServicesOfHostsInDowntime = true
                XCTAssertTrue(filter.excludes(inherited))
                XCTAssertFalse(filter.excludes(inDowntime))
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("Expected acknowledgement, service downtime, and host downtime in the live snapshot")
    }

    func testImportedKeychainIdentityConnectsToLiveIcingaAPI() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              let endpoint = URL(string: endpointValue),
              let identityPath = environment["ISSUELIGHT_LIVE_ICINGA_PKCS12_PATH"],
              let identityPassword = environment["ISSUELIGHT_ICINGA_PKCS12_PASSWORD"],
              let certificatePath = environment["ISSUELIGHT_LIVE_ICINGA_CA_PATH"] else {
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }
        let keychain = try TemporaryTestKeychain()
        addTeardownBlock { try? keychain.delete() }

        let catalog = KeychainIdentityCatalog(accessContext: keychain.context)
        let descriptor = try await catalog.importPKCS12(
            at: URL(fileURLWithPath: identityPath),
            password: identityPassword
        )
        let resolvedIdentity = try await catalog.identity(id: descriptor.id)
        let identity = try XCTUnwrap(resolvedIdentity)
        let certificateCatalog = KeychainServerCertificateCatalog(vault: KeychainVault(
            bundleIdentifier: "berlin.yuna.issuelight.live-core-tests.\(UUID().uuidString)",
            keychainContext: keychain.context
        ))
        let certificateDescriptor = try await certificateCatalog.importCertificate(
            at: URL(fileURLWithPath: certificatePath)
        )
        addTeardownBlock {
            try? await certificateCatalog.deleteCertificate(id: certificateDescriptor.id)
        }
        let resolvedServerCertificate = try await certificateCatalog.certificate(
            id: certificateDescriptor.id
        )
        let serverCertificate = try XCTUnwrap(resolvedServerCertificate)
        let source = MonitoringSource(
            name: "Live mTLS",
            providerID: Icinga2Provider.id,
            endpoint: endpoint,
            authentication: .clientCertificate(identityID: descriptor.id),
            serverTrust: .customCertificate(certificateID: certificateDescriptor.id)
        )

        let provider = try XCTUnwrap(ProviderRegistry.builtIn().provider(for: source.providerID))
        let result = await provider.testConnection(
            to: source,
            access: ProviderAccess(
                credential: .clientIdentity(identity),
                trustedServerCertificate: serverCertificate
            )
        )

        XCTAssertEqual(result, .connected)
    }

    func testLockedClientPrivateKeyReportsApprovalRequiredAgainstLiveIcingaAPI() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              let endpoint = URL(string: endpointValue),
              let identityPath = environment["ISSUELIGHT_LIVE_ICINGA_PKCS12_PATH"],
              let identityPassword = environment["ISSUELIGHT_ICINGA_PKCS12_PASSWORD"] else {
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }

        let catalog = KeychainIdentityCatalog(accessContext: testKeychain.context)
        let descriptor = try await catalog.importPKCS12(
            at: URL(fileURLWithPath: identityPath), password: identityPassword
        )
        let resolvedIdentity = try await catalog.identity(id: descriptor.id, interaction: .allow)
        let identity = try XCTUnwrap(resolvedIdentity)
        guard SecKeychainLock(testKeychain.reference) == errSecSuccess else {
            return XCTFail("Could not lock the disposable test Keychain")
        }

        var interactionAllowed: DarwinBoolean = true
        guard SecKeychainGetUserInteractionAllowed(&interactionAllowed) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
            return XCTFail("Could not disable Keychain prompts for this test process")
        }
        defer { XCTAssertEqual(SecKeychainSetUserInteractionAllowed(interactionAllowed.boolValue), errSecSuccess) }

        let source = MonitoringSource(
            name: "Live mTLS with a locked key",
            providerID: Icinga2Provider.id,
            endpoint: endpoint,
            authentication: .clientCertificate(identityID: descriptor.id),
            serverTrust: .disabled
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 6
        let result = await Icinga2ConnectionTester(configuration: configuration).test(source, clientIdentity: identity)

        XCTAssertEqual(result, .failed(.clientPrivateKeyApprovalRequired))
    }

    func testUnregisteredClientIdentityIsRejectedByLiveIcingaAPI() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              let endpoint = URL(string: endpointValue),
              let identityPath = environment["ISSUELIGHT_LIVE_ICINGA_REJECTED_PKCS12_PATH"],
              let identityPassword = environment["ISSUELIGHT_ICINGA_PKCS12_PASSWORD"],
              let certificatePath = environment["ISSUELIGHT_LIVE_ICINGA_CA_PATH"] else {
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }
        let keychain = try TemporaryTestKeychain()
        addTeardownBlock { try? keychain.delete() }

        let catalog = KeychainIdentityCatalog(accessContext: keychain.context)
        let descriptor = try await catalog.importPKCS12(
            at: URL(fileURLWithPath: identityPath),
            password: identityPassword
        )
        let resolvedIdentity = try await catalog.identity(id: descriptor.id)
        let identity = try XCTUnwrap(resolvedIdentity)
        let certificateCatalog = KeychainServerCertificateCatalog(vault: KeychainVault(
            bundleIdentifier: "berlin.yuna.issuelight.live-core-tests.\(UUID().uuidString)",
            keychainContext: keychain.context
        ))
        let certificateDescriptor = try await certificateCatalog.importCertificate(
            at: URL(fileURLWithPath: certificatePath)
        )
        addTeardownBlock {
            try? await certificateCatalog.deleteCertificate(id: certificateDescriptor.id)
        }
        let resolvedServerCertificate = try await certificateCatalog.certificate(
            id: certificateDescriptor.id
        )
        let serverCertificate = try XCTUnwrap(resolvedServerCertificate)
        let source = MonitoringSource(
            name: "Rejected live mTLS",
            providerID: Icinga2Provider.id,
            endpoint: endpoint,
            authentication: .clientCertificate(identityID: descriptor.id),
            serverTrust: .customCertificate(certificateID: certificateDescriptor.id)
        )

        let provider = try XCTUnwrap(ProviderRegistry.builtIn().provider(for: source.providerID))
        let result = await provider.testConnection(
            to: source,
            access: ProviderAccess(
                credential: .clientIdentity(identity),
                trustedServerCertificate: serverCertificate
            )
        )

        XCTAssertEqual(result, .failed(.authentication))
    }
}
