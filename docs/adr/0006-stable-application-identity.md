# 0006: Use one stable application identity before public release

Status: Accepted

Date: 2026-11-13

## Context

IssueLight uses its bundle identifier for macOS application identity, the
Application Support directory, Keychain ownership metadata, release-package
validation, and permission-sensitive installed-app tests. Changing it after a
public release would split local state and could invalidate Keychain and macOS
permission attribution.

## Decision

The stable IssueLight bundle identifier is `berlin.yuna.issuelight`. Each app
bundle identifier selects one Keychain vault for credentials and imported
server CAs. Credentials still match the source, endpoint, and account.

Test bundles and isolated test ownership scopes append a descriptive suffix to
that identifier. Release packaging must reject any other application bundle
identifier. Permission-sensitive local tests must keep this application
identity and use a stable signing identity.

The vault supersedes per-source Keychain items. Existing sources retain their
configuration. On first use of the vault, re-enter passwords and API keys and
re-import any custom server CAs. Earlier Keychain items stay available for
manual review.

## Consequences

- App metadata, local storage, Keychain ownership, tests, privacy documentation,
  SBOM generation, and release validation share one source identity.
- A future identity change requires an explicit migration and release decision.
- The repository name remains lowercase `issuelight`; the product name remains
  `IssueLight`.
