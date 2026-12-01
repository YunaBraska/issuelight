import Security
import XCTest
@testable import IssueLightCore

final class KeychainVaultTests: XCTestCase {
    private var testKeychain: TemporaryTestKeychain!

    override func setUpWithError() throws {
        testKeychain = try TemporaryTestKeychain()
    }

    override func tearDownWithError() throws {
        try testKeychain.delete()
        testKeychain = nil
    }

    func testPasswordsInTheSameVaultRemainIndependent() async throws {
        let firstSource = source(id: UUID(), account: "operator")
        let secondSource = source(id: UUID(), account: "operator")
        let firstScope = try BasicCredentialScope(source: firstSource)
        let secondScope = try BasicCredentialScope(source: secondSource)
        let vault = KeychainVault(keychainContext: testKeychain.context)

        try await vault.deletePassword(for: firstScope)
        try await vault.deletePassword(for: secondScope)
        addTeardownBlock {
            try? await vault.deletePassword(for: firstScope)
            try? await vault.deletePassword(for: secondScope)
        }

        try await vault.store("first-secret", for: firstScope)
        try await vault.store("second-secret", for: secondScope)

        let containsFirstPassword = try await vault.containsPassword(for: firstScope)
        let containsSecondPassword = try await vault.containsPassword(for: secondScope)
        XCTAssertTrue(containsFirstPassword)
        XCTAssertTrue(containsSecondPassword)

        let firstPassword = try await vault.password(for: firstScope)
        let secondPassword = try await vault.password(for: secondScope)
        XCTAssertEqual(firstPassword, "first-secret")
        XCTAssertEqual(secondPassword, "second-secret")

        try await vault.store("updated-secret", for: firstScope)
        let updatedPassword = try await vault.password(for: firstScope)
        XCTAssertEqual(updatedPassword, "updated-secret")

        try await vault.deletePassword(for: firstScope)
        let containsDeletedPassword = try await vault.containsPassword(for: firstScope)
        XCTAssertFalse(containsDeletedPassword)
        let deletedPassword = try await vault.password(for: firstScope)
        XCTAssertNil(deletedPassword)
        let retainedPassword = try await vault.password(for: secondScope)
        XCTAssertEqual(retainedPassword, "second-secret")

        try await vault.deletePassword(for: secondScope)
    }

    func testPasswordsAPIKeysAndServerCAsShareOneKeychainItem() async throws {
        let sourceID = UUID()
        let basicSource = source(id: sourceID, account: "operator")
        let apiKeySource = MonitoringSource(
            id: sourceID,
            name: "Thruk",
            providerID: ThrukProvider.id,
            endpoint: URL(string: "https://keychain-test.invalid/thruk/r/v1")!,
            authentication: .apiKey(username: "automation")
        )
        let basicScope = try BasicCredentialScope(source: basicSource)
        let apiKeyScope = try APIKeyCredentialScope(source: apiKeySource)
        let vault = KeychainVault(keychainContext: testKeychain.context)
        addTeardownBlock {
            try? await vault.deletePassword(for: basicScope)
            try? await vault.deleteAPIKey(for: apiKeyScope)
        }

        try await vault.store("basic-secret", for: basicScope)
        try await vault.store("api-key-secret", for: apiKeyScope)

        let catalog = KeychainServerCertificateCatalog(vault: vault)
        let certificateFile = try XCTUnwrap(
            Bundle.module.url(forResource: "issuelight-test-root", withExtension: "crt", subdirectory: "Fixtures")
        )
        let certificate = try await catalog.importCertificate(at: certificateFile)
        let reopenedVault = KeychainVault(keychainContext: testKeychain.context)
        let reopenedCatalog = KeychainServerCertificateCatalog(vault: reopenedVault)
        let reopenedCertificate = try await reopenedCatalog.descriptor(id: certificate.id)
        XCTAssertEqual(reopenedCertificate, certificate)
        assertOnlyOneKeychainItem()

        let storedPassword = try await vault.password(for: basicScope)
        let storedAPIKey = try await vault.apiKey(for: apiKeyScope)
        let containsAPIKey = try await vault.containsAPIKey(for: apiKeyScope)
        XCTAssertEqual(storedPassword, "basic-secret")
        XCTAssertEqual(storedAPIKey, "api-key-secret")
        XCTAssertTrue(containsAPIKey)

        try await vault.deleteAPIKey(for: apiKeyScope)
        let deletedAPIKey = try await vault.apiKey(for: apiKeyScope)
        let retainedPassword = try await vault.password(for: basicScope)
        XCTAssertNil(deletedAPIKey)
        XCTAssertEqual(retainedPassword, "basic-secret")

        try await reopenedCatalog.deleteCertificate(id: certificate.id)
        try await vault.deletePassword(for: basicScope)
        assertOnlyOneKeychainItem()
    }

