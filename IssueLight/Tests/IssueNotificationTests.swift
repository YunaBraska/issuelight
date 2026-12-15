import IssueLightCore
import XCTest

@MainActor
final class IssueNotificationTests: XCTestCase {
    func testFirstSnapshotEstablishesBaselineWithoutInterrupting() {
        var planner = IssueNotificationPlanner()
        let source = sourceID()
        let first = issue(sourceID: source, id: "disk", severity: .critical)

        let plan = planner.update(
            sourceID: source,
            actionableIssues: [first],
            policy: .criticalOnly
        )

        XCTAssertNil(plan.summary)
        XCTAssertFalse(plan.removesDeliveredSummary)
    }

    func testNewEligibleIssueCreatesOneStableSourceSummaryWithoutRepeating() throws {
        var planner = IssueNotificationPlanner()
        let source = sourceID()
        _ = planner.update(sourceID: source, actionableIssues: [], policy: .warningAndCritical)
        let warning = issue(sourceID: source, id: "disk", severity: .warning)
        let critical = issue(sourceID: source, id: "database", severity: .critical)

        let changed = planner.update(
            sourceID: source,
            actionableIssues: [warning, critical],
            policy: .warningAndCritical
        )
        let unchanged = planner.update(
            sourceID: source,
            actionableIssues: [warning, critical],
            policy: .warningAndCritical
        )

        let summary = try XCTUnwrap(changed.summary)
        XCTAssertEqual(summary.identifier, "issuelight.source.\(source.uuidString.lowercased())")
        XCTAssertEqual(summary.issueCount, 2)
        XCTAssertEqual(summary.issueForNavigation.severity, .critical)
        XCTAssertEqual(summary.issueForNavigation, critical)
        XCTAssertNil(unchanged.summary)
        XCTAssertFalse(unchanged.removesDeliveredSummary)
    }

    func testThresholdCrossingNotifiesButExistingEligibleIssueDoesNotRepeat() {
        var planner = IssueNotificationPlanner()
        let source = sourceID()
        let warning = issue(sourceID: source, id: "latency", severity: .warning)
        _ = planner.update(sourceID: source, actionableIssues: [warning], policy: .criticalOnly)
        let critical = issue(sourceID: source, id: "latency", severity: .critical)

        let escalated = planner.update(
            sourceID: source,
            actionableIssues: [critical],
            policy: .criticalOnly
        )
        let unchanged = planner.update(
            sourceID: source,
            actionableIssues: [critical],
            policy: .criticalOnly
        )

        XCTAssertEqual(escalated.summary?.issueForNavigation.severity, .critical)
        XCTAssertNil(unchanged.summary)
    }

    func testNewWarningCountsAndOpensTheChangedIssueEvenWithExistingCriticalIssue() {
        var planner = IssueNotificationPlanner()
        let source = sourceID()
        let existing = issue(sourceID: source, id: "database", severity: .critical)
        let newWarning = issue(sourceID: source, id: "disk", severity: .warning)
        _ = planner.update(sourceID: source, actionableIssues: [existing], policy: .allAttentionStates)
        let plan = planner.update(
            sourceID: source,
            actionableIssues: [existing, newWarning],
            policy: .allAttentionStates
        )
        XCTAssertEqual(plan.summary?.issueCount, 1)
        XCTAssertEqual(plan.summary?.issueForNavigation.severity, .warning)
        XCTAssertEqual(plan.summary?.issueForNavigation, newWarning)
    }

    func testRecoveryWithdrawsTheNotificationForTheResolvedIssueWhileOtherIssuesRemain() {
        var planner = IssueNotificationPlanner()
        let source = sourceID()
        let ongoing = issue(sourceID: source, id: "database", severity: .critical)
        let recovered = issue(sourceID: source, id: "disk", severity: .warning)
        _ = planner.update(sourceID: source, actionableIssues: [ongoing], policy: .allAttentionStates)
        _ = planner.update(sourceID: source, actionableIssues: [ongoing, recovered], policy: .allAttentionStates)

        let plan = planner.update(sourceID: source, actionableIssues: [ongoing], policy: .allAttentionStates)

        XCTAssertTrue(plan.removesDeliveredSummary)
        XCTAssertNil(plan.summary)
    }

