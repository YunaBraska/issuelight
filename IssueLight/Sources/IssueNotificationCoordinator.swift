import AppKit
import Combine
import Foundation
import IssueLightCore
import UserNotifications

enum IssueNotificationPolicy: String, CaseIterable, Codable, Sendable {
    case disabled
    case criticalOnly
    case warningAndCritical
    case allAttentionStates

    func includes(_ severity: MonitoringSeverity) -> Bool {
        switch self {
        case .disabled:
            return false
        case .criticalOnly:
            return severity == .critical
        case .warningAndCritical:
            return severity == .warning || severity == .critical
        case .allAttentionStates:
            return severity != .pending
        }
    }

    func displayName(locale: Locale) -> String {
        switch self {
        case .disabled:
            return AppLocalization.string("Aus", locale: locale)
        case .criticalOnly:
            return AppLocalization.string("Nur kritisch", locale: locale)
        case .warningAndCritical:
            return AppLocalization.string("Warnungen und kritisch", locale: locale)
        case .allAttentionStates:
            return AppLocalization.string("Alle Zustände", locale: locale)
        }
    }
}

@MainActor
final class IssueNotificationPolicyStore: ObservableObject {
    @Published private(set) var policies: [UUID: IssueNotificationPolicy]

    private let defaults: UserDefaults
    private let key = "issueNotificationPolicies"
    private let desktopNotificationsKey = "desktopNotificationsRequested"

