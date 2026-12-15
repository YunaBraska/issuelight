import Foundation
import XCTest
@testable import IssueLightCore

@MainActor
final class IssueLightModelTests: XCTestCase {
    private var testKeychain: TemporaryTestKeychain!

    override func setUpWithError() throws {
        testKeychain = try TemporaryTestKeychain()
    }

    override func tearDownWithError() throws {
        try testKeychain.delete()
        testKeychain = nil
    }

    func testStartRefreshesEveryEnabledSourceAndAggregatesIssues() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 2, script: script)
        let firstSnapshot = snapshot(source: harness.sources[0], observedAt: 1, summary: "Critical")
        let secondSnapshot = snapshot(
            source: harness.sources[1],
            observedAt: 2,
            summary: "Warning",
            severity: .warning
        )
        await script.enqueue(.result(.loaded(firstSnapshot)), for: harness.sources[0].id)
        await script.enqueue(.result(.loaded(secondSnapshot)), for: harness.sources[1].id)

        await harness.model.start()

        XCTAssertEqual(harness.model.snapshots[harness.sources[0].id], firstSnapshot)
        XCTAssertEqual(harness.model.snapshots[harness.sources[1].id], secondSnapshot)
        XCTAssertEqual(harness.model.actionableIssues.map(\.summary), ["Critical", "Warning"])
        XCTAssertEqual(harness.model.refreshState, .current)
    }

    func testManualRefreshCancelsAndReplacesOnlyThatSourcesActiveRefresh() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 2, script: script)
        for source in harness.sources {
            await script.enqueue(.result(.loaded(snapshot(source: source, observedAt: 1, summary: source.name))), for: source.id)
        }
        await harness.model.start()

        let firstSource = harness.sources[0]
        await script.enqueue(.waitForCancellation, for: firstSource.id)
        let replaced = try XCTUnwrap(harness.model.refresh(sourceID: firstSource.id))
        try await waitForLoads(2, sourceID: firstSource.id, script: script)
        let current = snapshot(source: firstSource, observedAt: 2, summary: "Current")
        await script.enqueue(.result(.loaded(current)), for: firstSource.id)

        let replacement = try XCTUnwrap(harness.model.refresh(sourceID: firstSource.id))
        await replacement.value
        await replaced.value

        XCTAssertEqual(harness.model.snapshots[firstSource.id], current)
        XCTAssertEqual(harness.model.sourceRefreshState(for: firstSource.id), .current)
        let firstMetrics = await script.metrics(for: firstSource.id)
        let secondMetrics = await script.metrics(for: harness.sources[1].id)
        XCTAssertEqual(firstMetrics.cancellations, 1)
        XCTAssertEqual(secondMetrics.cancellations, 0)
        XCTAssertEqual(secondMetrics.loads, 1)
    }

    func testSavedSourcePatternsUpdateListAndMenuBarWithoutRefreshing() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 2, script: script)
        let first = harness.sources[0]
        let second = harness.sources[1]
        for source in harness.sources {
            await script.enqueue(
                .result(.loaded(snapshot(source: source, observedAt: 1, summary: source.name))),
                for: source.id
            )
        }
        await harness.model.start()
        let suite = "SourceIssueFilterTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let filters = PanelFilterSettings(defaults: defaults)
        XCTAssertEqual(MenuBarIssueCounts(model: harness.model, filters: filters).compactText, "D:2")

        var filter = SourceIssueFilter()
        filter.patterns = [.init(host: " host-* "), .init(service: " ")]
        let saved = await harness.model.saveIssueFilter(filter, for: first.id)

        XCTAssertTrue(saved)
        XCTAssertEqual(harness.model.displayedIssues().map(\.sourceID), [second.id])
        XCTAssertEqual(MenuBarIssueCounts(model: harness.model, filters: filters).compactText, "D:1")
        XCTAssertEqual(harness.model.activeIssueCount(), 2)
        XCTAssertFalse(harness.model.hasUnsavedChanges)
        let metrics = await script.metrics(for: first.id)
        XCTAssertEqual(metrics.loads, 1)
        var expected = first
        expected.issueFilter = filter.normalized
        let stored = try await harness.store.load()
        XCTAssertEqual(stored, [expected, second])

        filters.includesSourceExclusions = true
        XCTAssertEqual(harness.model.displayedIssues(includeSourceExclusions: true).count, 2)
        XCTAssertEqual(MenuBarIssueCounts(model: harness.model, filters: filters).compactText, "D:2")
        filters.includesSourceExclusions = false
        await harness.model.load()
        XCTAssertEqual(harness.model.displayedIssues().map(\.sourceID), [second.id])

        let savedForSecond = await harness.model.saveIssueFilter(filter, for: second.id)
        XCTAssertTrue(savedForSecond)
        XCTAssertTrue(harness.model.displayedIssues().isEmpty)
        XCTAssertEqual(MenuBarIssueCounts(model: harness.model, filters: filters).compactText, "")
        XCTAssertEqual(harness.model.snapshots.count, 2)
        filters.sourceID = first.id.uuidString.lowercased()
        filters.includesSourceExclusions = true
        XCTAssertEqual(
            harness.model.displayedIssues(includeSourceExclusions: true, overrideFor: filters.selectedSourceID).map(\.sourceID),
            [first.id]
        )
        XCTAssertEqual(MenuBarIssueCounts(model: harness.model, filters: filters).compactText, "D:1")
        filters.sourceID = second.id.uuidString.lowercased()
        XCTAssertFalse(filters.includesSourceExclusions)
        let clearedSecond = await harness.model.saveIssueFilter(SourceIssueFilter(), for: second.id)
        XCTAssertTrue(clearedSecond)

        let cleared = await harness.model.saveIssueFilter(SourceIssueFilter(), for: first.id)
        XCTAssertTrue(cleared)
        XCTAssertEqual(harness.model.displayedIssues().count, 2)
        let reset = try await harness.store.load()
        XCTAssertEqual(reset, [first, second])
    }

    func testPendingChecksAreOptInAndTheirStatusRuleUpdatesListAndCounters() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 1, script: script)
        let source = harness.sources[0]
        let pending = snapshot(source: source, observedAt: 2, summary: "First check pending", severity: .pending)
        let initial = MonitoringSnapshot(sourceID: source.id, observedAt: Date(), issues: [])
        await script.enqueue(.result(.loaded(initial)), for: source.id)
        await script.enqueue(.result(.loaded(pending)), for: source.id)
        await harness.model.start()
        let suite = "PendingSourceTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let filters = PanelFilterSettings(defaults: defaults)
        XCTAssertTrue(harness.model.displayedIssues().isEmpty)
        XCTAssertEqual(MenuBarIssueCounts(model: harness.model, filters: filters).compactText, "")

        var filter = SourceIssueFilter()
        filter.showPendingChecks = true
        let enabled = await harness.model.saveIssueFilter(filter, for: source.id)
        XCTAssertTrue(enabled)
        try await waitForLoads(2, sourceID: source.id, script: script)
        for _ in 0..<100 where harness.model.snapshots[source.id] != pending {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(harness.model.displayedIssues(), pending.issues)
        XCTAssertEqual(MenuBarIssueCounts(model: harness.model, filters: filters).compactText, "P:1")
        XCTAssertFalse(IssueNotificationPolicy.allAttentionStates.includes(.pending))

        filter.patterns = [.init(host: "^host-[0-9]+$", states: [.pending], usesRegularExpressions: true)]
        let saved = await harness.model.saveIssueFilter(filter, for: source.id)
        XCTAssertTrue(saved)
        XCTAssertTrue(harness.model.displayedIssues().isEmpty)
        XCTAssertEqual(MenuBarIssueCounts(model: harness.model, filters: filters).compactText, "")
        filters.includesSourceExclusions = true
        XCTAssertEqual(MenuBarIssueCounts(model: harness.model, filters: filters).compactText, "P:1")

        filter.showPendingChecks = false
        let disabled = await harness.model.saveIssueFilter(filter, for: source.id)
        XCTAssertTrue(disabled)
        XCTAssertTrue(harness.model.displayedIssues(includeSourceExclusions: true).isEmpty)
        XCTAssertEqual(MenuBarIssueCounts(model: harness.model, filters: filters).compactText, "")
        let metrics = await script.metrics(for: source.id)
        XCTAssertEqual(metrics.loads, 2)
    }

    func testFailedSourceRetainsItsSnapshotWhileAnotherSourceUpdates() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 2, script: script)
        let firstSnapshot = snapshot(source: harness.sources[0], observedAt: 1, summary: "Last known")
        let secondSnapshot = snapshot(source: harness.sources[1], observedAt: 1, summary: "Before")
        await script.enqueue(.result(.loaded(firstSnapshot)), for: harness.sources[0].id)
        await script.enqueue(.result(.loaded(secondSnapshot)), for: harness.sources[1].id)
        await harness.model.start()

        let updatedSecond = snapshot(source: harness.sources[1], observedAt: 2, summary: "Current")
        await script.enqueue(.result(.failed(.unreachable)), for: harness.sources[0].id)
        await script.enqueue(.result(.loaded(updatedSecond)), for: harness.sources[1].id)
        let refresh = try XCTUnwrap(harness.model.refresh())
        await refresh.value

        XCTAssertEqual(harness.model.snapshots[harness.sources[0].id], firstSnapshot)
        XCTAssertEqual(harness.model.snapshots[harness.sources[1].id], updatedSecond)
        XCTAssertEqual(harness.model.failedSources.map(\.source.id), [harness.sources[0].id])
        XCTAssertTrue(harness.model.hasPartialRefreshFailure)
        XCTAssertEqual(harness.model.refreshState, .failed("Source 1: Der Server ist nicht erreichbar."))
        XCTAssertEqual(Set(harness.model.actionableIssues.map(\.summary)), ["Last known", "Current"])
    }

    func testConfirmedActionRefreshesOnlyItsSource() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 2, script: script)
        for source in harness.sources {
            await script.enqueue(
                .result(.loaded(snapshot(source: source, observedAt: 1, summary: source.name))),
                for: source.id
            )
        }
        await harness.model.start()
        let issue = try XCTUnwrap(
            harness.model.actionableIssues.first(where: { $0.sourceID == harness.sources[0].id })
        )
        let refreshed = MonitoringSnapshot(
            sourceID: harness.sources[0].id,
            observedAt: Date(timeIntervalSince1970: 2),
            issues: []
        )
        await script.enqueueActionResult(.completed, for: harness.sources[0].id)
        await script.enqueue(.result(.loaded(refreshed)), for: harness.sources[0].id)

        await harness.model.perform(
            .acknowledge(author: "Operator", comment: "Investigating"),
            on: issue
        )

        let performedActions = await script.actions(for: harness.sources[0].id)
        let secondSourceMetrics = await script.metrics(for: harness.sources[1].id)
        XCTAssertEqual(performedActions, [.acknowledge(author: "Operator", comment: "Investigating")])
        XCTAssertEqual(harness.model.snapshots[harness.sources[0].id], refreshed)
        XCTAssertEqual(secondSourceMetrics.loads, 1)
        XCTAssertNil(harness.model.actionError)
        XCTAssertEqual(harness.model.activeActionIssueIDs, [])
    }

    func testRecoveryClearsTheSourceErrorAndTheManualConnectionFailure() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(
            sourceCount: 1, script: script,
            connectionCoordinator: AutomaticConnectionCoordinator { _, _, _ in true }
        )
        await harness.model.load()
        let source = harness.sources[0]
        await script.enqueueConnectionResult(.failed(.authentication), for: source.id)
        await script.enqueue(.result(.failed(.unreachable)), for: source.id)
        await harness.model.testConnection()
        await harness.model.refresh(sourceID: source.id)?.value
        XCTAssertFalse(harness.model.failedSources.isEmpty)

        await script.enqueue(.waitForCancellation, for: source.id)
        let retry = try XCTUnwrap(harness.model.refresh(sourceID: source.id))
        try await waitForLoads(2, sourceID: source.id, script: script)
        XCTAssertFalse(harness.model.failedSources.isEmpty)

        await script.enqueue(.result(.loaded(snapshot(source: source, observedAt: 1, summary: "Live"))), for: source.id)
        await harness.model.refresh(sourceID: source.id)?.value
        await retry.value

        XCTAssertTrue(harness.model.failedSources.isEmpty)
        XCTAssertEqual(harness.model.selectedConnectionStatus.api, .direct)
        XCTAssertEqual(harness.model.activity, .idle)
        XCTAssertTrue(harness.model.connectionAttempts.isEmpty)
    }

    func testEditingOnlyTheWebURLHidesItsPreviousResultAndKeepsTheAPIResult() async throws {
        let harness = try await makeHarness(
            sourceCount: 1, script: SnapshotScript(),
            connectionCoordinator: AutomaticConnectionCoordinator { _, _, _ in true }
        )
        await harness.model.load()
        await harness.model.testConnection()
        XCTAssertEqual(harness.model.selectedConnectionStatus.web, .direct)

        harness.model.webURL = "https://different.example.test/web"

        XCTAssertEqual(harness.model.selectedConnectionStatus.api, .direct)
        XCTAssertEqual(harness.model.selectedConnectionStatus.web, .notTested)
        XCTAssertTrue(harness.model.connectionAttempts.isEmpty)
    }

    func testSavedSourceRecoveryDoesNotClearAnUnrelatedDraftFailure() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(
            sourceCount: 1, script: script,
            connectionCoordinator: AutomaticConnectionCoordinator { _, _, _ in true }
        )
        await harness.model.load()
        let source = harness.sources[0]
        harness.model.endpoint = "https://different.example.test:5665"
        harness.model.credentialSecret = "draft-password"
        await script.enqueueConnectionResult(.failed(.authentication), for: source.id)
        await harness.model.testConnection()
        let failure = harness.model.activity
        await script.enqueue(.result(.loaded(snapshot(source: source, observedAt: 1, summary: "Live"))), for: source.id)
        await harness.model.refresh(sourceID: source.id)?.value

        XCTAssertEqual(harness.model.activity, failure)
        XCTAssertEqual(harness.model.selectedConnectionStatus.api, .failed("Die Anmeldung wurde abgelehnt."))
        harness.model.credentialSecret = "replacement-password"
        XCTAssertEqual(harness.model.selectedConnectionStatus.api, .notTested)
        XCTAssertEqual(harness.model.activity, .idle)
    }

    func testPreviouslyFailedWebStatusRecoversWhileAPIIsStillFailing() async throws {
        let script = SnapshotScript()
        var webReachable = false
        let coordinator = AutomaticConnectionCoordinator(
            tunnelManager: SSHTunnelManager(additionalArguments: ["-F", "/dev/null", "-o", "ProxyCommand=false"]),
            canConnect: { _, _, _ in webReachable }
        )
        let harness = try await makeHarness(sourceCount: 1, script: script, connectionCoordinator: coordinator)
        await harness.model.load()
        let source = harness.sources[0]
        await harness.model.testConnection()
        XCTAssertEqual(harness.model.selectedConnectionStatus.web, .failed("Der Server ist nicht erreichbar."))

        webReachable = true
        await script.enqueue(.result(.failed(.authentication)), for: source.id)
        await harness.model.refresh(sourceID: source.id)?.value

        XCTAssertEqual(harness.model.selectedConnectionStatus.web, .direct)
        XCTAssertEqual(harness.model.selectedConnectionStatus.api, .failed("Die Anmeldung wurde abgelehnt."))
        XCTAssertTrue(harness.model.connectionAttempts.isEmpty)
    }

    func testActionRejectionRemainsWhileIssueIsOpenAndClearsWhenItRecovers() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 1, script: script)
        let source = harness.sources[0]
        let open = snapshot(source: source, observedAt: 1, summary: "Offline")
        await harness.model.load()
        await script.enqueue(.result(.loaded(open)), for: source.id)
        await harness.model.refresh(sourceID: source.id)?.value
        await script.enqueueActionResult(.rejected("Operator access required"), for: source.id)
        await harness.model.perform(.recheck, on: try XCTUnwrap(open.issues.first))
        XCTAssertEqual(harness.model.actionError?.message, "Operator access required")

        await script.enqueue(.result(.loaded(open)), for: source.id)
        await harness.model.refresh(sourceID: source.id)?.value
        XCTAssertEqual(harness.model.actionError?.message, "Operator access required")

        await script.enqueue(.result(.loaded(MonitoringSnapshot(sourceID: source.id, observedAt: Date(), issues: []))), for: source.id)
        await harness.model.refresh(sourceID: source.id)?.value
        XCTAssertNil(harness.model.actionError)
    }

    func testMenuBarPulseUsesTheNewSeverityAndFadesWithAnOlderCriticalIssueStillOpen() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 1, script: script)
        let source = harness.sources[0]
        let critical = snapshot(source: source, observedAt: 1, summary: "Existing critical").issues[0]
        let warning = MonitoringIssue(
            sourceID: source.id, nativeID: "warn-service", kind: .service, hostName: "host-2",
            serviceName: "Disk", displayName: "Disk", severity: .warning, summary: "New warning",
            isAcknowledged: false, isInDowntime: false
        )
        let suite = "IssueLight.Pulse.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pulse = MenuBarPulse()
        let filters = PanelFilterSettings(defaults: defaults)
        pulse.observe(harness.model, filters: filters, reduceMotion: { false })
        let reducedMotionPulse = MenuBarPulse()
        reducedMotionPulse.observe(harness.model, filters: filters, reduceMotion: { true })
        await harness.model.load()
        await script.enqueue(.result(.loaded(MonitoringSnapshot(
            sourceID: source.id, observedAt: Date(), issues: [critical]
        ))), for: source.id)
        await harness.model.refresh(sourceID: source.id)?.value
        XCTAssertNil(pulse.frame)

        let withWarning = MonitoringSnapshot(sourceID: source.id, observedAt: Date(), issues: [critical, warning])
        await script.enqueue(.result(.loaded(withWarning)), for: source.id)
        await harness.model.refresh(sourceID: source.id)?.value
        let peak = try XCTUnwrap(pulse.frame)
        XCTAssertEqual(peak.severity, .warning)
        XCTAssertEqual(reducedMotionPulse.frame, peak)
        for _ in 0..<100 where pulse.frame == peak {
            try await Task.sleep(for: .milliseconds(10))
        }
        let fading = try XCTUnwrap(pulse.frame)
        XCTAssertLessThan(fading.opacity, peak.opacity)
        XCTAssertEqual(reducedMotionPulse.frame, peak)

        await script.enqueue(.result(.loaded(withWarning)), for: source.id)
        await harness.model.refresh(sourceID: source.id)?.value
        XCTAssertLessThan(pulse.frame?.opacity ?? 0, peak.opacity)
        for _ in 0..<160 where pulse.frame != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(pulse.frame)
        XCTAssertNil(reducedMotionPulse.frame)
    }

    func testMenuBarPulsesForNewExcludedProblemsOnlyWhenShown() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 1, script: script)
        let source = harness.sources[0]
        await harness.model.load()
        var filter = SourceIssueFilter()
        filter.patterns = [.init(host: "host-*")]
        let saved = await harness.model.saveIssueFilter(filter, for: source.id)
        XCTAssertTrue(saved)
        let suite = "IssueLight.ExcludedPulse.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let filters = PanelFilterSettings(defaults: defaults)
        let pulse = MenuBarPulse()
        pulse.observe(harness.model, filters: filters)
        let empty = MonitoringSnapshot(sourceID: source.id, observedAt: Date(), issues: [])
        let failure = snapshot(source: source, observedAt: 2, summary: "Down")
        for showExcluded in [false, true] {
            filters.includesSourceExclusions = showExcluded
            for value in [empty, failure] {
                await script.enqueue(.result(.loaded(value)), for: source.id)
                await harness.model.refresh(sourceID: source.id)?.value
            }
            XCTAssertEqual(pulse.frame?.severity, showExcluded ? .critical : nil)
        }
    }

    func testMenuBarPulsesWhenAnUnchangedFailureBecomesHard() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 1, script: script)
        let source = harness.sources[0]
        let suite = "IssueLight.HardStatePulse.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pulse = MenuBarPulse()
        pulse.observe(harness.model, filters: PanelFilterSettings(defaults: defaults))
        await harness.model.load()

        func refresh(_ issues: [MonitoringIssue]) async {
            await script.enqueue(.result(.loaded(MonitoringSnapshot(
                sourceID: source.id, observedAt: Date(), issues: issues
            ))), for: source.id)
            await harness.model.refresh(sourceID: source.id)?.value
        }

        func failure(isSoft: Bool) -> MonitoringIssue {
            MonitoringIssue(
                sourceID: source.id, nativeID: "disk", kind: .service, hostName: "host",
                serviceName: "Disk", displayName: "Disk", severity: .critical, summary: "Check failed",
                isAcknowledged: false, isInDowntime: false, activity: .init(isSoftState: isSoft)
            )
        }

        await refresh([])
        await refresh([failure(isSoft: true)])
        XCTAssertNil(pulse.frame)
        await refresh([failure(isSoft: false)])
        XCTAssertEqual(pulse.frame?.severity, .critical)
    }

    func testRemovingSourceCancelsItsRefreshAndPreservesOtherSourceAndCredential() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 2, script: script)
        for source in harness.sources {
            await script.enqueue(.result(.loaded(snapshot(source: source, observedAt: 1, summary: source.name))), for: source.id)
        }
        await harness.model.start()

        let removedSource = harness.sources[0]
        let retainedSource = harness.sources[1]
        await script.enqueue(.waitForCancellation, for: removedSource.id)
        let refresh = try XCTUnwrap(harness.model.refresh(sourceID: removedSource.id))
        try await waitForLoads(2, sourceID: removedSource.id, script: script)

        await harness.model.deleteSource()
        await refresh.value

        XCTAssertEqual(harness.model.sources, [retainedSource])
        XCTAssertEqual(harness.model.selectedSourceID, retainedSource.id)
        XCTAssertNil(harness.model.snapshots[removedSource.id])
        XCTAssertNotNil(harness.model.snapshots[retainedSource.id])
        let removedPassword = try await harness.vault.password(for: harness.scopes[0])
        let retainedPassword = try await harness.vault.password(for: harness.scopes[1])
        let persistedSources = try await harness.store.load()
        XCTAssertNil(removedPassword)
        XCTAssertEqual(retainedPassword, "test-only-password-2")
        XCTAssertEqual(persistedSources, [retainedSource])
        let metrics = await script.metrics(for: removedSource.id)
        XCTAssertEqual(metrics.cancellations, 1)
    }

    func testSavingLastPrivateCAReferenceRemovesOnlyIssueLightManagedCertificate() async throws {
        let catalog = certificateCatalog()
        let descriptor = try await catalog.importCertificate(at: serverCertificateFixtureURL)
        addTeardownBlock {
            try? await catalog.deleteCertificate(id: descriptor.id)
        }
        let script = SnapshotScript()
        let harness = try await makeHarness(
            sourceCount: 2,
            script: script,
            serverTrust: .customCertificate(certificateID: descriptor.id),
            certificateCatalog: catalog
        )
        await harness.model.load()

        harness.model.serverTrustChoice = .system
        await harness.model.save()

        let retainedCertificate = try await catalog.certificate(id: descriptor.id)
        let oneReferencePersisted = try await harness.store.load()
        XCTAssertNotNil(retainedCertificate)
        XCTAssertNil(harness.model.selectedServerCertificate)
        XCTAssertEqual(
            oneReferencePersisted.compactMap(\.customServerCertificateID),
            [descriptor.id]
        )

        await harness.model.selectSource(id: harness.sources[1].id)
        harness.model.serverTrustChoice = .system
        await harness.model.save()

        let removedCertificate = try await catalog.certificate(id: descriptor.id)
        let noReferencesPersisted = try await harness.store.load()
        XCTAssertNil(removedCertificate)
        XCTAssertEqual(noReferencesPersisted.compactMap(\.customServerCertificateID), [])
    }

    func testDeletingLastPrivateCASourceRemovesIssueLightManagedCertificate() async throws {
        let catalog = certificateCatalog()
        let descriptor = try await catalog.importCertificate(at: serverCertificateFixtureURL)
        addTeardownBlock {
            try? await catalog.deleteCertificate(id: descriptor.id)
        }
        let harness = try await makeHarness(
            sourceCount: 1,
            script: SnapshotScript(),
            serverTrust: .customCertificate(certificateID: descriptor.id),
            certificateCatalog: catalog
        )
        await harness.model.load()

        await harness.model.deleteSource()

        let removedCertificate = try await catalog.certificate(id: descriptor.id)
        let persistedSources = try await harness.store.load()
        XCTAssertNil(removedCertificate)
        XCTAssertEqual(persistedSources, [])
    }

    func testLoadingRemovesOrphanedManagedCertificateFromSameAppProfile() async throws {
        let catalog = certificateCatalog()
        let descriptor = try await catalog.importCertificate(at: serverCertificateFixtureURL)
        addTeardownBlock {
            try? await catalog.deleteCertificate(id: descriptor.id)
        }
        let harness = try await makeHarness(
            sourceCount: 1,
            script: SnapshotScript(),
            certificateCatalog: catalog
        )

        await harness.model.load()

        let removedCertificate = try await catalog.certificate(id: descriptor.id)
        XCTAssertNil(removedCertificate)
    }

    func testDisablingSourcePersistsChoiceAndExcludesItsSnapshotWithoutDeletingCredential() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 2, script: script)
        for source in harness.sources {
            await script.enqueue(.result(.loaded(snapshot(source: source, observedAt: 1, summary: source.name))), for: source.id)
        }
        await harness.model.start()

        harness.model.isSourceEnabled = false
        await harness.model.save()

        XCTAssertEqual(harness.model.sourceRefreshState(for: harness.sources[0].id), .disabled)
        XCTAssertEqual(harness.model.actionableIssues.map(\.sourceID), [harness.sources[1].id])
        let retainedPassword = try await harness.vault.password(for: harness.scopes[0])
        XCTAssertEqual(retainedPassword, "test-only-password-1")
        let persisted = try await harness.store.load()
        XCTAssertFalse(try XCTUnwrap(persisted.first).isEnabled)
        XCTAssertTrue(persisted[1].isEnabled)
    }

    func testNewDraftDoesNotPersistUntilSaveAndAppendsStableSource() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 1, script: script)
        await script.enqueue(
            .result(.loaded(snapshot(source: harness.sources[0], observedAt: 1, summary: "Existing"))),
            for: harness.sources[0].id
        )
        await harness.model.start()

        harness.model.beginAddingSource()
        harness.model.name = "New source"
        harness.model.endpoint = "https://new-source.example.test"
        harness.model.username = "operator"
        harness.model.credentialSecret = "test-only-new-password"
        XCTAssertTrue(harness.model.hasUnsavedChanges)
        let sourcesBeforeSave = try await harness.store.load()
        XCTAssertEqual(sourcesBeforeSave, harness.sources)

        await harness.model.save()

        XCTAssertEqual(harness.model.sources.count, 2)
        let added = try XCTUnwrap(harness.model.sources.last)
        XCTAssertEqual(added.name, "New source")
        XCTAssertEqual(harness.model.selectedSourceID, added.id)
        let sourcesAfterSave = try await harness.store.load()
        XCTAssertEqual(sourcesAfterSave, harness.model.sources)
        let addedScope = try BasicCredentialScope(source: added)
        let addedPassword = try await harness.vault.password(for: addedScope)
        XCTAssertEqual(addedPassword, "test-only-new-password")
        addTeardownBlock {
            try? await harness.vault.deletePassword(for: addedScope)
        }
    }

    func testDraftSidebarNameUsesEnteredNameBeforeAutomaticSuggestion() async throws {
        let harness = try await makeHarness(sourceCount: 1, script: SnapshotScript())
        await harness.model.load()
        harness.model.beginAddingSource()
        harness.model.endpoint = "monitoring.example:5665"

        XCTAssertEqual(harness.model.draftSourceName, "Monitoring")

        harness.model.name = "  Production EU  "

        XCTAssertEqual(harness.model.draftSourceName, "Production EU")
    }

    func testNewSourceSuggestsProviderFromLinkAndKeepsManualTypeSelection() {
        let model = IssueLightModel(
            sourceStore: nil,
            providerRegistry: .builtIn(),
            passwordVault: KeychainVault(keychainContext: testKeychain.context),
            identityCatalog: KeychainIdentityCatalog(accessContext: testKeychain.context),
            certificateCatalog: certificateCatalog(),
            startsAutomatically: false
        )

        model.beginAddingSource()
        model.endpoint = "https://monitor.example.test/site/check_mk/api/v1"
        XCTAssertEqual(model.selectedProviderID, CheckmkProvider.id)
        XCTAssertEqual(model.authenticationChoice, .apiKey)

        model.selectProvider(ThrukProvider.id)
        model.endpoint = "https://monitor.example.test/icingaweb2/icingadb"
        XCTAssertEqual(model.selectedProviderID, ThrukProvider.id)

        model.beginAddingSource()
        model.endpoint = "https://monitor.example.test/nagios/cgi-bin/statusjson.cgi"
        XCTAssertEqual(model.selectedProviderID, NagiosCoreProvider.id)
    }

    func testSavingSourceStoresCredentialAndAReopenedVaultCanReadIt() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("IssueLightVaultModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        let store = SourceStore(fileURL: directory.appendingPathComponent("sources.json"))
        let vault = KeychainVault(keychainContext: testKeychain.context)
        let model = IssueLightModel(
            sourceStore: store,
            providerRegistry: .builtIn(),
            passwordVault: vault,
            identityCatalog: KeychainIdentityCatalog(accessContext: testKeychain.context),
            certificateCatalog: KeychainServerCertificateCatalog(vault: vault),
            startsAutomatically: false,
            localizationLocale: Locale(identifier: "de")
        )

        model.beginAddingSource()
        model.name = "Keychain Regression"
        model.endpoint = "https://keychain-regression-\(UUID().uuidString).invalid:5665"
        model.username = "operator"
        model.credentialSecret = "test-only-password"
        model.isSourceEnabled = false

        await model.save()

        let storedSources = try await store.load()
        let source = try XCTUnwrap(storedSources.first)
        let scope = try BasicCredentialScope(source: source)
        let reopenedVault = KeychainVault(keychainContext: testKeychain.context)
        let storedPassword = try await reopenedVault.password(for: scope)
        XCTAssertEqual(storedPassword, "test-only-password")
        XCTAssertTrue(model.hasStoredCredentialSecret)
        XCTAssertEqual(
            model.activity,
            .success("Quelle gespeichert. Geheimnisse bleiben im macOS-Schlüsselbund.")
        )
    }

    func testSavingIncompleteDraftPersistsPublicInputAndKeepsItPaused() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 1, script: script)
        await harness.model.load()
        harness.model.beginAddingSource()
        harness.model.endpoint = "not a valid URL %"
        harness.model.webURL = "also not a URL %"
        let expectedName = harness.model.suggestedSourceName

        await harness.model.save()

        let persisted = try await harness.store.load()
        let draft = try XCTUnwrap(persisted.last)
        XCTAssertEqual(persisted.count, 2)
        XCTAssertEqual(draft.name, expectedName)
        XCTAssertEqual(draft.editableEndpoint, "not a valid URL %")
        XCTAssertEqual(draft.web?.editableBaseURL, "also not a URL %")
        XCTAssertFalse(draft.isEnabled)
        XCTAssertEqual(harness.model.endpoint, "not a valid URL %")
        XCTAssertEqual(harness.model.name, expectedName)
        XCTAssertFalse(harness.model.isSourceEnabled)
        XCTAssertFalse(harness.model.hasUnsavedChanges)
        XCTAssertEqual(
            harness.model.activity,
            .success("Entwurf gespeichert. Vervollständige und teste die Verbindung, bevor du die Quelle aktivierst.")
        )
        let connectionTests = await script.connectionTests(for: draft.id)
        XCTAssertEqual(connectionTests, 0)
    }

    func testSavingDraftWithInvalidBasicCredentialsDoesNotCreateAKeychainItem() async throws {
        let harness = try await makeHarness(sourceCount: 1, script: SnapshotScript())
        await harness.model.load()
        harness.model.beginAddingSource()
        harness.model.endpoint = "https://draft.example.test:5665"
        harness.model.username = ""
        harness.model.credentialSecret = "not-stored"

        await harness.model.save()

        let persisted = try await harness.store.load()
        let draft = try XCTUnwrap(persisted.last)
        let scope = try BasicCredentialScope(source: draft)
        let storedPassword = try await harness.vault.password(for: scope)
        XCTAssertFalse(draft.isEnabled)
        XCTAssertNil(storedPassword)
        XCTAssertEqual(harness.model.credentialSecret, "not-stored")
    }

    func testSavingDraftRemovesEmbeddedURLCredentialsFromPublicConfiguration() async throws {
        let harness = try await makeHarness(sourceCount: 1, script: SnapshotScript())
        await harness.model.load()
        harness.model.beginAddingSource()
        harness.model.endpoint = "https://alice:api-secret@api.example.test:5665/v2"
        harness.model.webURL = "https://bob:web-secret@web.example.test/icingaweb2"

        await harness.model.save()

        let persisted = try await harness.store.load()
        let draft = try XCTUnwrap(persisted.last)
        let encodedDraft = try JSONEncoder().encode(draft)
        XCTAssertEqual(draft.editableEndpoint, "https://api.example.test:5665/v2")
        XCTAssertEqual(draft.web?.editableBaseURL, "https://web.example.test/icingaweb2")
        XCTAssertNil(encodedDraft.range(of: Data("secret".utf8)))
        XCTAssertNil(encodedDraft.range(of: Data("alice".utf8)))
        XCTAssertNil(encodedDraft.range(of: Data("bob".utf8)))
    }

    func testSavingIncompleteAuthenticationChangeKeepsPreviousPassword() async throws {
        let harness = try await makeHarness(sourceCount: 1, script: SnapshotScript())
        await harness.model.load()
        harness.model.authenticationChoice = .clientCertificate
        harness.model.selectedIdentityID = ""

        await harness.model.save()

        let storedPassword = try await harness.vault.password(for: harness.scopes[0])
        let persisted = try await harness.store.load()
        XCTAssertEqual(storedPassword, "test-only-password-1")
        XCTAssertFalse(try XCTUnwrap(persisted.first).isEnabled)
    }

    func testNavigationConfigurationPersistsAndBuildsIssueActions() async throws {
        let harness = try await makeHarness(sourceCount: 1, script: SnapshotScript())
        await harness.model.load()
        harness.model.webURL = "http://icinga-web.internal/icingaweb2"
        harness.model.sshTunnelHost = "bastion.example.test"
        harness.model.sshTunnelUsername = "operator"
        harness.model.sshTunnelPort = "2222"
        harness.model.sshTunnelPreferredLocalPort = "8080"
        harness.model.sshActionEnabled = true
        harness.model.sshUsername = "deploy"
        harness.model.sshPort = 22
        harness.model.rdpActionEnabled = true
        harness.model.rdpUsername = "administrator"
        harness.model.rdpPort = 3_389

        await harness.model.save()

        let storedSources = try await harness.store.load()
        let persisted = try XCTUnwrap(storedSources.first)
        XCTAssertEqual(persisted.web?.baseURL.absoluteString, "http://icinga-web.internal/icingaweb2")
        XCTAssertEqual(persisted.sshTunnel?.bastionHost, "bastion.example.test")
        XCTAssertEqual(persisted.sshTunnel?.port, 2_222)
        XCTAssertEqual(persisted.sshTunnel?.preferredLocalPort, 8_080)
        XCTAssertNil(persisted.web?.automaticSSHTunnel)
        XCTAssertEqual(persisted.remoteAccess?.ssh, RemoteLoginConfiguration(username: "deploy", port: 22))
        XCTAssertEqual(
            persisted.remoteAccess?.rdp,
            RemoteLoginConfiguration(username: "administrator", port: 3_389)
        )

        let issue = MonitoringIssue(
            sourceID: persisted.id,
            nativeID: "db-01!Disk",
            kind: .service,
            hostName: "db-01",
            serviceName: "Disk",
            displayName: "Disk",
            severity: .critical,
            summary: "CRITICAL",
            isAcknowledged: false,
            isInDowntime: false
        )
        XCTAssertEqual(
            harness.model.webTarget(for: issue)?.url.absoluteString,
            "http://icinga-web.internal/icingaweb2/icingadb/service?host.name=db-01&name=Disk"
        )
        XCTAssertEqual(harness.model.sshURL(for: issue)?.absoluteString, "ssh://deploy@db-01:22")
        XCTAssertEqual(
            harness.model.rdpURL(for: issue)?.absoluteString,
            "rdp://full%20address=s:db-01:3389&username=s:administrator"
        )
    }

    func testHTTPSWebAndAPIShareSourceWideSSHOverrides() async throws {
        let harness = try await makeHarness(sourceCount: 1, script: SnapshotScript())
        await harness.model.load()
        harness.model.webURL = "https://icinga-web.internal/icingaweb2"
        harness.model.sshTunnelHost = "bastion.example.test"
        harness.model.sshTunnelUsername = "operator"

        await harness.model.save()

        let storedSources = try await harness.store.load()
        XCTAssertEqual(
            storedSources.first?.web?.baseURL.absoluteString,
            "https://icinga-web.internal/icingaweb2"
        )
        XCTAssertEqual(storedSources.first?.sshTunnel?.bastionHost, "bastion.example.test")
    }

    func testConnectionTestReportsIndependentDirectAPIAndWebReachability() async throws {
        let coordinator = AutomaticConnectionCoordinator { _, _, _ in true }
        let harness = try await makeHarness(
            sourceCount: 1,
            script: SnapshotScript(),
            connectionCoordinator: coordinator
        )
        await harness.model.load()

        await harness.model.testConnection()

        XCTAssertEqual(harness.model.selectedConnectionStatus.api, .direct)
        XCTAssertEqual(harness.model.selectedConnectionStatus.web, .direct)
        XCTAssertEqual(
            harness.model.activity,
            .success("Model Test ist erreichbar. Host- und Servicezugriff funktionieren.")
        )
    }

    func testConnectionAttemptsExposeSSHFailureWithoutDisclosingIdentityPath() async throws {
        let script = SnapshotScript()
        let missingIdentity = "/tmp/issuelight-test-missing-identity-\(UUID())"
        let coordinator = AutomaticConnectionCoordinator(
            tunnelManager: SSHTunnelManager(additionalArguments: ["-F", "/dev/null", "-o", "ProxyCommand=false"]),
            canConnect: { _, _, _ in false }
        )
        let harness = try await makeHarness(
            sourceCount: 1,
            script: script,
            connectionCoordinator: coordinator
        )
        await harness.model.load()
        let sourceID = try XCTUnwrap(harness.model.selectedSourceID)
        await script.enqueueConnectionResult(.failed(.tls), for: sourceID)
        harness.model.sshTunnelHost = "127.0.0.1"
        harness.model.sshTunnelIdentityFilePath = missingIdentity

        await harness.model.testConnection()

        let apiAttempt = try XCTUnwrap(harness.model.connectionAttempts.first)
        XCTAssertEqual(apiAttempt.route, "Direkt → SSH")
        XCTAssertTrue(apiAttempt.outcome.contains("TLS-Handshake fehlgeschlagen"))
        XCTAssertTrue(apiAttempt.outcome.contains("SSH-Tunnel konnte nicht gestartet werden"))
        XCTAssertTrue(apiAttempt.outcome.contains("SSH identity file is unavailable."))
        XCTAssertFalse(apiAttempt.outcome.contains(missingIdentity))
    }

    func testConnectionTestCanonicalizesDiscoveredEndpointAndDefaultNameOnlyAfterProviderSuccess() async throws {
        let coordinator = AutomaticConnectionCoordinator { _, _, _ in true }
        let harness = try await makeHarness(
            sourceCount: 1,
            script: SnapshotScript(),
            connectionCoordinator: coordinator
        )
        await harness.model.load()
        harness.model.beginAddingSource()
        harness.model.endpoint = "monitoring-discovery.example.test/v2/"
        harness.model.username = "operator"
        harness.model.credentialSecret = "test-only-password"

        await harness.model.testConnection()

        XCTAssertEqual(harness.model.endpoint, "https://monitoring-discovery.example.test:5665")
        XCTAssertEqual(harness.model.name, "Monitoring Discovery")
        XCTAssertEqual(harness.model.selectedConnectionStatus.api, .direct)
        XCTAssertEqual(
            harness.model.activity,
            .success("Model Test ist erreichbar. Host- und Servicezugriff funktionieren.")
        )
    }

    func testConnectionDiscoveryContinuesToStoredCredentialScopeWithoutAskingForPassword() async throws {
        let script = SnapshotScript()
        let coordinator = AutomaticConnectionCoordinator { _, _, _ in true }
        let harness = try await makeHarness(
            sourceCount: 1,
            script: script,
            connectionCoordinator: coordinator
        )
        await harness.model.load()
        harness.model.endpoint = "monitoring1.example.test:auto"

        await harness.model.testConnection()

        XCTAssertEqual(harness.model.endpoint, "https://monitoring1.example.test")
        XCTAssertEqual(harness.model.selectedConnectionStatus.api, .direct)
        XCTAssertEqual(harness.model.connectionAttempts.count, 3)
        XCTAssertEqual(harness.model.connectionAttempts.first?.route, "—")
        XCTAssertEqual(
            harness.model.connectionAttempts.last?.endpoint,
            "https://monitoring1.example.test/icingaweb2"
        )
    }

    func testExplicitHTTPAllowsHTTPSUpgradeBeforeHTTPFallback() async throws {
        let script = SnapshotScript()
        let coordinator = AutomaticConnectionCoordinator { _, _, _ in true }
        let harness = try await makeHarness(
            sourceCount: 1,
            script: script,
            connectionCoordinator: coordinator
        )
        await harness.model.load()
        let sourceID = try XCTUnwrap(harness.model.selectedSourceID)
        harness.model.endpoint = "http://monitoring1.example.test:5665"
        harness.model.credentialSecret = "test-only-password-1"
        await script.enqueueConnectionResult(.failed(.serverTrust), for: sourceID)
        await script.enqueueConnectionResult(.connected, for: sourceID)

        await harness.model.testConnection()
        let connectionTests = await script.connectionTests(for: sourceID)

        XCTAssertEqual(connectionTests, 2)
        XCTAssertEqual(harness.model.endpoint, "http://monitoring1.example.test:5665")
        XCTAssertFalse(harness.model.isEndpointUsingTLS)
        XCTAssertEqual(harness.model.selectedConnectionStatus.api, .direct)
    }

    func testConnectionPreservesExplicitDisabledTrustAfterEndpointAuthorityChange() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 1, script: script)
        await harness.model.load()
        let sourceID = try XCTUnwrap(harness.model.selectedSourceID)
        harness.model.endpoint = "https://127.0.0.1:5665/v1"
        harness.model.serverTrustChoice = .disabled
        harness.model.credentialSecret = "test-only-password-1"

        await harness.model.testConnection()
        let testedTrust = await script.lastConnectionTrust(for: sourceID)

        XCTAssertEqual(testedTrust, .disabled)
        XCTAssertEqual(harness.model.serverTrustChoice, .disabled)
    }

    func testDisabledCertificateVerificationPersistsWhenSourceIsSaved() async throws {
        let harness = try await makeHarness(sourceCount: 1, script: SnapshotScript())
        await harness.model.load()
        harness.model.serverTrustChoice = .disabled

        await harness.model.save()

        let persistedSources = try await harness.store.load()
        let persistedSource = try XCTUnwrap(persistedSources.first)
        XCTAssertEqual(persistedSource.serverTrust, .disabled)
        XCTAssertEqual(harness.model.serverTrustChoice, .disabled)
    }

    func testPresentedServerCertificateCanBeReviewedAndPinnedToItsEndpoint() async throws {
        let candidate = URL(string: "https://monitoring1.example.test:5665")!
        let presented = PresentedServerCertificate(
            endpoint: candidate,
            subject: "monitoring1.example.test",
            sha256Fingerprint: String(repeating: "AA:", count: 31) + "AA"
        )
        let harness = try await makeHarness(
            sourceCount: 1,
            script: SnapshotScript(),
            serverTrust: .disabled,
            presentedServerCertificateFetcher: { endpoint, proxy in
                XCTAssertEqual(endpoint, candidate)
                XCTAssertNil(proxy)
                return .fetched(presented)
            }
        )
        await harness.model.load()
        XCTAssertEqual(harness.model.serverTrustChoice, .disabled)
        harness.model.endpoint = candidate.absoluteString

        let fetched = await harness.model.fetchPresentedServerCertificate()
        harness.model.trustPresentedServerCertificate(try XCTUnwrap(fetched))

        XCTAssertEqual(fetched, presented)
        XCTAssertEqual(harness.model.endpoint, candidate.absoluteString)
        XCTAssertEqual(harness.model.serverTrustChoice, .pinnedCertificate)
        XCTAssertEqual(
            harness.model.pinnedServerCertificateSHA256,
            presented.sha256Fingerprint
        )
    }

    func testEndpointAuthorityChangeDiscardsPreviouslyStoredDisabledTrust() async throws {
        let harness = try await makeHarness(
            sourceCount: 1,
            script: SnapshotScript(),
            serverTrust: .disabled
        )
        await harness.model.load()
        XCTAssertEqual(harness.model.serverTrustChoice, .disabled)

        harness.model.endpoint = "https://other.example.test:5665/v1"

        XCTAssertEqual(harness.model.serverTrustChoice, .system)
    }

    func testEquivalentDefaultPortPreservesExplicitDisabledTrust() async throws {
        let harness = try await makeHarness(
            sourceCount: 1,
            script: SnapshotScript(),
            serverTrust: .disabled
        )
        await harness.model.load()

        harness.model.endpoint = "https://monitoring1.example.test:443/"

        XCTAssertEqual(harness.model.serverTrustChoice, .disabled)
    }

    func testCancellingConnectionTestClearsCheckingStatesWithoutTestingWeb() async throws {
        var didTestWeb = false
        let coordinator = AutomaticConnectionCoordinator { _, _, _ in
            didTestWeb = true
            return true
        }
        let script = SnapshotScript()
        let harness = try await makeHarness(
            sourceCount: 1,
            script: script,
            connectionCoordinator: coordinator
        )
        await harness.model.load()
        let sourceID = try XCTUnwrap(harness.model.selectedSourceID)
        await script.waitForConnectionCancellation(for: sourceID)
        let task = Task { await harness.model.testConnection() }
        try await waitForConnectionTests(1, sourceID: sourceID, script: script)

        task.cancel()
        await task.value

        XCTAssertFalse(harness.model.isTestingConnection)
        XCTAssertEqual(harness.model.selectedConnectionStatus, .init())
        XCTAssertFalse(didTestWeb)
        XCTAssertEqual(
            harness.model.activity,
            .failure("Der Verbindungstest wurde abgebrochen.")
        )
    }

    func testSelectingSourceLoadsItsIndependentFormAndStoredPasswordState() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 2, script: script)
        await harness.model.load()

        harness.model.name = "Unsaved"
        XCTAssertTrue(harness.model.hasUnsavedChanges)
        await harness.model.selectSource(id: harness.sources[1].id)

        XCTAssertEqual(harness.model.selectedSourceID, harness.sources[1].id)
        XCTAssertEqual(harness.model.name, "Source 2")
        XCTAssertEqual(harness.model.endpoint, harness.sources[1].endpoint.absoluteString)
        XCTAssertEqual(harness.model.username, "operator-2")
        XCTAssertTrue(harness.model.hasStoredCredentialSecret)
        XCTAssertFalse(harness.model.hasUnsavedChanges)
    }

    func testThrukAPIKeyCanBeSavedLoadedAndDeletedWithoutNetworkAccess() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("IssueLightThrukModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = SourceStore(fileURL: directory.appendingPathComponent("sources.json"))
        let vault = KeychainVault(keychainContext: testKeychain.context)
        let model = IssueLightModel(
            sourceStore: store,
            providerRegistry: .builtIn(),
            passwordVault: vault,
            identityCatalog: KeychainIdentityCatalog(accessContext: testKeychain.context),
            certificateCatalog: certificateCatalog(),
            startsAutomatically: false,
            localizationLocale: Locale(identifier: "de")
        )
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }

        model.beginAddingSource()
        model.selectedProviderID = ThrukProvider.id
        model.authenticationChoice = .apiKey
        model.name = "Thruk Production"
        model.endpoint = "https://monitoring.example.test/thruk/r/v1"
        model.username = "automation"
        model.credentialSecret = "test-only-api-key"
        model.isSourceEnabled = false
        await model.save()

        let persistedSources = try await store.load()
        let source = try XCTUnwrap(persistedSources.first)
        let scope = try APIKeyCredentialScope(source: source)
        addTeardownBlock {
            try? await vault.deleteAPIKey(for: scope)
        }
        let storedAPIKey = try await vault.apiKey(for: scope)
        let persistedConfiguration = try Data(
            contentsOf: directory.appendingPathComponent("sources.json")
        )
        XCTAssertEqual(source.authentication, .apiKey(username: "automation"))
        XCTAssertEqual(storedAPIKey, "test-only-api-key")
        XCTAssertFalse(
            String(decoding: persistedConfiguration, as: UTF8.self)
                .contains("test-only-api-key")
        )
        XCTAssertEqual(model.authenticationChoices, [.basic, .apiKey])
        XCTAssertTrue(model.hasStoredCredentialSecret)

        await model.selectSource(id: source.id)
        XCTAssertEqual(model.authenticationChoice, .apiKey)
        XCTAssertEqual(model.username, "automation")
        XCTAssertTrue(model.hasStoredCredentialSecret)

        await model.deleteSource()
        let deletedAPIKey = try await vault.apiKey(for: scope)
        XCTAssertNil(deletedAPIKey)
    }

    func testProviderAuthenticationChoicesAndIcingaNewSourceDefault() async throws {
        let model = IssueLightModel(
            sourceStore: nil,
            providerRegistry: .builtIn(),
            passwordVault: KeychainVault(keychainContext: testKeychain.context),
            identityCatalog: KeychainIdentityCatalog(accessContext: testKeychain.context),
            certificateCatalog: certificateCatalog(),
            startsAutomatically: false,
            localizationLocale: Locale(identifier: "en")
        )

        model.beginAddingSource()
        XCTAssertEqual(model.selectedProviderID, Icinga2Provider.id)
        XCTAssertFalse(model.apiUsernameIsRequired)
        XCTAssertTrue(model.isEndpointUsingTLS)
        XCTAssertFalse(model.suggestedSourceName.isEmpty)

        model.serverTrustChoice = .disabled
        model.endpoint = "http://icinga.internal:5665"
        XCTAssertFalse(model.isEndpointUsingTLS)
        XCTAssertEqual(model.serverTrustChoice, .system)
        model.endpoint = "https://icinga.internal:5665"
        XCTAssertTrue(model.isEndpointUsingTLS)

        model.selectedProviderID = CheckmkProvider.id
        XCTAssertEqual(model.authenticationChoices, [.apiKey])
        XCTAssertEqual(model.authenticationChoice, .apiKey)
        XCTAssertTrue(model.apiUsernameIsRequired)
        XCTAssertTrue(model.selectedAuthenticationSupportsActions)
        model.serverTrustChoice = .disabled
        model.endpoint = "http://monitoring.example.test/cmk"
        XCTAssertFalse(model.isEndpointUsingTLS)
        XCTAssertEqual(model.serverTrustChoice, .system)
        XCTAssertEqual(model.suggestedSourceName, "Monitoring")

        model.endpoint = "https://monitoring.example.test/cmk"
        XCTAssertTrue(model.isEndpointUsingTLS)

        model.selectedProviderID = NagiosCoreProvider.id
        XCTAssertEqual(model.authenticationChoices, [.basic])
        XCTAssertEqual(model.authenticationChoice, .basic)
        XCTAssertFalse(model.apiUsernameIsRequired)
        XCTAssertTrue(model.selectedAuthenticationSupportsActions)

        model.endpoint = "http://nagios.example.test/nagios"
        XCTAssertFalse(model.isEndpointUsingTLS)

        model.selectedProviderID = ThrukProvider.id
        XCTAssertEqual(model.authenticationChoices, [.basic, .apiKey])
        model.authenticationChoice = .basic
        XCTAssertFalse(model.apiUsernameIsRequired)
        XCTAssertFalse(model.selectedAuthenticationSupportsActions)
        model.authenticationChoice = .apiKey
        XCTAssertFalse(model.apiUsernameIsRequired)
        XCTAssertTrue(model.selectedAuthenticationSupportsActions)

        model.selectedProviderID = Icinga2Provider.id
        XCTAssertFalse(model.isEndpointUsingTLS)
    }

    func testAutomaticSSHHostUsesProviderEndpointDiscovery() async throws {
        let model = IssueLightModel(
            sourceStore: nil,
            providerRegistry: .builtIn(),
            passwordVault: KeychainVault(keychainContext: testKeychain.context),
            identityCatalog: KeychainIdentityCatalog(accessContext: testKeychain.context),
            certificateCatalog: certificateCatalog(),
            startsAutomatically: false
        )

        model.beginAddingSource()
        model.endpoint = "monitoring.internal:5665"
        XCTAssertEqual(model.automaticSSHTunnelHost, "monitoring.internal")

        model.selectedProviderID = CheckmkProvider.id
        model.endpoint = "https://checkmk.internal/site/check_mk/dashboard.py"
        XCTAssertEqual(model.automaticSSHTunnelHost, "checkmk.internal")
    }

    func testEffectiveProviderCandidateDeterminesWhetherTLSControlsAreRelevant() async throws {
        let registry = try ProviderRegistry([HTTPOnlyIcingaIdentifierProvider()])
        let model = IssueLightModel(
            sourceStore: nil,
            providerRegistry: registry,
            passwordVault: KeychainVault(keychainContext: testKeychain.context),
            identityCatalog: KeychainIdentityCatalog(accessContext: testKeychain.context),
            certificateCatalog: certificateCatalog(),
            startsAutomatically: false,
            localizationLocale: Locale(identifier: "en")
        )

        model.beginAddingSource()
        model.endpoint = "monitoring.example.test"

        XCTAssertFalse(model.isEndpointUsingTLS)
    }

    func testServerTrustErrorOffersCertificateReviewOnlyForTheBlockedEndpoint() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 1, script: script)
        await harness.model.load()
        let sourceID = try XCTUnwrap(harness.model.selectedSourceID)
        await script.enqueueConnectionResult(.failed(.serverTrust), for: sourceID)

        await harness.model.testConnection()

        guard case .serverTrustBlocked = harness.model.selectedConnectionStatus.api else {
            return XCTFail("Expected a server-trust failure")
        }
        XCTAssertTrue(harness.model.canReviewBlockedServerCertificate)

        harness.model.endpoint = "https://other.example.test"

        XCTAssertFalse(harness.model.canReviewBlockedServerCertificate)
    }

    func testServerTrustErrorOffersCertificateReviewWhenVerificationWasDisabled() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(
            sourceCount: 1,
            script: script,
            serverTrust: .disabled
        )
        await harness.model.load()
        let sourceID = try XCTUnwrap(harness.model.selectedSourceID)
        await script.enqueueConnectionResult(.failed(.serverTrust), for: sourceID)

        await harness.model.testConnection()

        guard case .serverTrustBlocked = harness.model.selectedConnectionStatus.api else {
            return XCTFail("Expected a server-trust failure")
        }
        XCTAssertTrue(harness.model.canReviewBlockedServerCertificate)
    }

    func testTLSHandshakeErrorDoesNotPretendCertificateReviewCanFixIt() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(
            sourceCount: 1,
            script: script,
            serverTrust: .disabled
        )
        await harness.model.load()
        let sourceID = try XCTUnwrap(harness.model.selectedSourceID)
        await script.enqueueConnectionResult(.failed(.tls), for: sourceID)

        await harness.model.testConnection()

        guard case .failed(let message) = harness.model.selectedConnectionStatus.api else {
            return XCTFail("Expected a TLS handshake failure")
        }
        XCTAssertEqual(message, "TLS-Handshake fehlgeschlagen. Prüfe API-Adresse und Port.")
        XCTAssertFalse(harness.model.canReviewBlockedServerCertificate)
    }

    func testRequiredClientCertificateDoesNotOfferServerTrustAction() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(
            sourceCount: 1,
            script: script,
            serverTrust: .disabled
        )
        await harness.model.load()
        let sourceID = try XCTUnwrap(harness.model.selectedSourceID)
        await script.enqueueConnectionResult(.failed(.clientCertificateRejected), for: sourceID)

        await harness.model.testConnection()

        guard case .failed(let message) = harness.model.selectedConnectionStatus.api else {
            return XCTFail("Expected a client-certificate failure")
        }
        XCTAssertEqual(message, "Client-Zertifikat fehlt oder wurde abgelehnt.")
        XCTAssertFalse(harness.model.canReviewBlockedServerCertificate)
    }

    func testConnectionTestShowsPrivateKeyApprovalFailure() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(sourceCount: 1, script: script)
        await harness.model.load()
        let sourceID = try XCTUnwrap(harness.model.selectedSourceID)
        await script.enqueueConnectionResult(.failed(.clientPrivateKeyApprovalRequired), for: sourceID)

        await harness.model.testConnection()

        let message = "macOS benötigt deine Freigabe für den privaten Schlüssel. Öffne die Quelle und starte „Verbindung testen“."
        XCTAssertEqual(harness.model.selectedConnectionStatus.api, .failed(message))
        XCTAssertEqual(harness.model.activity, .failure(message))
        XCTAssertEqual(harness.model.connectionAttempts.first?.outcome, message)
        XCTAssertFalse(harness.model.canReviewBlockedServerCertificate)
    }

    func testSelectingPinnedSourceLoadsReviewedFingerprint() async throws {
        let script = SnapshotScript()
        let fingerprint = String(repeating: "AA:", count: 31) + "AA"
        let harness = try await makeHarness(
            sourceCount: 1,
            script: script,
            serverTrust: .pinnedCertificate(sha256: fingerprint)
        )

        await harness.model.load()

        XCTAssertEqual(harness.model.serverTrustChoice, .pinnedCertificate)
        XCTAssertEqual(harness.model.pinnedServerCertificateSHA256, fingerprint)
        XCTAssertFalse(harness.model.hasUnsavedChanges)
    }

    func testSelectingServerCertificateCreatesPinAndMarksFormUnsaved() async throws {
        let harness = try await makeHarness(sourceCount: 1, script: SnapshotScript())
        await harness.model.load()

        XCTAssertTrue(harness.model.pinServerCertificate(at: serverCertificateFixtureURL))

        XCTAssertEqual(harness.model.serverTrustChoice, .pinnedCertificate)
        XCTAssertEqual(
            harness.model.pinnedServerCertificateSHA256,
            try ServerCertificateFingerprint.sha256(at: serverCertificateFixtureURL)
        )
        XCTAssertTrue(harness.model.hasUnsavedChanges)
    }

    func testAllDisabledSourcesRemainPausedAndPerformNoRefreshWork() async throws {
        let script = SnapshotScript()
        let harness = try await makeHarness(
            sourceCount: 2,
            script: script,
            disabledIndexes: [1, 2]
        )

        await harness.model.start()

        XCTAssertEqual(harness.model.refreshState, .disabled)
        XCTAssertFalse(harness.model.hasEnabledSource)
        XCTAssertEqual(harness.model.actionableIssues, [])
        for source in harness.sources {
            let metrics = await script.metrics(for: source.id)
            XCTAssertEqual(metrics.loads, 0)
        }
    }

    func testLiveIcingaRefreshesMultiplePersistedSourcesThroughAppModel() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpointValue = environment["ISSUELIGHT_LIVE_ICINGA_URL"],
              let endpoint = URL(string: endpointValue),
              let password = environment["ISSUELIGHT_ICINGA_BASIC_PASSWORD"],
              let certificatePath = environment["ISSUELIGHT_LIVE_ICINGA_CA_PATH"] else {
            if environment["ISSUELIGHT_REQUIRE_LIVE_ICINGA"] == "1" {
                XCTFail("The required live Icinga 2 environment is incomplete")
                return
            }
            throw XCTSkip("Live Icinga 2 environment is not configured")
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("IssueLightLiveModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let vault = KeychainVault(keychainContext: testKeychain.context)
        let certificateCatalog = KeychainServerCertificateCatalog(vault: vault)
        let certificate = try await certificateCatalog.importCertificate(
            at: URL(fileURLWithPath: certificatePath)
        )
        let web = environment["ISSUELIGHT_ICINGAWEB_PORT"]
            .flatMap { URL(string: "http://localhost:\($0)/icingaweb2") }
            .map { MonitoringWebConfiguration(baseURL: $0) }
        let sources = ["Live primary", "Live secondary"].map { name in
            MonitoringSource(
                name: name,
                providerID: Icinga2Provider.id,
                endpoint: endpoint,
                authentication: .basic(username: "issuelight-basic"),
                serverTrust: .customCertificate(certificateID: certificate.id),
                web: web
            )
        }
        let store = SourceStore(fileURL: directory.appendingPathComponent("sources.json"))
        let scopes = try sources.map(BasicCredentialScope.init(source:))
        addTeardownBlock {
            for scope in scopes {
                try? await vault.deletePassword(for: scope)
            }
            try? await certificateCatalog.deleteCertificate(id: certificate.id)
            try? FileManager.default.removeItem(at: directory)
        }
        _ = try await store.save(sources)
        for scope in scopes {
            try await vault.store(password, for: scope)
        }
        let model = IssueLightModel(
            sourceStore: store,
            providerRegistry: .builtIn(),
            passwordVault: vault,
            identityCatalog: KeychainIdentityCatalog(accessContext: testKeychain.context),
            certificateCatalog: certificateCatalog,
            startsAutomatically: false
        )

        await model.start()

        XCTAssertEqual(model.refreshState, .current)
        XCTAssertEqual(Set(model.snapshots.keys), Set(sources.map(\.id)))
        for source in sources {
            let snapshot = try XCTUnwrap(model.snapshots[source.id])
            XCTAssertEqual(snapshot.issues.count, 2)
            XCTAssertTrue(snapshot.issues.contains {
                $0.kind == .host && $0.hostName == "down-host" && $0.severity == .critical
            })
            XCTAssertTrue(snapshot.issues.contains {
                $0.kind == .service
                    && $0.hostName == "down-host"
                    && $0.serviceName == "cascaded-service"
            })
        }

        let previous = try XCTUnwrap(model.snapshots[sources[0].id])
        try await vault.store("wrong-fixture-password", for: scopes[0])
        let refresh = try XCTUnwrap(model.refresh())
        await refresh.value

        XCTAssertEqual(model.snapshots[sources[0].id], previous)
        XCTAssertEqual(model.refreshStates[sources[1].id], .current)
        XCTAssertEqual(model.failedSources.map(\.source.id), [sources[0].id])
        XCTAssertTrue(model.hasPartialRefreshFailure)

        // A failed manual check must stop contributing feedback once the stored connection works again.
        await model.testConnection()
        guard case .failure = model.activity else { return XCTFail("Expected the API to reject the test credentials") }
        try await vault.store(password, for: scopes[0])
        await model.refresh(sourceID: sources[0].id)?.value

        XCTAssertEqual(model.refreshState, .current)
        XCTAssertTrue(model.failedSources.isEmpty)
        XCTAssertEqual(model.selectedConnectionStatus.api, .direct)
        XCTAssertEqual(model.activity, .idle)
        XCTAssertTrue(model.connectionAttempts.isEmpty)
    }

    private func makeHarness(
        sourceCount: Int,
        script: SnapshotScript,
        disabledIndexes: Set<Int> = [],
        serverTrust: ServerTrustConfiguration = .system,
        certificateCatalog: KeychainServerCertificateCatalog? = nil,
        connectionCoordinator: AutomaticConnectionCoordinator? = nil,
        presentedServerCertificateFetcher: @escaping (
            URL,
            ProviderSOCKSProxy?
        ) async -> PresentedServerCertificateResult = { _, _ in .failed(.unreachable) }
    ) async throws -> ModelHarness {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("IssueLightModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sources = (1...sourceCount).map { index in
            MonitoringSource(
                name: "Source \(index)",
                providerID: TestProvider.id,
                endpoint: URL(string: "https://monitoring\(index).example.test")!,
                isEnabled: !disabledIndexes.contains(index),
                authentication: .basic(username: "operator-\(index)"),
                serverTrust: serverTrust
            )
        }
        let store = SourceStore(fileURL: directory.appendingPathComponent("sources.json"))
        _ = try await store.save(sources)
        let vault = KeychainVault(keychainContext: testKeychain.context)
        let scopes = try sources.map(BasicCredentialScope.init(source:))
        for (index, scope) in scopes.enumerated() {
            try await vault.store("test-only-password-\(index + 1)", for: scope)
        }
        addTeardownBlock {
            for scope in scopes {
                try? await vault.deletePassword(for: scope)
            }
            try? FileManager.default.removeItem(at: directory)
        }
        let registry = try ProviderRegistry([TestProvider(script: script)])
        let resolvedCertificateCatalog = certificateCatalog ?? self.certificateCatalog()
        let model = IssueLightModel(
            sourceStore: store,
            providerRegistry: registry,
            passwordVault: vault,
            identityCatalog: KeychainIdentityCatalog(accessContext: testKeychain.context),
            certificateCatalog: resolvedCertificateCatalog,
            connectionCoordinator: connectionCoordinator,
            presentedServerCertificateFetcher: presentedServerCertificateFetcher,
            startsAutomatically: false,
            localizationLocale: Locale(identifier: "de")
        )
        return ModelHarness(
            model: model,
            sources: sources,
            store: store,
            vault: vault,
            scopes: scopes
        )
    }

    private var serverCertificateFixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(
                "Packages/IssueLightCore/Tests/IssueLightCoreTests/Fixtures/issuelight-test-root.crt"
            )
    }

    private func certificateCatalog(scope: String = UUID().uuidString) -> KeychainServerCertificateCatalog {
        KeychainServerCertificateCatalog(vault: KeychainVault(
            bundleIdentifier: "berlin.yuna.issuelight.model-tests.\(scope)",
            keychainContext: testKeychain.context
        ))
    }

    private func snapshot(
        source: MonitoringSource,
        observedAt: TimeInterval,
        summary: String,
        severity: MonitoringSeverity = .critical
    ) -> MonitoringSnapshot {
        MonitoringSnapshot(
            sourceID: source.id,
            observedAt: Date(timeIntervalSince1970: observedAt),
            issues: [
                MonitoringIssue(
                    sourceID: source.id,
                    nativeID: "host-\(source.id.uuidString)",
                    kind: .host,
                    hostName: "host-1",
                    serviceName: nil,
                    displayName: "Host 1",
                    severity: severity,
                    summary: summary,
                    isAcknowledged: false,
                    isInDowntime: false
                ),
            ]
        )
    }

    private func waitForLoads(_ expected: Int, sourceID: UUID, script: SnapshotScript) async throws {
        for _ in 0..<200 {
            if await script.metrics(for: sourceID).loads >= expected {
                return
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw ModelTestError.timeout
    }

    private func waitForConnectionTests(
        _ expected: Int,
        sourceID: UUID,
        script: SnapshotScript
    ) async throws {
        for _ in 0..<200 {
            if await script.connectionTests(for: sourceID) >= expected {
                return
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw ModelTestError.timeout
    }
}

private struct ModelHarness {
    let model: IssueLightModel
    let sources: [MonitoringSource]
    let store: SourceStore
    let vault: KeychainVault
    let scopes: [BasicCredentialScope]
}

private struct TestProvider: MonitoringProvider {
    static let id = ProviderID(rawValue: "model-test")

    let script: SnapshotScript
    let descriptor = ProviderDescriptor(
        id: TestProvider.id,
        displayName: "Model Test",
        capabilities: ProviderCapabilities(
            authenticationMethods: [.basic],
            serverTrustMethods: [.system, .customCertificate, .pinnedCertificate, .disabled],
            actions: [.recheck, .acknowledge, .scheduleDowntime]
        )
    )

    func endpointCandidates(from hint: String) -> [URL] {
        if hint == "monitoring-discovery.example.test/v2/" {
            return [URL(string: "https://monitoring-discovery.example.test:5665")!]
        }
        if hint == "monitoring1.example.test:auto" {
            return [
                URL(string: "https://monitoring1.example.test:5665")!,
                URL(string: "https://monitoring1.example.test")!,
            ]
        }
        if hint == "http://monitoring1.example.test:5665" {
            return [
                URL(string: "https://monitoring1.example.test:5665")!,
                URL(string: "http://monitoring1.example.test:5665")!,
            ]
        }
        let value = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let url = URL(string: value) else { return [] }
        return [url]
    }

    func validate(_ source: MonitoringSource) -> [SourceValidationIssue] {
        MonitoringSourceValidator.validateSharedFields(source)
    }

    func testConnection(
        to source: MonitoringSource,
        access: ProviderAccess
    ) async -> ConnectionTestResult {
        await script.testConnection(source: source)
    }

    func loadSnapshot(
        from source: MonitoringSource,
        access: ProviderAccess
    ) async -> SnapshotLoadResult {
        await script.load(sourceID: source.id)
    }

    func perform(
        _ action: MonitoringAction,
        on issue: MonitoringIssue,
        from source: MonitoringSource,
        access: ProviderAccess
    ) async -> MonitoringActionResult {
        await script.perform(action, sourceID: source.id)
    }

    func webURL(for issue: MonitoringIssue, from source: MonitoringSource) -> URL? {
        Icinga2Provider().webURL(for: issue, from: source)
    }

    func defaultWebBaseURL(for source: MonitoringSource) -> URL? {
        URL(string: "https://\(source.endpoint.host ?? "monitoring.example.test")/icingaweb2")
    }
}

private struct HTTPOnlyIcingaIdentifierProvider: MonitoringProvider {
    let descriptor = ProviderDescriptor(
        id: Icinga2Provider.id,
        displayName: "HTTP Test Provider",
        capabilities: ProviderCapabilities(
            authenticationMethods: [.basic],
            serverTrustMethods: [.system, .disabled]
        )
    )

    func endpointCandidates(from hint: String) -> [URL] {
        let host = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return [] }
        return [URL(string: "http://\(host)")!]
    }

    func validate(_ source: MonitoringSource) -> [SourceValidationIssue] {
        MonitoringSourceValidator.validateSharedFields(source)
    }

    func testConnection(
        to source: MonitoringSource,
        access: ProviderAccess
    ) async -> ConnectionTestResult {
        .connected
    }

    func loadSnapshot(
        from source: MonitoringSource,
        access: ProviderAccess
    ) async -> SnapshotLoadResult {
        .loaded(MonitoringSnapshot(sourceID: source.id, observedAt: Date(), issues: []))
    }
}

private actor SnapshotScript {
    enum Behavior: Sendable {
        case result(SnapshotLoadResult)
        case waitForCancellation
    }

    private var behaviors: [UUID: [Behavior]] = [:]
    private var loadCounts: [UUID: Int] = [:]
    private var cancellationCounts: [UUID: Int] = [:]
    private var actionResults: [UUID: [MonitoringActionResult]] = [:]
    private var performedActions: [UUID: [MonitoringAction]] = [:]
    private var connectionCancellationSourceIDs: Set<UUID> = []
    private var connectionTestCounts: [UUID: Int] = [:]
    private var connectionTrusts: [UUID: [ServerTrustConfiguration]] = [:]
    private var connectionResults: [UUID: [ConnectionTestResult]] = [:]

    func waitForConnectionCancellation(for sourceID: UUID) {
        connectionCancellationSourceIDs.insert(sourceID)
    }

    func testConnection(source: MonitoringSource) async -> ConnectionTestResult {
        connectionTestCounts[source.id, default: 0] += 1
        connectionTrusts[source.id, default: []].append(source.serverTrust)
        if !connectionResults[source.id, default: []].isEmpty {
            return connectionResults[source.id, default: []].removeFirst()
        }
        guard connectionCancellationSourceIDs.contains(source.id) else {
            return .connected
        }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return .failed(.cancelled)
    }

    func connectionTests(for sourceID: UUID) -> Int {
        connectionTestCounts[sourceID, default: 0]
    }

    func lastConnectionTrust(for sourceID: UUID) -> ServerTrustConfiguration? {
        connectionTrusts[sourceID]?.last
    }

    func enqueueConnectionResult(_ result: ConnectionTestResult, for sourceID: UUID) {
        connectionResults[sourceID, default: []].append(result)
    }

    func enqueue(_ behavior: Behavior, for sourceID: UUID) {
        behaviors[sourceID, default: []].append(behavior)
    }

    func enqueueActionResult(_ result: MonitoringActionResult, for sourceID: UUID) {
        actionResults[sourceID, default: []].append(result)
    }

    func perform(_ action: MonitoringAction, sourceID: UUID) -> MonitoringActionResult {
        performedActions[sourceID, default: []].append(action)
        guard !actionResults[sourceID, default: []].isEmpty else {
            return .rejected("Missing test action result")
        }
        return actionResults[sourceID, default: []].removeFirst()
    }

    func actions(for sourceID: UUID) -> [MonitoringAction] {
        performedActions[sourceID, default: []]
    }

    func load(sourceID: UUID) async -> SnapshotLoadResult {
        loadCounts[sourceID, default: 0] += 1
        guard !behaviors[sourceID, default: []].isEmpty else {
            return .failed(.incompatibleResponse)
        }
        switch behaviors[sourceID, default: []].removeFirst() {
        case .result(let result):
            return result
        case .waitForCancellation:
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            cancellationCounts[sourceID, default: 0] += 1
            return .failed(.cancelled)
        }
    }

    func metrics(for sourceID: UUID) -> (loads: Int, cancellations: Int) {
        (loadCounts[sourceID, default: 0], cancellationCounts[sourceID, default: 0])
    }
}

private enum ModelTestError: Error {
    case timeout
}