    func testSeverityEscalationNotifiesOnceWhenIssueWasAlreadyEligible() {
        var planner = IssueNotificationPlanner()
        let source = sourceID()
        let warning = issue(sourceID: source, id: "latency", severity: .warning)
        let critical = issue(sourceID: source, id: "latency", severity: .critical)
        _ = planner.update(
            sourceID: source,
            actionableIssues: [warning],
            policy: .warningAndCritical
        )

        let escalated = planner.update(
            sourceID: source,
            actionableIssues: [critical],
            policy: .warningAndCritical
        )
        let unchanged = planner.update(
            sourceID: source,
            actionableIssues: [critical],
            policy: .warningAndCritical
        )

        XCTAssertEqual(escalated.summary?.issueForNavigation.severity, .critical)
        XCTAssertNil(unchanged.summary)
    }

    func testFullRecoveryRemovesDeliveredSummaryAndReappearanceNotifiesAgain() {
        var planner = IssueNotificationPlanner()
        let source = sourceID()
        let problem = issue(sourceID: source, id: "host", severity: .critical)
        _ = planner.update(sourceID: source, actionableIssues: [], policy: .allAttentionStates)
        _ = planner.update(sourceID: source, actionableIssues: [problem], policy: .allAttentionStates)

        let recovery = planner.update(
            sourceID: source,
            actionableIssues: [],
            policy: .allAttentionStates
        )
        let recurrence = planner.update(
            sourceID: source,
            actionableIssues: [problem],
            policy: .allAttentionStates
        )

        XCTAssertTrue(recovery.removesDeliveredSummary)
        XCTAssertNotNil(recurrence.summary)
    }

    func testDisabledPolicyRemovesSummaryAndResetsTheNextEnabledSnapshot() {
        var planner = IssueNotificationPlanner()
        let source = sourceID()
        let problem = issue(sourceID: source, id: "host", severity: .critical)
        _ = planner.update(sourceID: source, actionableIssues: [], policy: .criticalOnly)
        _ = planner.update(sourceID: source, actionableIssues: [problem], policy: .criticalOnly)

        let disabled = planner.update(
            sourceID: source,
            actionableIssues: [problem],
            policy: .disabled
        )
        let enabledAgain = planner.update(
            sourceID: source,
            actionableIssues: [problem],
            policy: .criticalOnly
        )

        XCTAssertTrue(disabled.removesDeliveredSummary)
        XCTAssertNil(enabledAgain.summary)
    }

    func testPolicyStorePersistsPerSourceAndRemovesDeletedSources() {
        let suiteName = "IssueNotificationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let first = sourceID()
        let second = sourceID()
        let store = IssueNotificationPolicyStore(defaults: defaults)

        store.set(.criticalOnly, for: first)
        store.set(.allAttentionStates, for: second)
        let reloaded = IssueNotificationPolicyStore(defaults: defaults)
        reloaded.reconcile(sourceIDs: [second])

        XCTAssertEqual(reloaded.policy(for: first), .allAttentionStates)
        XCTAssertEqual(reloaded.policy(for: second), .allAttentionStates)
    }

    func testNewSourcesNotifyByDefaultAndExplicitOffSurvivesRelaunch() {
        let suiteName = "IssueNotificationDefaultsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let source = sourceID()
        let store = IssueNotificationPolicyStore(defaults: defaults)
        XCTAssertEqual(store.policy(for: source), .allAttentionStates)
        store.set(.disabled, for: source)
        XCTAssertEqual(IssueNotificationPolicyStore(defaults: defaults).policy(for: source), .disabled)
    }

    func testUnauthoritativeEmptySourceListDoesNotEraseStoredPolicy() {
        let suiteName = "IssueNotificationLifecycleTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let source = sourceID()
        let store = IssueNotificationPolicyStore(defaults: defaults)
        store.set(.criticalOnly, for: source)
        let coordinator = IssueNotificationCoordinator(
            policyStore: store,
            notificationCenter: RecordingNotificationCenterClient(),
            locale: Locale(identifier: "en")
        )

        coordinator.update(sources: [], snapshots: [:], isAuthoritative: false)

        XCTAssertEqual(store.policy(for: source), .criticalOnly)
    }

