# ADR 0009: Use quiet source-scoped notifications

Status: Accepted

IssueLight uses one silent notification per source. The first successful
snapshot establishes a baseline. A new problem or severity escalation can
replace that source’s notification. Incident recovery, source or policy
disablement, source removal, and app restart clear stale alerts.

Sources default to all actionable states. An explicit source policy is saved
across launches. Delivery requires the General switch and macOS permission.

The banner shows the host, state, service, source, and monitoring output for
the highest-severity changed issue. macOS controls preview visibility. Clicking
the banner uses the same direct-first web routing and automatic SSH fallback as
the panel. Navigation targets are kept in memory for the current session.