    var desktopNotificationsRequested: Bool {
        get {
            // Before the switch existed, the macOS permission was the global preference.
            defaults.object(forKey: desktopNotificationsKey) as? Bool ?? true
        }
        set { defaults.set(newValue, forKey: desktopNotificationsKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        policies = Dictionary(
            uniqueKeysWithValues: stored.compactMap { identifier, rawValue in
                guard let sourceID = UUID(uuidString: identifier),
                      let policy = IssueNotificationPolicy(rawValue: rawValue) else {
                    return nil
                }
                return (sourceID, policy)
            }
        )
    }

    func policy(for sourceID: UUID) -> IssueNotificationPolicy {
        policies[sourceID] ?? .allAttentionStates
    }

    func set(_ policy: IssueNotificationPolicy, for sourceID: UUID) {
        guard self.policy(for: sourceID) != policy else { return }
        policies[sourceID] = policy == .allAttentionStates ? nil : policy
        persist()
    }

    func reconcile(sourceIDs: Set<UUID>) {
        let retained = policies.filter { sourceIDs.contains($0.key) }
        guard retained != policies else { return }
        policies = retained
        persist()
    }

    private func persist() {
        defaults.set(
            Dictionary(
                uniqueKeysWithValues: policies.map {
                    ($0.key.uuidString.lowercased(), $0.value.rawValue)
                }
            ),
            forKey: key
        )
    }
}

struct IssueNotificationSummary: Equatable {
    let identifier: String
    let issueCount: Int
    let issueForNavigation: MonitoringIssue
}

struct IssueNotificationPlan: Equatable {
    let summary: IssueNotificationSummary?
    let removesDeliveredSummary: Bool
}

enum IssueChanges {
    static func confirmedIssues(_ actionableIssues: [MonitoringIssue]) -> [MonitoringIssue] {
        actionableIssues.filter { $0.severity != .pending && $0.activity.isSoftState != true }
    }

    static func severities(of issues: [MonitoringIssue]) -> [String: MonitoringSeverity] {
        Dictionary(issues.map { ($0.id, $0.severity) }, uniquingKeysWith: max)
    }

    static func newOrEscalated(
        _ issues: [MonitoringIssue], comparedTo previous: [String: MonitoringSeverity]
    ) -> [MonitoringIssue] {
        issues.filter { issue in
            previous[issue.id].map { issue.severity > $0 } ?? true
        }
    }
}

struct IssueNotificationPlanner {
    private struct SourceState {
        var eligibleSeverities: [String: MonitoringSeverity]
        var summarizedSeverities: [String: MonitoringSeverity] = [:]
        var policy: IssueNotificationPolicy
        var sourceFilter: SourceIssueFilter?
    }

    private var states: [UUID: SourceState] = [:]

    mutating func update(
        sourceID: UUID,
        actionableIssues: [MonitoringIssue],
        policy: IssueNotificationPolicy,
        sourceFilter: SourceIssueFilter? = nil
    ) -> IssueNotificationPlan {
        let identifier = Self.identifier(for: sourceID)
        if policy == .disabled {
            let removesSummary = reset(sourceID: sourceID)
            return IssueNotificationPlan(summary: nil, removesDeliveredSummary: removesSummary)
        }

        let confirmed = IssueChanges.confirmedIssues(actionableIssues)
            .filter { policy.includes($0.severity) }
        let eligibleIssues = sourceFilter?.retainingVisibleIssues(confirmed) ?? confirmed
        let eligibleSeverities = IssueChanges.severities(of: eligibleIssues)
        guard var state = states[sourceID] else {
            states[sourceID] = SourceState(
                eligibleSeverities: eligibleSeverities,
                policy: policy,
                sourceFilter: sourceFilter
            )
            return IssueNotificationPlan(summary: nil, removesDeliveredSummary: false)
        }

        if state.policy != policy {
            let removesSummary = !state.summarizedSeverities.isEmpty
            states[sourceID] = SourceState(
                eligibleSeverities: eligibleSeverities,
                policy: policy,
                sourceFilter: sourceFilter
            )
            return IssueNotificationPlan(summary: nil, removesDeliveredSummary: removesSummary)
        }

        let changedIssues = state.sourceFilter == sourceFilter
            ? IssueChanges.newOrEscalated(eligibleIssues, comparedTo: state.eligibleSeverities)
            : []
        state.sourceFilter = sourceFilter
        state.eligibleSeverities = eligibleSeverities
        guard let navigationIssue = changedIssues.min(by: Self.issueOrder) else {
            let removesSummary = state.summarizedSeverities.contains { id, severity in
                eligibleSeverities[id] != severity
            }
            if removesSummary { state.summarizedSeverities = [:] }
            states[sourceID] = state
            return IssueNotificationPlan(summary: nil, removesDeliveredSummary: removesSummary)
        }

        state.summarizedSeverities = IssueChanges.severities(of: changedIssues)
        states[sourceID] = state
        return IssueNotificationPlan(
            summary: IssueNotificationSummary(
                identifier: identifier,
                issueCount: changedIssues.count,
                issueForNavigation: navigationIssue
            ),
            removesDeliveredSummary: false
        )
    }

    mutating func reset(sourceID: UUID) -> Bool {
        guard let removed = states.removeValue(forKey: sourceID) else { return false }
        return !removed.summarizedSeverities.isEmpty
    }

    mutating func reconcile(sourceIDs: Set<UUID>) -> [String] {
        let removedSourceIDs = states.keys.filter { !sourceIDs.contains($0) }
        return removedSourceIDs.compactMap { sourceID in
            reset(sourceID: sourceID) ? Self.identifier(for: sourceID) : nil
        }
    }

    static func identifier(for sourceID: UUID) -> String {
        "issuelight.source.\(sourceID.uuidString.lowercased())"
    }

    private static func issueOrder(_ lhs: MonitoringIssue, _ rhs: MonitoringIssue) -> Bool {
        if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
        return lhs.id.localizedCaseInsensitiveCompare(rhs.id) == .orderedAscending
    }
}

enum IssueNotificationAuthorization: Equatable {
    case notDetermined
    case authorized
    case denied
}

struct IssueNotificationContent: Equatable {
    let identifier: String
    let title: String
    let subtitle: String
    let body: String
    let threadIdentifier: String
}

@MainActor
protocol IssueNotificationCenterClient: AnyObject {
    func setResponseHandler(_ handler: @escaping @MainActor (String) -> Void)
    func currentAuthorization() async -> IssueNotificationAuthorization
    func requestAuthorization() async -> IssueNotificationAuthorization
    func openNotificationSettings()
    func deliver(_ content: IssueNotificationContent) async throws
    func remove(identifier: String)
    func removeAll()
}

@MainActor
final class SystemIssueNotificationCenter: NSObject, IssueNotificationCenterClient,
    UNUserNotificationCenterDelegate {
    private let center: UNUserNotificationCenter
    private var responseHandler: (@MainActor (String) -> Void)?

    override init() {
        center = .current()
        super.init()
        center.delegate = self
    }

    func setResponseHandler(_ handler: @escaping @MainActor (String) -> Void) {
        responseHandler = handler
    }

    func currentAuthorization() async -> IssueNotificationAuthorization {
        let settings = await center.notificationSettings()
        return Self.authorization(from: settings.authorizationStatus)
    }

    func requestAuthorization() async -> IssueNotificationAuthorization {
        _ = try? await center.requestAuthorization(options: [.alert])
        return await currentAuthorization()
    }

    func openNotificationSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
    }

    func deliver(_ content: IssueNotificationContent) async throws {
        let notification = UNMutableNotificationContent()
        notification.title = content.title
        notification.subtitle = content.subtitle
        notification.body = content.body
        notification.threadIdentifier = content.threadIdentifier
        notification.interruptionLevel = .active
        try await center.add(
            UNNotificationRequest(
                identifier: content.identifier,
                content: notification,
                trigger: nil
            )
        )
    }

    func remove(identifier: String) {
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    func removeAll() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else {
            completionHandler()
            return
        }
        let identifier = response.notification.request.identifier
        Task { @MainActor [weak self] in
            self?.responseHandler?(identifier)
            completionHandler()
        }
    }

    private static func authorization(
        from status: UNAuthorizationStatus
    ) -> IssueNotificationAuthorization {
        switch status {
        case .notDetermined:
            return .notDetermined
        case .authorized, .provisional, .ephemeral:
            return .authorized
        case .denied:
            return .denied
        @unknown default:
            return .denied
        }
    }
}

@MainActor
final class IssueNotificationCoordinator: ObservableObject {
    @Published private(set) var authorization = IssueNotificationAuthorization.notDetermined
    @Published private(set) var isEnablingDesktopNotifications = false
    @Published private var desktopNotificationsRequested: Bool {
        didSet { policyStore.desktopNotificationsRequested = desktopNotificationsRequested }
    }
    let policyStore: IssueNotificationPolicyStore