    func testSessionPreparationClearsStaleSummariesAndReadsAuthorizationWithoutPrompting() async {
        let client = RecordingNotificationCenterClient()
        client.authorizationStatus = .authorized
        let coordinator = IssueNotificationCoordinator(
            notificationCenter: client,
            locale: Locale(identifier: "en")
        )

        await coordinator.prepareForSession()

        XCTAssertEqual(client.removedAllCount, 1)
        XCTAssertEqual(client.authorizationRequests, 0)
        XCTAssertEqual(coordinator.authorization, .authorized)
    }

    func testCoordinatorRequestsPermissionOnlyAfterExplicitOptInAndDeliversProblemDetails() async throws {
        let suiteName = "IssueNotificationCoordinatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let source = sourceID()
        let client = RecordingNotificationCenterClient()
        let coordinator = IssueNotificationCoordinator(
            policyStore: IssueNotificationPolicyStore(defaults: defaults),
            notificationCenter: client,
            locale: Locale(identifier: "en")
        )

        await coordinator.refreshAuthorizationStatus()
        XCTAssertEqual(client.authorizationRequests, 0)

        await coordinator.setPolicy(.criticalOnly, for: source)
        XCTAssertEqual(client.authorizationRequests, 0)
        await coordinator.setDesktopNotificationsEnabled(true)
        coordinator.update(
            sources: [monitoringSource(id: source)],
            snapshots: [source: MonitoringSnapshot(sourceID: source, observedAt: Date(), issues: [])]
        )
        coordinator.update(
            sources: [monitoringSource(id: source)],
            snapshots: [
                source: MonitoringSnapshot(
                    sourceID: source,
                    observedAt: Date(),
                    issues: [issue(sourceID: source, id: "private-host", severity: .critical)]
                ),
            ]
        )
        await coordinator.waitForPendingWork()

        XCTAssertEqual(client.authorizationRequests, 1)
        let delivered = try XCTUnwrap(client.delivered.first)
        XCTAssertEqual(delivered.title, "private-host")
        XCTAssertTrue(delivered.body.contains("private output"))
        XCTAssertEqual(delivered.subtitle, "Critical · Disk · Production")
    }

    func testNotificationsWaitForHardStateAndRespectSourceExclusions() async throws {
        let suite = "IssueLight.ConfirmedNotifications.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = RecordingNotificationCenterClient()
        client.authorizationStatus = .authorized
        let coordinator = IssueNotificationCoordinator(
            policyStore: IssueNotificationPolicyStore(defaults: defaults),
            notificationCenter: client,
            locale: Locale(identifier: "en")
        )
        var source = monitoringSource(id: sourceID())
        await coordinator.refreshAuthorizationStatus()

        func refresh(_ issues: [MonitoringIssue]) async {
            coordinator.update(
                sources: [source],
                snapshots: [source.id: MonitoringSnapshot(sourceID: source.id, observedAt: Date(), issues: issues)]
            )
            await coordinator.waitForPendingWork()
        }

        await refresh([])
        let soft = issue(sourceID: source.id, id: "disk", severity: .critical, isSoftState: true)
        let hard = issue(sourceID: source.id, id: "disk", severity: .critical, isSoftState: false)
        await refresh([soft])
        XCTAssertTrue(client.delivered.isEmpty)

        await refresh([hard])
        await refresh([hard])
        XCTAssertEqual(client.delivered.count, 1)

        var filter = SourceIssueFilter()
        filter.patterns = [IssueExclusionPattern(host: "other-host")]
        source.issueFilter = filter
        await refresh([hard])
        XCTAssertTrue(client.removedIdentifiers.isEmpty)
        XCTAssertEqual(client.delivered.count, 1)

        filter.patterns = [IssueExclusionPattern(host: "private-host")]
        source.issueFilter = filter
        await refresh([hard])
        XCTAssertEqual(client.removedIdentifiers, [IssueNotificationPlanner.identifier(for: source.id)])
        await refresh([issue(sourceID: source.id, id: "other", severity: .critical, isSoftState: false)])
        XCTAssertEqual(client.delivered.count, 1)

        source.issueFilter = nil
        await refresh([hard])
        XCTAssertEqual(client.delivered.count, 1)
    }

