import Foundation
import Security

public struct ServerCertificateDescriptor: Equatable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let sha256Fingerprint: String

    public init(id: String, displayName: String, sha256Fingerprint: String) {
        self.id = id
        self.displayName = displayName
        self.sha256Fingerprint = sha256Fingerprint
    }
}

public enum KeychainServerCertificateCatalogError: Error, Equatable {
    case certificateFileTooLarge
    case invalidCertificate
    case invalidCertificateID
    case multipleCertificatesNotSupported
}

public struct KeychainServerCertificateCatalog: Sendable {
    private let vault: KeychainVault

    public init(vault: KeychainVault) {
        self.vault = vault
    }

    public func importCertificate(at fileURL: URL) async throws -> ServerCertificateDescriptor {
        let certificate: SecCertificate
        do {
            certificate = try ServerCertificateFingerprint.certificate(at: fileURL)
        } catch ServerCertificateFingerprintError.certificateFileTooLarge {
            throw KeychainServerCertificateCatalogError.certificateFileTooLarge
        } catch ServerCertificateFingerprintError.multipleCertificatesNotSupported {
            throw KeychainServerCertificateCatalogError.multipleCertificatesNotSupported
        } catch {
            throw KeychainServerCertificateCatalogError.invalidCertificate
        }

        let descriptor = Self.descriptor(for: certificate)
        try await vault.storeServerCertificate(SecCertificateCopyData(certificate) as Data, id: descriptor.id)
        return descriptor
    }

    public func certificate(id: String) async throws -> SecCertificate? {
        guard ServerCertificateFingerprint.normalizedSHA256(id) == id else {
            throw KeychainServerCertificateCatalogError.invalidCertificateID
        }
        guard let data = try await vault.serverCertificate(id: id) else {
            return nil
        }
        guard let certificate = SecCertificateCreateWithData(nil, data as CFData),
              ServerCertificateFingerprint.sha256(of: certificate) == id else {
            throw KeychainServerCertificateCatalogError.invalidCertificate
        }
        return certificate
    }

    public func descriptor(id: String) async throws -> ServerCertificateDescriptor? {
        try await certificate(id: id).map(Self.descriptor)
    }

    public func deleteCertificate(id: String) async throws {
        guard ServerCertificateFingerprint.normalizedSHA256(id) == id else {
            throw KeychainServerCertificateCatalogError.invalidCertificateID
        }
        try await vault.deleteServerCertificate(id: id)
    }

    public func deleteUnreferencedManagedCertificates(
        referencedCertificateIDs: Set<String>
    ) async throws -> Set<String> {
        try await vault.retainServerCertificates(referencedCertificateIDs)
    }

    private static func descriptor(for certificate: SecCertificate) -> ServerCertificateDescriptor {
        let fingerprint = ServerCertificateFingerprint.sha256(of: certificate)
        return ServerCertificateDescriptor(
            id: fingerprint,
            displayName: SecCertificateCopySubjectSummary(certificate) as String? ?? "Unnamed CA",
            sha256Fingerprint: fingerprint
        )
    }
}