    var desktopNotificationsEnabled: Bool {
        desktopNotificationsRequested && authorization == .authorized
    }

    var needsDesktopNotificationPermission: Bool {
        desktopNotificationsRequested && authorization == .denied
    }

    private let notificationCenter: IssueNotificationCenterClient
    private var authorizationCheck = UUID()
    private var deliverySession = UUID()
    private var planner = IssueNotificationPlanner()
    private var sourceObservation: AnyCancellable?
    private var snapshotObservation: AnyCancellable?
    private var sourceLoadObservation: AnyCancellable?
    private var sources: [MonitoringSource] = []
    private var snapshots: [UUID: MonitoringSnapshot] = [:]
    private var sourceListIsAuthoritative = false
    private var navigationURL: (MonitoringIssue) -> URL? = { _ in nil }
    private var locale: Locale
    private var pendingWork: Task<Void, Never>?
    private var pendingNavigationWork: Task<Void, Never>?
    private var notificationTargets: [String: (sourceID: UUID, url: URL)] = [:]
    private var navigationTarget: (UUID, URL) -> IssueWebTarget? = { _, _ in nil }
    private var openWeb: (IssueWebTarget) async -> Void = { _ in }

    init(
        policyStore: IssueNotificationPolicyStore? = nil,
        notificationCenter: IssueNotificationCenterClient? = nil,
        locale: Locale
    ) {
        let policyStore = policyStore ?? IssueNotificationPolicyStore()
        self.policyStore = policyStore
        desktopNotificationsRequested = policyStore.desktopNotificationsRequested
        self.notificationCenter = notificationCenter ?? SystemIssueNotificationCenter()
        self.locale = locale
        self.notificationCenter.setResponseHandler { [weak self] identifier in
            self?.openNotification(identifier: identifier)
        }
    }

    func configureNavigation(
        issueURL: @escaping (MonitoringIssue) -> URL?,
        target: @escaping (UUID, URL) -> IssueWebTarget?,
        open: @escaping (IssueWebTarget) async -> Void
    ) {
        navigationURL = issueURL
        navigationTarget = target
        openWeb = open
    }