    func testSwitchStaysOffWhilePermissionRequestIsPending() async {
        let suiteName = "IssueNotificationPermissionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let client = RecordingNotificationCenterClient()
        let permissionRequested = expectation(description: "System permission requested")
        var permissionReply: CheckedContinuation<Void, Never>?
        client.waitForPermissionReply = {
            await withCheckedContinuation { continuation in
                permissionReply = continuation
                permissionRequested.fulfill()
            }
        }
        let coordinator = IssueNotificationCoordinator(
            policyStore: IssueNotificationPolicyStore(defaults: defaults),
            notificationCenter: client,
            locale: Locale(identifier: "en")
        )

        let attempt = Task { await coordinator.setDesktopNotificationsEnabled(true) }
        await fulfillment(of: [permissionRequested], timeout: 2)
        XCTAssertFalse(coordinator.desktopNotificationsEnabled)
        XCTAssertTrue(coordinator.isEnablingDesktopNotifications)

        await coordinator.setDesktopNotificationsEnabled(true)
        XCTAssertEqual(client.authorizationRequests, 1)

        permissionReply?.resume()
        await attempt.value
        XCTAssertTrue(coordinator.desktopNotificationsEnabled)
        XCTAssertFalse(coordinator.isEnablingDesktopNotifications)
        XCTAssertEqual(client.settingsOpens, 0)
    }

    func testDeniedPermissionOpensSystemSettingsAndGrantTurnsSwitchOn() async {
        let suiteName = "IssueNotificationDeniedTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let client = RecordingNotificationCenterClient()
        client.requestResult = .denied
        let coordinator = IssueNotificationCoordinator(
            policyStore: IssueNotificationPolicyStore(defaults: defaults),
            notificationCenter: client,
            locale: Locale(identifier: "en")
        )

        await coordinator.setDesktopNotificationsEnabled(true)
        XCTAssertEqual(client.authorizationRequests, 1)
        XCTAssertEqual(client.settingsOpens, 1)
        XCTAssertFalse(coordinator.desktopNotificationsEnabled)

        await coordinator.setDesktopNotificationsEnabled(true)
        XCTAssertEqual(client.authorizationRequests, 1)
        XCTAssertEqual(client.settingsOpens, 2)

        client.authorizationStatus = .authorized
        await coordinator.refreshAuthorizationStatus()
        XCTAssertTrue(coordinator.desktopNotificationsEnabled)

        client.authorizationStatus = .denied
        await coordinator.refreshAuthorizationStatus()
        XCTAssertFalse(coordinator.desktopNotificationsEnabled)
        XCTAssertEqual(client.settingsOpens, 2)
    }

    func testSwitchOffDropsQueuedAlertsAndPreservesSourcePolicyAcrossRelaunch() async {
        let suiteName = "IssueNotificationSwitchTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let client = RecordingNotificationCenterClient()
        client.authorizationStatus = .authorized
        let source = monitoringSource(id: sourceID())
        let coordinator = IssueNotificationCoordinator(
            policyStore: IssueNotificationPolicyStore(defaults: defaults),
            notificationCenter: client,
            locale: Locale(identifier: "en")
        )
        await coordinator.refreshAuthorizationStatus()
        XCTAssertTrue(coordinator.desktopNotificationsEnabled)
        await coordinator.setPolicy(.criticalOnly, for: source.id)

        coordinator.update(
            sources: [source],
            snapshots: [source.id: MonitoringSnapshot(sourceID: source.id, observedAt: Date(), issues: [])]
        )
        coordinator.update(
            sources: [source],
            snapshots: [source.id: MonitoringSnapshot(
                sourceID: source.id, observedAt: Date(),
                issues: [issue(sourceID: source.id, id: "queued", severity: .critical)]
            )]
        )
        await coordinator.setDesktopNotificationsEnabled(false)
        await coordinator.waitForPendingWork()
        XCTAssertTrue(client.delivered.isEmpty)
        XCTAssertEqual(client.removedAllCount, 1)

        let relaunched = IssueNotificationCoordinator(
            policyStore: IssueNotificationPolicyStore(defaults: defaults),
            notificationCenter: client,
            locale: Locale(identifier: "en")
        )
        await relaunched.refreshAuthorizationStatus()
        XCTAssertFalse(relaunched.desktopNotificationsEnabled)
        XCTAssertEqual(relaunched.policyStore.policy(for: source.id), .criticalOnly)

        await relaunched.setDesktopNotificationsEnabled(true)
        XCTAssertTrue(relaunched.desktopNotificationsEnabled)
        XCTAssertEqual(client.authorizationRequests, 0)
        XCTAssertEqual(client.settingsOpens, 0)
    }

