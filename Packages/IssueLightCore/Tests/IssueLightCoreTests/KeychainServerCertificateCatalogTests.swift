import Security
import XCTest
@testable import IssueLightCore

final class KeychainServerCertificateCatalogTests: XCTestCase {
    private var testKeychain: TemporaryTestKeychain!

    override func setUpWithError() throws {
        testKeychain = try TemporaryTestKeychain()
    }

    override func tearDownWithError() throws {
        try testKeychain.delete()
        testKeychain = nil
    }

    func testCertificateImportUsesStableFingerprintAndCleansUpAfterLastReference() async throws {
        let fileURL = try XCTUnwrap(
            Bundle.module.url(
                forResource: "issuelight-test-root",
                withExtension: "crt",
                subdirectory: "Fixtures"
            )
        )
        let catalog = certificateCatalog()
        let descriptor = try await catalog.importCertificate(at: fileURL)
        addTeardownBlock {
            try? await catalog.deleteCertificate(id: descriptor.id)
        }

        let repeatedDescriptor = try await catalog.importCertificate(at: fileURL)
        let certificate = try await catalog.certificate(id: descriptor.id)
        let resolvedDescriptor = try await catalog.descriptor(id: descriptor.id)

        XCTAssertEqual(repeatedDescriptor, descriptor)
        XCTAssertEqual(resolvedDescriptor, descriptor)
        XCTAssertEqual(descriptor.displayName, "IssueLight Test Root CA")
        XCTAssertEqual(descriptor.sha256Fingerprint.split(separator: ":").count, 32)
        XCTAssertNotNil(certificate)

        let referencedCleanup = try await catalog.deleteUnreferencedManagedCertificates(
            referencedCertificateIDs: [descriptor.id]
        )
        XCTAssertEqual(referencedCleanup, [])
        let referencedCertificate = try await catalog.certificate(id: descriptor.id)
        XCTAssertNotNil(referencedCertificate)

        let cleanupResult = try await catalog.deleteUnreferencedManagedCertificates(
            referencedCertificateIDs: []
        )
        XCTAssertEqual(cleanupResult, [descriptor.id])
        let removedCertificate = try await catalog.certificate(id: descriptor.id)
        XCTAssertNil(removedCertificate)
        let removedDescriptor = try await catalog.descriptor(id: descriptor.id)
        XCTAssertNil(removedDescriptor)
    }

    func testVaultCleanupLeavesExternalKeychainCertificateUntouched() async throws {
        let fileURL = try XCTUnwrap(
            Bundle.module.url(forResource: "issuelight-test-root", withExtension: "crt", subdirectory: "Fixtures")
        )
        let certificate = try ServerCertificateFingerprint.certificate(at: fileURL)
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate,
        ]
        let addQuery = testKeychain.context.adding(attributes)
        XCTAssertEqual(SecItemAdd(addQuery as CFDictionary, nil), errSecSuccess)

        let catalog = certificateCatalog()
        let imported = try await catalog.importCertificate(at: fileURL)
        let removed = try await catalog.deleteUnreferencedManagedCertificates(referencedCertificateIDs: [])
        let matchingQuery = testKeychain.context.matching(attributes)
        XCTAssertEqual(removed, [imported.id])
        XCTAssertEqual(SecItemCopyMatching(matchingQuery as CFDictionary, nil), errSecSuccess)
    }

    func testAppProfilesKeepIndependentCopiesOfTheSameCA() async throws {
        let fileURL = try XCTUnwrap(
            Bundle.module.url(forResource: "issuelight-test-root", withExtension: "crt", subdirectory: "Fixtures")
        )
        let ownerCatalog = certificateCatalog(scope: "owner")
        let otherCatalog = certificateCatalog(scope: "other")
        let descriptor = try await ownerCatalog.importCertificate(at: fileURL)

        let missingBeforeImport = try await otherCatalog.certificate(id: descriptor.id)
        XCTAssertNil(missingBeforeImport)
        let duplicateDescriptor = try await otherCatalog.importCertificate(at: fileURL)
        XCTAssertEqual(duplicateDescriptor, descriptor)

        let removed = try await otherCatalog.deleteUnreferencedManagedCertificates(referencedCertificateIDs: [])
        XCTAssertEqual(removed, [descriptor.id])
        let retainedCertificate = try await ownerCatalog.certificate(id: descriptor.id)
        XCTAssertNotNil(retainedCertificate)
    }

    func testInvalidFingerprintAndMalformedCertificateAreRejected() async throws {
        let catalog = certificateCatalog()
        do {
            _ = try await catalog.certificate(id: "not base64")
            XCTFail("Expected invalid reference rejection")
        } catch {
            XCTAssertEqual(
                error as? KeychainServerCertificateCatalogError,
                .invalidCertificateID
            )
        }

        do {
            try await catalog.deleteCertificate(id: "not base64")
            XCTFail("Expected invalid delete reference rejection")
        } catch {
            XCTAssertEqual(
                error as? KeychainServerCertificateCatalogError,
                .invalidCertificateID
            )
        }

        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("IssueLightMalformedCertificate-\(UUID().uuidString).crt")
        try Data("not a certificate".utf8).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        do {
            _ = try await catalog.importCertificate(at: fileURL)
            XCTFail("Expected malformed certificate rejection")
        } catch {
            XCTAssertEqual(
                error as? KeychainServerCertificateCatalogError,
                .invalidCertificate
            )
        }
    }

    func testCertificateBundleWithMultipleCertificatesIsRejected() async throws {
        let fixtureURL = try XCTUnwrap(
            Bundle.module.url(
                forResource: "issuelight-test-root",
                withExtension: "crt",
                subdirectory: "Fixtures"
            )
        )
        let certificateData = try Data(contentsOf: fixtureURL)
        var certificateBundle = certificateData
        certificateBundle.append(certificateData)
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("IssueLightCertificateBundle-\(UUID().uuidString).crt")
        try certificateBundle.write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        do {
            _ = try await certificateCatalog().importCertificate(at: fileURL)
            XCTFail("Expected a multi-certificate bundle rejection")
        } catch {
            XCTAssertEqual(
                error as? KeychainServerCertificateCatalogError,
                .multipleCertificatesNotSupported
            )
        }
    }

    func testOversizedCertificateFileIsRejectedBeforeParsing() async throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("IssueLightOversizedCertificate-\(UUID().uuidString).crt")
        try Data(repeating: 0, count: 1_048_577).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let catalog = certificateCatalog()

        do {
            _ = try await catalog.importCertificate(at: fileURL)
            XCTFail("Expected oversized certificate rejection")
        } catch {
            XCTAssertEqual(
                error as? KeychainServerCertificateCatalogError,
                .certificateFileTooLarge
            )
        }
    }

    private func certificateCatalog(scope: String = UUID().uuidString) -> KeychainServerCertificateCatalog {
        KeychainServerCertificateCatalog(vault: KeychainVault(
            bundleIdentifier: "berlin.yuna.issuelight.catalog-tests.\(scope)",
            keychainContext: testKeychain.context
        ))
    }
}