    private func assertOnlyOneKeychainItem(
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let query = testKeychain.context.matching([
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ])
        var result: CFTypeRef?
        var genericPasswordQuery = query
        genericPasswordQuery[kSecClass as String] = kSecClassGenericPassword
        XCTAssertEqual(
            SecItemCopyMatching(genericPasswordQuery as CFDictionary, &result),
            errSecSuccess,
            file: file,
            line: line
        )
        XCTAssertEqual((result as? [[String: Any]])?.count, 1, file: file, line: line)

        for itemClass in [kSecClassInternetPassword, kSecClassCertificate] {
            var otherItemQuery = query
            otherItemQuery[kSecClass as String] = itemClass
            XCTAssertEqual(
                SecItemCopyMatching(otherItemQuery as CFDictionary, nil),
                errSecItemNotFound,
                file: file,
                line: line
            )
        }
    }

    func testEarlierSourcePasswordIsIgnoredWithoutAccessingItsProtectedItem() async throws {
        let scope = try BasicCredentialScope(source: source(id: UUID(), account: "earlier-entry"))
        try addSecurityItem([
            "add-internet-password",
            "-a", scope.account,
            "-s", scope.server,
            "-P", String(scope.port),
            "-r", "htps",
            "-t", "http",
            "-p", "/issuelight/sources/\(scope.sourceID.uuidString.lowercased())",
            "-l", "IssueLight Basic credential \(scope.sourceID.uuidString.lowercased())",
        ])
        let vault = KeychainVault(keychainContext: testKeychain.context)

        let before = try await vault.password(for: scope)
        XCTAssertNil(before)
        try await vault.store("new-vault-entry", for: scope)
        let after = try await vault.password(for: scope)
        XCTAssertEqual(after, "new-vault-entry")
    }

    func testProtectedVaultReportsAccessDeniedWithoutPrompt() async throws {
        let appID = "test.issuelight.protected-vault"
        try addSecurityItem(["add-generic-password", "-s", appID, "-a", "vault", "-l", "IssueLight Vault"])
        let vault = KeychainVault(bundleIdentifier: appID, keychainContext: testKeychain.context)
        let scope = try BasicCredentialScope(source: source(id: UUID(), account: "review-build"))
        var previousInteraction: DarwinBoolean = true
        XCTAssertEqual(SecKeychainGetUserInteractionAllowed(&previousInteraction), errSecSuccess)

        do {
            _ = try await vault.containsPassword(for: scope)
            XCTFail("Expected the locked vault to fail without prompting")
        } catch {
            XCTAssertEqual(error as? KeychainVaultError, .interactionNotAllowed)
        }

        var currentInteraction: DarwinBoolean = true
        XCTAssertEqual(SecKeychainGetUserInteractionAllowed(&currentInteraction), errSecSuccess)
        XCTAssertEqual(currentInteraction.boolValue, previousInteraction.boolValue)
    }

    func testCorruptVaultIsNeverReplacedWhenSaving() async throws {
        let appID = "test.issuelight.corrupt-vault"
        let query = testKeychain.context.adding([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: appID,
            kSecAttrAccount as String: "vault",
            kSecAttrLabel as String: "IssueLight Vault",
            kSecValueData as String: Data("not a property list".utf8),
        ])
        XCTAssertEqual(SecItemAdd(query as CFDictionary, nil), errSecSuccess)

        let vault = KeychainVault(bundleIdentifier: appID, keychainContext: testKeychain.context)
        let scope = try BasicCredentialScope(source: source(id: UUID(), account: "operator"))
        for _ in 0..<2 {
            do {
                try await vault.store("new-password", for: scope)
                XCTFail("An invalid vault must never be treated as empty")
            } catch {
                XCTAssertEqual(error as? KeychainVaultError, .invalidStoredVault)
            }
        }
        assertOnlyOneKeychainItem()
    }