    func testNotificationNavigationUsesConfiguredWebAccessPath() async throws {
        let suiteName = "IssueNotificationNavigationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let source = sourceID()
        let client = RecordingNotificationCenterClient()
        client.authorizationStatus = .authorized
        let coordinator = IssueNotificationCoordinator(
            policyStore: IssueNotificationPolicyStore(defaults: defaults),
            notificationCenter: client,
            locale: Locale(identifier: "en")
        )
        let url = URL(string: "https://monitoring.example.test/icingadb/hosts/private-host")!
        let tunnel = SSHTunnelConfiguration(
            bastionHost: "bastion.example.test",
            username: "operator"
        )
        var openedTarget: IssueWebTarget?
        coordinator.configureNavigation(
            issueURL: { _ in url },
            target: { sourceID, responseURL in
                IssueWebTarget(
                    sourceID: sourceID,
                    url: responseURL,
                    automaticSSHTunnel: tunnel
                )
            },
            open: { target in
                openedTarget = target
            }
        )
        await coordinator.refreshAuthorizationStatus()
        await coordinator.setPolicy(.criticalOnly, for: source)
        coordinator.update(
            sources: [monitoringSource(id: source)],
            snapshots: [source: MonitoringSnapshot(sourceID: source, observedAt: Date(), issues: [])]
        )
        coordinator.update(
            sources: [monitoringSource(id: source)],
            snapshots: [
                source: MonitoringSnapshot(
                    sourceID: source,
                    observedAt: Date(),
                    issues: [issue(sourceID: source, id: "database", severity: .critical)]
                ),
            ]
        )
        await coordinator.waitForPendingWork()
        let identifier = try XCTUnwrap(client.delivered.first?.identifier)

        client.simulateResponse(identifier: identifier)
        await coordinator.waitForPendingWork()

        XCTAssertEqual(openedTarget?.sourceID, source)
        XCTAssertEqual(openedTarget?.url, url)
        XCTAssertEqual(openedTarget?.automaticSSHTunnel, tunnel)
    }

    private func sourceID() -> UUID {
        UUID()
    }

    private func monitoringSource(id: UUID) -> MonitoringSource {
        MonitoringSource(
            id: id,
            name: "Production",
            providerID: Icinga2Provider.id,
            endpoint: URL(string: "https://icinga.example.test:5665")!,
            authentication: .basic(username: "operator")
        )
    }

    private func issue(
        sourceID: UUID,
        id: String,
        severity: MonitoringSeverity,
        isSoftState: Bool? = nil
    ) -> MonitoringIssue {
        MonitoringIssue(
            sourceID: sourceID,
            nativeID: id,
            kind: .service,
            hostName: "private-host",
            serviceName: "Disk",
            displayName: "Disk",
            severity: severity,
            summary: "private output",
            isAcknowledged: false,
            isInDowntime: false,
            activity: .init(isSoftState: isSoftState)
        )
    }
}

@MainActor
final class RecordingNotificationCenterClient: IssueNotificationCenterClient {
    var authorizationStatus = IssueNotificationAuthorization.notDetermined
    var requestResult = IssueNotificationAuthorization.authorized
    var waitForPermissionReply: (() async -> Void)?
    var authorizationRequests = 0
    var settingsOpens = 0
    var delivered: [IssueNotificationContent] = []
    var removedIdentifiers: [String] = []
    var removedAllCount = 0
    var responseHandler: ((String) -> Void)?

    func setResponseHandler(_ handler: @escaping @MainActor (String) -> Void) {
        responseHandler = handler
    }

    func currentAuthorization() async -> IssueNotificationAuthorization {
        authorizationStatus
    }

    func requestAuthorization() async -> IssueNotificationAuthorization {
        authorizationRequests += 1
        await waitForPermissionReply?()
        authorizationStatus = requestResult
        return authorizationStatus
    }

    func openNotificationSettings() {
        settingsOpens += 1
    }

    func deliver(_ content: IssueNotificationContent) async throws {
        delivered.append(content)
    }

    func remove(identifier: String) {
        removedIdentifiers.append(identifier)
    }

    func removeAll() {
        removedAllCount += 1
    }

    func simulateResponse(identifier: String) {
        responseHandler?(identifier)
    }
}