    func observe(_ model: IssueLightModel) {
        sourceObservation = model.$sources.sink { [weak self] sources in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.sources = sources
                self.update(
                    sources: sources,
                    snapshots: self.snapshots,
                    isAuthoritative: self.sourceListIsAuthoritative
                )
            }
        }
        snapshotObservation = model.$snapshots.sink { [weak self] snapshots in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.snapshots = snapshots
                self.update(
                    sources: self.sources,
                    snapshots: snapshots,
                    isAuthoritative: self.sourceListIsAuthoritative
                )
            }
        }
        sourceLoadObservation = model.$hasLoadedSources.sink { [weak self] hasLoadedSources in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.sourceListIsAuthoritative = hasLoadedSources
                self.update(
                    sources: self.sources,
                    snapshots: self.snapshots,
                    isAuthoritative: hasLoadedSources
                )
            }
        }
    }

    func setLocale(_ locale: Locale) {
        self.locale = locale
    }

    func refreshAuthorizationStatus() async {
        guard !isEnablingDesktopNotifications else { return }
        let check = UUID()
        authorizationCheck = check
        let status = await notificationCenter.currentAuthorization()
        guard authorizationCheck == check else { return }
        updateAuthorization(status)
    }

    func prepareForSession() async {
        notificationTargets.removeAll()
        notificationCenter.removeAll()
        await refreshAuthorizationStatus()
    }

    func setDesktopNotificationsEnabled(_ enabled: Bool) async {
        guard !isEnablingDesktopNotifications else { return }
        guard enabled else {
            desktopNotificationsRequested = false
            clearNotifications()
            return
        }

        isEnablingDesktopNotifications = true
        authorizationCheck = UUID()
        defer { isEnablingDesktopNotifications = false }

        let current = await notificationCenter.currentAuthorization()
        let status = current == .notDetermined ? await notificationCenter.requestAuthorization() : current
        updateAuthorization(status)
        desktopNotificationsRequested = true
        if status != .authorized {
            notificationCenter.openNotificationSettings()
        }
    }

    private func updateAuthorization(_ status: IssueNotificationAuthorization) {
        guard status != authorization else { return }
        let wasEnabled = desktopNotificationsEnabled
        authorization = status
        if wasEnabled && !desktopNotificationsEnabled {
            clearNotifications()
        }
    }

    private func clearNotifications() {
        deliverySession = UUID()
        notificationTargets.removeAll()
        let previousWork = pendingWork
        pendingWork = Task { [notificationCenter] in
            // An in-flight system request must finish before its notification can be cleared.
            await previousWork?.value
            notificationCenter.removeAll()
        }
    }

    func setPolicy(_ policy: IssueNotificationPolicy, for sourceID: UUID) async {
        if planner.reset(sourceID: sourceID) {
            let identifier = IssueNotificationPlanner.identifier(for: sourceID)
            notificationTargets[identifier] = nil
            notificationCenter.remove(identifier: identifier)
        }
        policyStore.set(policy, for: sourceID)
        update(
            sources: sources,
            snapshots: snapshots,
            isAuthoritative: sourceListIsAuthoritative
        )
    }

    func update(
        sources: [MonitoringSource],
        snapshots: [UUID: MonitoringSnapshot],
        isAuthoritative: Bool = true
    ) {
        self.sources = sources
        self.snapshots = snapshots
        let sourceIDs = Set(sources.map(\.id))
        if isAuthoritative {
            policyStore.reconcile(sourceIDs: sourceIDs)
        }
        let removedIdentifiers = isAuthoritative
            ? planner.reconcile(sourceIDs: sourceIDs)
            : []
        var contents: [IssueNotificationContent] = []
        var identifiersToRemove = removedIdentifiers

        for source in sources {
            let policy = source.isEnabled ? policyStore.policy(for: source.id) : .disabled
            guard let snapshot = snapshots[source.id] else {
                if policy == .disabled,
                   planner.reset(sourceID: source.id) {
                    identifiersToRemove.append(IssueNotificationPlanner.identifier(for: source.id))
                }
                continue
            }
            let plan = planner.update(
                sourceID: source.id,
                actionableIssues: snapshot.actionableIssues,
                policy: policy,
                sourceFilter: source.issueFilter
            )
            if plan.removesDeliveredSummary {
                identifiersToRemove.append(IssueNotificationPlanner.identifier(for: source.id))
            }
            if let summary = plan.summary,
               desktopNotificationsEnabled {
                contents.append(content(for: summary, source: source))
            }
        }

        guard !identifiersToRemove.isEmpty || !contents.isEmpty else { return }
        for identifier in identifiersToRemove {
            notificationTargets[identifier] = nil
        }
        let previousWork = pendingWork
        let session = deliverySession
        pendingWork = Task { [weak self, notificationCenter] in
            await previousWork?.value
            guard !Task.isCancelled else { return }
            for identifier in Set(identifiersToRemove) {
                notificationCenter.remove(identifier: identifier)
            }
            for content in contents {
                guard self?.deliverySession == session else { return }
                try? await notificationCenter.deliver(content)
            }
        }
    }

    func waitForPendingWork() async {
        await pendingWork?.value
        await pendingNavigationWork?.value
    }

    private func content(
        for summary: IssueNotificationSummary,
        source: MonitoringSource
    ) -> IssueNotificationContent {
        let issue = summary.issueForNavigation
        if let url = navigationURL(issue) {
            notificationTargets[summary.identifier] = (source.id, url)
        } else {
            notificationTargets[summary.identifier] = nil
        }
        let state = IssueFilterState(issue).localizedName(locale: locale)
        let subtitle = [state, issue.kind == .service ? issue.displayName : nil, source.name]
            .compactMap { $0 }
            .joined(separator: " · ")
        var body = issue.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if summary.issueCount > 1 {
            let count = AppLocalization.string("\(summary.issueCount) neue Monitoring-Probleme", locale: locale)
            body = body.isEmpty ? count : "\(body)\n\(count)"
        }
        return IssueNotificationContent(
            identifier: summary.identifier,
            title: issue.hostName.isEmpty ? issue.displayName : issue.hostName,
            subtitle: subtitle,
            body: body,
            threadIdentifier: summary.identifier
        )
    }

    private func openNotification(identifier: String) {
        guard let storedTarget = notificationTargets[identifier] else { return }
        let sourceID = storedTarget.sourceID
        let url = storedTarget.url
        guard let target = navigationTarget(sourceID, url) else { return }
        let previousWork = pendingNavigationWork
        pendingNavigationWork = Task { [openWeb] in
            await previousWork?.value
            guard !Task.isCancelled else { return }
            await openWeb(target)
        }
    }
}