    func testConcurrentWritesFromSeparateInstancesKeepBothSources() async throws {
        let first = try BasicCredentialScope(source: source(id: UUID(), account: "operator"))
        let second = try BasicCredentialScope(source: source(id: UUID(), account: "operator"))
        let firstVault = KeychainVault(keychainContext: testKeychain.context)
        let secondVault = KeychainVault(keychainContext: testKeychain.context)

        async let firstSave: Void = firstVault.store("first-password", for: first)
        async let secondSave: Void = secondVault.store("second-password", for: second)
        _ = try await (firstSave, secondSave)

        let firstPassword = try await secondVault.password(for: first)
        let secondPassword = try await firstVault.password(for: second)
        XCTAssertEqual(firstPassword, "first-password")
        XCTAssertEqual(secondPassword, "second-password")
        assertOnlyOneKeychainItem()
    }

    func testChangedEndpointOrAccountCannotReadPreviousPassword() async throws {
        let original = source(id: UUID(), account: "operator")
        let scope = try BasicCredentialScope(source: original)
        let vault = KeychainVault(keychainContext: testKeychain.context)
        try await vault.store("endpoint-scoped-password", for: scope)

        for endpoint in [
            "http://keychain-test.invalid:5665/v1",
            "https://keychain-test.invalid:5666/v1",
            "https://another-host.invalid:5665/v1",
        ] {
            var changed = original
            changed.endpoint = try XCTUnwrap(URL(string: endpoint))
            let password = try await vault.password(for: BasicCredentialScope(source: changed))
            XCTAssertNil(password, endpoint)
        }
        var changed = original
        changed.authentication = .basic(username: "another-user")
        let changedAccountPassword = try await vault.password(for: BasicCredentialScope(source: changed))
        XCTAssertNil(changedAccountPassword)
    }

    private func addSecurityItem(_ arguments: [String]) throws {
        let add = Process()
        add.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        add.arguments = arguments + [
            "-w", "fixture-password",
            "-T", "/usr/bin/security",
            testKeychain.fileURL.path,
        ]
        add.standardOutput = FileHandle.nullDevice
        add.standardError = FileHandle.nullDevice
        try add.run()
        add.waitUntilExit()
        XCTAssertEqual(add.terminationStatus, 0)
    }

    func testCredentialScopeRequiresBasicAuthentication() {
        let source = MonitoringSource(
            name: "mTLS",
            providerID: Icinga2Provider.id,
            endpoint: URL(string: "https://keychain-test.invalid:5665/v1")!,
            authentication: .clientCertificate(identityID: "identity")
        )

        XCTAssertThrowsError(try BasicCredentialScope(source: source)) { error in
            XCTAssertEqual(error as? CredentialScopeError, .basicAuthenticationRequired)
        }
    }

    func testAPIKeyScopeRequiresAPIKeyAuthentication() {
        let source = MonitoringSource(
            name: "Basic",
            providerID: ThrukProvider.id,
            endpoint: URL(string: "https://keychain-test.invalid/thruk/r/v1")!,
            authentication: .basic(username: "operator")
        )

        XCTAssertThrowsError(try APIKeyCredentialScope(source: source)) { error in
            XCTAssertEqual(error as? CredentialScopeError, .apiKeyAuthenticationRequired)
        }
    }

    func testCredentialScopesRejectEndpointsWithoutAHost() {
        let sourceID = UUID()
        let basicSource = MonitoringSource(
            id: sourceID,
            name: "Invalid basic endpoint",
            providerID: Icinga2Provider.id,
            endpoint: URL(fileURLWithPath: "/tmp/icinga"),
            authentication: .basic(username: "operator")
        )
        let apiKeySource = MonitoringSource(
            id: sourceID,
            name: "Invalid API endpoint",
            providerID: ThrukProvider.id,
            endpoint: URL(fileURLWithPath: "/tmp/thruk"),
            authentication: .apiKey(username: "automation")
        )

        XCTAssertThrowsError(try BasicCredentialScope(source: basicSource)) { error in
            XCTAssertEqual(error as? CredentialScopeError, .invalidEndpoint)
        }
        XCTAssertThrowsError(try APIKeyCredentialScope(source: apiKeySource)) { error in
            XCTAssertEqual(error as? CredentialScopeError, .invalidEndpoint)
        }
    }

    private func source(id: UUID, account: String) -> MonitoringSource {
        MonitoringSource(
            id: id,
            name: "Keychain Test",
            providerID: Icinga2Provider.id,
            endpoint: URL(string: "https://keychain-test.invalid:5665/v1")!,
            authentication: .basic(username: account)
        )
    }
}
