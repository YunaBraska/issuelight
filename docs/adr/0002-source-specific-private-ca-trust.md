# ADR 0002: Private CA Trust Is Source-Specific

Status: Accepted.

Date: 2026-11-10.

## Context

Private Icinga installations commonly use an internal certificate authority.
Disabling TLS verification makes such a source work, but removes identity,
hostname, chain, and validity protection. Adding the CA to macOS system trust
would affect unrelated applications and exceed IssueLight's authority.

## Decision

IssueLight imports one PEM or DER public CA certificate into its app vault in
macOS Keychain. A source stores the certificate's SHA-256 fingerprint. The host
resolves that fingerprint before crossing the provider boundary.

The Icinga adapter applies the certificate as an additional anchor only to the
current source's `SecTrust` object. It sets Apple's SSL server policy with the
configured hostname, keeps system anchors available, evaluates the resulting
trust, and rejects failure as a TLS error. IssueLight never changes macOS trust
settings.

Changing the source authority resets custom trust to system trust. Certificates
are deduplicated by fingerprint within each app vault. Load, save, and removal
prune certificates once their final source reference is gone. Exact leaf
pinning is a separate trust mode owned by ADR 0004.

## Consequences

- Private-CA systems work without disabling verification.
- Hostname, validity, key-usage, and chain checks remain owned by Apple's trust
  engine.
- The provider port receives resolved public trust material and stays free of
  Keychain lookup behavior.
- Cleanup can affect only the current app vault.
