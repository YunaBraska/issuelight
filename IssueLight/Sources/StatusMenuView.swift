import AppKit
import Combine
import SwiftUI
import IssueLightCore

@MainActor
final class MenuBarPulse: ObservableObject {
    struct Frame: Equatable {
        let severity: MonitoringSeverity
        let opacity: Double
    }

    @Published private(set) var frame: Frame?
    private var observation: AnyCancellable?
    private var fade: Task<Void, Never>?

    func observe(
        _ model: IssueLightModel,
        filters: PanelFilterSettings,
        reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        observation = model.menuBarEvents.sink { [weak self, weak model] event in
            MainActor.assumeIsolated {
                guard let self, let model else { return }
                let severity: MonitoringSeverity?
                switch event {
                case .unavailableSource(let sourceID):
                    severity = filters.selectedSourceID == nil || filters.selectedSourceID == sourceID ? .unknown : nil
                case .issues(let issues):
                    let visibleIDs = Set(model.displayedIssues(
                        includeSourceExclusions: filters.includesSourceExclusions,
                        overrideFor: filters.selectedSourceID
                    ).lazy.filter { $0.requiresAttention && filters.includesHost($0) }.map(\.id))
                    severity = issues.lazy.filter { visibleIDs.contains($0.id) }.map(\.severity).max()
                }
                if let severity { self.flash(severity, reduceMotion: reduceMotion()) }
            }
        }
    }

    func flash(_ severity: MonitoringSeverity, reduceMotion: Bool) {
        let severity = max(severity, frame?.severity ?? severity)
        fade?.cancel()
        frame = Frame(severity: severity, opacity: 0.6)
        fade = Task { [weak self] in
            do {
                if reduceMotion {
                    try await Task.sleep(for: .milliseconds(750))
                } else {
                    try await Task.sleep(for: .milliseconds(300))
                    for step in (1..<16).reversed() {
                        try await Task.sleep(for: .milliseconds(60))
                        self?.frame = Frame(severity: severity, opacity: 0.6 * Double(step) / 16)
                    }
                }
                self?.frame = nil
            } catch {
                return
            }
        }
    }

    deinit { fade?.cancel() }
}

struct StatusMenuLabel: View {
    let counts: MenuBarIssueCounts
    let accessibilityText: String
    @ObservedObject var pulse: MenuBarPulse = MenuBarPulse()
    var palette = PanelPalette()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if counts.compactText.isEmpty {
                Image("MenuBarLighthouse", bundle: IssueLightResources.bundle)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 17, height: 17)
            } else if let frame = pulse.frame {
                Image(nsImage: pulseImage(frame))
            } else {
                Text(verbatim: counts.compactText)
                    .monospacedDigit()
            }
        }
        .accessibilityLabel(accessibilityText)
    }

    // The menu bar receives an image so the tint survives conversion to an AppKit status item.
    private func pulseImage(_ frame: MenuBarPulse.Frame) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        let color = NSColor(palette.color(for: frame.severity))
        let background: NSColor = colorScheme == .dark ? .black : .white
        let composited = background.blended(withFraction: frame.opacity, of: color)?.usingColorSpace(.sRGB)
        let luminance = composited.map { rgb -> Double in
            let linear = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map {
                $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let foreground: NSColor = (luminance ?? (colorScheme == .dark ? 0 : 1)) < 0.18 ? .white : .black
        let text = NSAttributedString(string: counts.compactText, attributes: [.font: font, .foregroundColor: foreground])
        let textSize = text.size()
        let size = NSSize(width: textSize.width, height: max(17, ceil(textSize.height)))
        let tint = color.withAlphaComponent(frame.opacity)
        return NSImage(size: size, flipped: false) { rect in
            tint.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            text.draw(at: NSPoint(x: (rect.width - textSize.width) / 2, y: (rect.height - textSize.height) / 2))
            return true
        }
    }
}

struct MenuBarIssueCounts: Equatable {
    let critical: Int
    let warning: Int
    let unknown: Int
    let down: Int
    let pending: Int

    init(issues: [MonitoringIssue], unavailableSourceCount: Int = 0) {
        critical = issues.filter { $0.kind == .service && $0.severity == .critical }.count
        warning = issues.filter { $0.kind == .service && $0.severity == .warning }.count
        unknown = issues.filter { $0.kind == .service && $0.severity == .unknown }.count
            + max(0, unavailableSourceCount)
        down = issues.filter { $0.kind == .host && $0.severity != .pending }.count
        pending = issues.count { $0.severity == .pending }
    }

    var attentionCount: Int {
        critical + warning + unknown + down + pending
    }

    var compactText: String {
        [
            critical > 0 ? "C:\(critical)" : nil,
            warning > 0 ? "W:\(warning)" : nil,
            unknown > 0 ? "U:\(unknown)" : nil,
            down > 0 ? "D:\(down)" : nil,
            pending > 0 ? "P:\(pending)" : nil,
        ]
        .compactMap { $0 }
        .joined(separator: " ")
    }
}

extension MenuBarIssueCounts {
    @MainActor
    init(model: IssueLightModel, filters: PanelFilterSettings) {
        self.init(
            issues: model.displayedIssues(
                includeSourceExclusions: filters.includesSourceExclusions,
                overrideFor: filters.selectedSourceID
            ).filter { $0.requiresAttention && filters.includesHost($0) },
            unavailableSourceCount: model.failedSources.filter {
                filters.sourceID.isEmpty || $0.source.id.uuidString.lowercased() == filters.sourceID
            }.count
        )
    }
}

struct StatusMenuView: View {
    @ObservedObject var model: IssueLightModel
    @ObservedObject var externalActions: ExternalActionCoordinator
    @ObservedObject var filters: PanelFilterSettings
    @Environment(\.openSettings) private var openSettings
    @State private var pendingAction: PendingIssueAction?
    @State private var attachedScreen: StatusPanelScreen?
    @StateObject private var widthSettings = StatusPanelWidthSettings()

    var body: some View {
        let screen = attachedScreen ?? NSScreen.main.map(StatusPanelScreen.init)
        let filtered = model.displayedIssues()
        let selectedSource = filters.selectedSourceID
        let displayed = filters.includesSourceExclusions
            ? model.displayedIssues(includeSourceExclusions: true, overrideFor: selectedSource) : filtered
        let visibleCount = selectedSource.map { id in filtered.lazy.filter { $0.sourceID == id }.count } ?? filtered.count
        StatusMenuContent(
            hasConfiguredSource: model.hasConfiguredSource,
            hasEnabledSource: model.hasEnabledSource,
            hasActiveSnapshot: model.hasActiveSnapshot,
            actionableIssues: displayed.filter(\.requiresAttention),
            coveredIssues: displayed.filter { !$0.requiresAttention },
            sourceNames: Dictionary(uniqueKeysWithValues: model.sources.map { ($0.id, $0.name) }),
            sourceFailures: model.failedSources,
            filters: filters,
            refreshState: model.refreshState,
            actionError: model.actionError?.message,
            supportedActions: model.supportedActions,
            activeActionIssueIDs: model.activeActionIssueIDs,
            openSettings: {
                NSApp.keyWindow?.orderOut(nil)
                openSettings()
                NSApp.activate()
            },
            quitApplication: {
                NSApp.terminate(nil)
            },
            openIssue: { issue in
                model.dismissActionError()
                Task {
                    guard let target = model.webTarget(for: issue) else {
                        model.reportMissingWebConfiguration(for: issue)
                        return
                    }
                    if case .failure(let error) = await externalActions.openWeb(target) {
                        model.reportExternalActionError(error, sourceID: issue.sourceID, issueID: issue.id)
                    }
                }
            },
            openSSH: { issue in
                guard let url = model.sshURL(for: issue) else { return }
                model.dismissActionError()
                if case .failure(let error) = externalActions.openRemote(url) {
                    model.reportExternalActionError(error, sourceID: issue.sourceID, issueID: issue.id)
                }
            },
            openRDP: { issue in
                guard let url = model.rdpURL(for: issue) else { return }
                model.dismissActionError()
                if case .failure(let error) = externalActions.openRemote(url) {
                    model.reportExternalActionError(error, sourceID: issue.sourceID, issueID: issue.id)
                }
            },
            hasSSH: { model.sshURL(for: $0) != nil },
            hasRDP: { model.rdpURL(for: $0) != nil },
            performRecheck: { issue in
                Task { await model.perform(.recheck, on: issue) }
            },
            requestAcknowledgement: { issue in
                pendingAction = PendingIssueAction(issue: issue, kind: .acknowledge)
            },
            requestDowntime: { issue in
                pendingAction = PendingIssueAction(issue: issue, kind: .scheduleDowntime)
            },
            dismissActionError: model.dismissActionError,
            sourceExcludedCount: model.activeIssueCount(for: selectedSource) - visibleCount,
            sources: model.sources,
            saveSourceFilter: model.saveIssueFilter,
            visibleScreenSize: screen?.visibleSize,
            screenResolution: screen?.resolution,
            preferredWidths: widthSettings.widths(for: screen?.resolution),
            saveWidth: { width, column in
                guard let resolution = screen?.resolution else { return }
                widthSettings.setWidth(width, column: column, for: resolution)
            }
        )
        .overlay(alignment: .topLeading) {
            StatusMenuWindowPlacement { screen in
                if attachedScreen != screen { attachedScreen = screen }
            }
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onChange(of: model.sources.map(\.id), initial: true) { _, sourceIDs in
            filters.reconcile(
                sourceIDs: Set(sourceIDs),
                isAuthoritative: model.hasLoadedSources
            )
        }
        .onChange(of: model.hasLoadedSources) { _, hasLoadedSources in
            filters.reconcile(
                sourceIDs: Set(model.sources.map(\.id)),
                isAuthoritative: hasLoadedSources
            )
        }
        .onDisappear {
            pendingAction = nil
            model.dismissActionError()
        }
        .sheet(item: $pendingAction, onDismiss: { pendingAction = nil }) { pendingAction in
            IssueActionSheet(model: model, pendingAction: pendingAction)
        }
    }
}

struct StatusPanelScreen: Equatable {
    let resolution: StatusPanelResolution?
    let visibleSize: CGSize

    init(_ screen: NSScreen) {
        resolution = StatusPanelResolution(size: screen.frame.size)
        visibleSize = screen.visibleFrame.size
    }
}

struct StatusMenuWindowPlacement: NSViewRepresentable {
    let update: (StatusPanelScreen) -> Void

    func makeNSView(context: Context) -> ScreenView {
        let view = ScreenView()
        view.update = update
        return view
    }

    func updateNSView(_ view: ScreenView, context: Context) {
        view.update = update
    }

    final class ScreenView: NSView {
        var update: ((StatusPanelScreen) -> Void)?
        private var placementPending = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            for name in [
                NSWindow.didBecomeKeyNotification, NSWindow.didMoveNotification,
                NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification,
            ] {
                center.addObserver(self, selector: #selector(placementDidChange(_:)), name: name, object: window)
            }
            center.addObserver(
                self, selector: #selector(placementDidChange(_:)),
                name: NSApplication.didChangeScreenParametersNotification, object: nil
            )
            schedulePlacement()
        }

        @objc private func placementDidChange(_: NSNotification) {
            schedulePlacement()
        }

        private func schedulePlacement() {
            guard !placementPending else { return }
            placementPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                placementPending = false
                guard let window else { return }
                let frame = window.frame
                // During placement AppKit can still report the neighboring display.
                var target = window.screen ?? NSScreen.main
                var largestArea: CGFloat = 0
                for screen in NSScreen.screens {
                    let overlap = frame.intersection(screen.frame)
                    let area = overlap.width * overlap.height
                    if area > largestArea {
                        target = screen
                        largestArea = area
                    }
                }
                guard let screen = target else { return }
                let visible = screen.visibleFrame
                let width = min(frame.width, visible.width)
                let height = min(frame.height, visible.height)
                let fitted = NSRect(
                    x: min(max(frame.minX, visible.minX), visible.maxX - width),
                    y: min(max(frame.minY, visible.minY), visible.maxY - height),
                    width: width,
                    height: height
                )
                if fitted != frame {
                    if fitted.size == frame.size {
                        window.setFrameOrigin(fitted.origin)
                    } else {
                        window.setFrame(fitted, display: window.isVisible)
                    }
                }
                update?(StatusPanelScreen(screen))
            }
        }
    }
}

private struct PendingIssueAction: Identifiable {
    let id = UUID()
    let issue: MonitoringIssue
    let kind: MonitoringActionKind
}

struct StatusMenuContent: View {
    let hasConfiguredSource: Bool
    let hasEnabledSource: Bool
    let hasActiveSnapshot: Bool
    let actionableIssues: [MonitoringIssue]
    let coveredIssues: [MonitoringIssue]
    let sourceNames: [UUID: String]
    let sourceFailures: [IssueLightModel.SourceFailure]
    @ObservedObject var filters: PanelFilterSettings
    let refreshState: IssueLightModel.RefreshState
    let actionError: String?
    let supportedActions: (MonitoringIssue) -> Set<MonitoringActionKind>
    let activeActionIssueIDs: Set<String>
    let openSettings: () -> Void
    let quitApplication: () -> Void
    let openIssue: (MonitoringIssue) -> Void
    let openSSH: (MonitoringIssue) -> Void
    let openRDP: (MonitoringIssue) -> Void
    let hasSSH: (MonitoringIssue) -> Bool
    let hasRDP: (MonitoringIssue) -> Bool
    let performRecheck: (MonitoringIssue) -> Void
    let requestAcknowledgement: (MonitoringIssue) -> Void
    let requestDowntime: (MonitoringIssue) -> Void
    let dismissActionError: () -> Void
    var sourceExcludedCount = 0
    var sources: [MonitoringSource] = []
    var saveSourceFilter: ((SourceIssueFilter, UUID) async -> Bool)?
    var visibleScreenSize: CGSize? = NSScreen.main?.visibleFrame.size
    var screenResolution: StatusPanelResolution?
    var preferredWidths = StatusPanelWidths()
    var saveWidth: (CGFloat, StatusPanelColumn?) -> Void = { _, _ in }
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var searchText = ""
    @State private var isShowingFilters = false
    @State private var sort = StatusPanelSort()
    private var columnVisibility = StatusPanelColumnVisibility()
    @State private var draggingWidth: CGFloat?
    @State private var draggingColumn: (column: StatusPanelColumn, width: CGFloat)?
    var body: some View {
        let panelHeightLimit = max(0, (visibleScreenSize?.height ?? 768) - 24)
        let availableWidth = max(0, (visibleScreenSize?.width ?? 1284) - 24)
        let columns = StatusPanelColumns(
            sourceNames: sourceNames.values,
            issues: actionableIssues + coveredIssues,
            textScale: panelTextScale,
            availableWidth: availableWidth,
            preferredWidth: draggingWidth ?? preferredWidths.panel,
            overrides: displayedColumnWidths,
            hiddenColumns: columnVisibility.hidden
        )
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                if hasPanelRows {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(
                        AppLocalization.string("Probleme durchsuchen", locale: locale),
                        text: $searchText
                    )
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("issue-search")
                } else {
                    Spacer()
                }
                if refreshState == .refreshing {
                    ProgressView()
                        .controlSize(.small)
                }
                if hasPanelRows || filters.isActive || sourceExcludedCount > 0 || !sources.isEmpty {
                    filterButton
                }
                Button(action: openSettings) {
                    Image(systemName: "gearshape")
                        .frame(width: 28, height: 28)
                        .pointerHoverFeedback()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
                .help(AppLocalization.string("Einstellungen …", locale: locale))
                .accessibilityLabel(AppLocalization.string("Einstellungen …", locale: locale))
                .accessibilityIdentifier("open-settings")
                Button(action: quitApplication) {
                    Image(systemName: "power")
                        .frame(width: 28, height: 28)
                        .pointerHoverFeedback()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
                .keyboardShortcut("q", modifiers: .command)
                .help(AppLocalization.string("IssueLight beenden", locale: locale))
                .accessibilityLabel(AppLocalization.string("IssueLight beenden", locale: locale))
                .accessibilityIdentifier("quit-application")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .fixedSize(horizontal: false, vertical: true)

            Divider()

            if let actionError {
                StatusActionErrorBanner(message: actionError, dismiss: dismissActionError)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
            }

            if isShowingFilters {
                let controls = filterControls
                ViewThatFits(in: .vertical) {
                    controls.fixedSize(horizontal: false, vertical: true)
                    ScrollView { controls }
                }
                .frame(maxHeight: floor(panelHeightLimit / 2))
                .layoutPriority(1)
                Divider()
            }

            issuePanel(columns: columns)
                .frame(maxWidth: .infinity)
                .frame(idealHeight: issuePanelHeight, maxHeight: issuePanelHeight)
        }
        .frame(width: columns.panelWidth)
        .frame(maxHeight: panelHeightLimit, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .leading) {
            StatusPanelResizeHandle(
                width: columns.panelWidth,
                direction: -1,
                label: AppLocalization.string("Panelbreite", locale: locale),
                screenResolution: screenResolution,
                resize: { width, finished in
                    let bounded = min(availableWidth, max(520, width))
                    draggingWidth = finished ? nil : bounded
                    if finished { saveWidth(bounded, nil) }
                },
                reset: { saveWidth(0, nil) }
            )
            .frame(width: 8)
        }
        .onChange(of: screenResolution) {
            draggingWidth = nil
            draggingColumn = nil
        }
        .onChange(of: columnVisibility.hidden) { _, hidden in
            if let column = sort.column, hidden.contains(column) { sort = StatusPanelSort() }
        }
    }

    private var displayedColumnWidths: [StatusPanelColumn: CGFloat] {
        var widths = preferredWidths.columns
        if let draggingColumn { widths[draggingColumn.column] = draggingColumn.width }
        return widths
    }

    private func resizeColumn(_ column: StatusPanelColumn, to width: CGFloat, finished: Bool) {
        let maximum = (visibleScreenSize?.width ?? 1284) - 24 - StatusPanelColumns.leading
        let bounded = max(column.minimumWidth, min(width, maximum))
        draggingColumn = finished ? nil : (column, bounded)
        if finished { saveWidth(bounded, column) }
    }

    private var filterControls: some View {
        PanelFilterControls(
            filters: filters,
            hostOptions: hostOptions,
            sourceNames: sourceNames,
            hasPendingIssues: actionableIssues.contains { $0.severity == .pending }
                || coveredIssues.contains { $0.severity == .pending },
            sourceExcludedCount: sourceExcludedCount,
            source: sourceForEditing,
            saveSourceFilter: saveSourceFilter
        )
    }

    private var issuePanelHeight: CGFloat {
        if !hasConfiguredSource || !hasEnabledSource {
            return 171
        }
        if !hasActiveSnapshot && sourceFailures.isEmpty {
            return 171
        }
        if !hasPanelRows {
            return 151
        }
        let visibleRowCount = filteredSourceFailures.count
            + filteredActionableIssues.count
            + filteredCoveredIssues.count
        if visibleRowCount == 0 {
            return 151
        }
        return StatusPanelColumns.headerHeight + min(
            isShowingFilters ? 210 : 471, CGFloat(visibleRowCount) * issueRowHeight
        )
    }

    private var hasPanelRows: Bool {
        !sourceFailures.isEmpty || !actionableIssues.isEmpty || !coveredIssues.isEmpty
    }

    private var sourceForEditing: MonitoringSource? {
        if sources.count == 1 { return sources.first }
        return sources.first { $0.id == filters.selectedSourceID }
    }

    private var issueRowHeight: CGFloat {
        ceil(39 * panelTextScale)
    }

    private var panelTextScale: CGFloat {
        switch dynamicTypeSize {
        case .xSmall, .small, .medium, .large:
            1
        case .xLarge:
            1.08
        case .xxLarge:
            1.18
        case .xxxLarge:
            1.28
        case .accessibility1:
            1.38
        case .accessibility2:
            1.49
        case .accessibility3:
            1.59
        case .accessibility4:
            1.74
        case .accessibility5:
            1.9
        @unknown default:
            1.38
        }
    }

    private var filteredActionableIssues: [MonitoringIssue] {
        MonitoringIssueSearch(query: searchText, sourceNames: sourceNames)
            .filter(actionableIssues)
            .filter { filters.includes($0, isCovered: false) }
    }

    private var filteredCoveredIssues: [MonitoringIssue] {
        MonitoringIssueSearch(query: searchText, sourceNames: sourceNames)
            .filter(coveredIssues)
            .filter { filters.includes($0, isCovered: true) }
    }

    private var filteredSourceFailures: [IssueLightModel.SourceFailure] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return sourceFailures.filter { failure in
            if !filters.sourceID.isEmpty,
               failure.source.id.uuidString.lowercased() != filters.sourceID {
                return false
            }
            guard !query.isEmpty else { return true }
            return failure.source.name.localizedCaseInsensitiveContains(query)
                || failure.source.endpoint.absoluteString.localizedCaseInsensitiveContains(query)
                || failure.message.localizedCaseInsensitiveContains(query)
        }
    }

    private var filterButton: some View {
        Button {
            isShowingFilters.toggle()
        } label: {
            Image(systemName: isShowingFilters || filters.isActive || sourceExcludedCount > 0
                ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .frame(width: 28, height: 28)
                .pointerHoverFeedback()
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(AppLocalization.string("Filter", locale: locale))
        .accessibilityLabel(AppLocalization.string("Filter", locale: locale))
        .accessibilityAddTraits(isShowingFilters ? .isSelected : [])
        .accessibilityIdentifier("issue-filter")
    }

    private var hostOptions: [PanelHostSelection] {
        let visibleHosts = Set(
            (actionableIssues + coveredIssues).map(PanelHostSelection.init(issue:))
        )
        let selectedSource = filters.selectedSourceID
        return visibleHosts.union(filters.excludedHosts).filter {
            selectedSource == nil || $0.sourceID == selectedSource
        }.sorted { lhs, rhs in
            let lhsSource = sourceNames[lhs.sourceID] ?? ""
            let rhsSource = sourceNames[rhs.sourceID] ?? ""
            let sourceOrder = lhsSource.localizedCaseInsensitiveCompare(rhsSource)
            if sourceOrder != .orderedSame {
                return sourceOrder == .orderedAscending
            }
            return lhs.hostName.localizedCaseInsensitiveCompare(rhs.hostName) == .orderedAscending
        }
    }

    @ViewBuilder
    private func issuePanel(columns: StatusPanelColumns) -> some View {
        if !hasConfiguredSource {
            ContentUnavailableView(
                AppLocalization.string("Keine Quelle konfiguriert", locale: locale),
                systemImage: "server.rack",
                description: Text(verbatim: AppLocalization.string("Füge zuerst eine Monitoring-Quelle hinzu.", locale: locale))
            )
        } else if !hasEnabledSource {
            ContentUnavailableView(
                AppLocalization.string("Keine Quelle aktiv", locale: locale),
                systemImage: "pause.circle",
                description: Text(verbatim: AppLocalization.string("Aktiviere mindestens eine Quelle, um den Status zu überwachen.", locale: locale))
            )
        } else if hasPanelRows || sourceExcludedCount > 0 {
            if filteredSourceFailures.isEmpty
                && filteredActionableIssues.isEmpty
                && filteredCoveredIssues.isEmpty {
                ContentUnavailableView(
                    AppLocalization.string("Keine Treffer", locale: locale),
                    systemImage: "magnifyingglass",
                    description: Text(
                        verbatim: AppLocalization.string(
                            searchText.isEmpty
                                ? "Keine Probleme entsprechen den aktiven Filtern."
                                : "Kein Problem passt zu „\(searchText)“.",
                            locale: locale
                        )
                    )
                )
            } else {
                ScrollView(.horizontal) { issueTable(columns: columns) }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        } else if hasActiveSnapshot {
            ContentUnavailableView(
                AppLocalization.string("Alles ruhig", locale: locale),
                systemImage: "checkmark.circle"
            )
        } else if case .failed(let message) = refreshState {
            ContentUnavailableView(
                AppLocalization.string("Status konnte nicht geladen werden", locale: locale),
                systemImage: "wifi.exclamationmark",
                description: Text(verbatim: message)
            )
        } else {
            ContentUnavailableView(
                AppLocalization.string("Status wird geladen", locale: locale),
                systemImage: "arrow.clockwise",
                description: Text(verbatim: AppLocalization.string("IssueLight fragt Hosts und Services bei der Quelle ab.", locale: locale))
            )
        }
    }

    private func issueTable(columns: StatusPanelColumns) -> some View {
        VStack(spacing: 0) {
            StatusPanelHeader(
                columns: columns,
                sort: $sort,
                screenResolution: screenResolution,
                resize: resizeColumn,
                reset: { saveWidth(0, $0) }
            )
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(filteredSourceFailures) { failure in
                        StatusPanelSourceFailureRow(
                            failure: failure, rowHeight: issueRowHeight, sourceWidth: columns[.source]
                        )
                    }
                    ForEach(sort.rows(filteredActionableIssues + filteredCoveredIssues, sourceNames: sourceNames)) {
                        issueEntry($0, columns: columns)
                    }
                }
            }
        }
        .frame(width: columns.tableWidth)
    }

    private func issueEntry(_ issue: MonitoringIssue, columns: StatusPanelColumns) -> some View {
        StatusPanelIssueEntry(
            issue: issue,
            sourceName: sourceNames[issue.sourceID] ?? AppLocalization.string("Unbekannte Quelle", locale: locale),
            isPerformingAction: activeActionIssueIDs.contains(issue.id),
            actions: supportedActions(issue),
            openIssue: { openIssue(issue) },
            openSSH: hasSSH(issue) ? { openSSH(issue) } : nil,
            openRDP: hasRDP(issue) ? { openRDP(issue) } : nil,
            performRecheck: { performRecheck(issue) },
            requestAcknowledgement: { requestAcknowledgement(issue) },
            requestDowntime: { requestDowntime(issue) },
            rowHeight: issueRowHeight,
            columns: columns
        )
    }

}

struct PanelFilterControls: View {
    @ObservedObject var filters: PanelFilterSettings
    let hostOptions: [PanelHostSelection]
    let sourceNames: [UUID: String]
    var hasPendingIssues = false
    var sourceExcludedCount = 0
    var source: MonitoringSource?
    var saveSourceFilter: ((SourceIssueFilter, UUID) async -> Bool)?
    @Environment(\.locale) private var locale
    @State private var hostSearch = ""
    @State private var showsHosts = false
    @State private var isSavingSourceFilter = false
    @State private var sourceFilterSaveFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if sourceNames.count > 1 {
                    sourcePicker
                }
                severityPicker
                coveragePicker
                if filters.isActive {
                    Button(AppLocalization.string("Filter zurücksetzen", locale: locale)) {
                        filters.reset()
                    }
                    .buttonStyle(.link)
                }
            }

            if source != nil || sourceExcludedCount > 0 {
                HStack(spacing: 12) {
                    if let source, let saveSourceFilter {
                        sourceRuleMenu(for: source, save: saveSourceFilter)
                    }
                    if sourceExcludedCount > 0 {
                        Toggle(isOn: $filters.includesSourceExclusions) {
                            HStack(spacing: 4) {
                                Text(verbatim: AppLocalization.string("Ausgeblendete Probleme anzeigen", locale: locale))
                                Text(verbatim: "(\(sourceExcludedCount))")
                            }
                        }
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier("toggle-source-exclusions")
                    }
                }
            }
            if sourceFilterSaveFailed {
                Text(verbatim: AppLocalization.string("Filter konnten nicht gespeichert werden.", locale: locale))
                    .foregroundStyle(.red)
            }

            if !hostOptions.isEmpty {
                DisclosureGroup(isExpanded: $showsHosts) {
                    hostPicker
                } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: AppLocalization.string("Hosts ausblenden", locale: locale))
                            .font(.subheadline.weight(.medium))
                        let hiddenCount = hostOptions.lazy.filter(filters.isHostExcluded).count
                        if hiddenCount > 0 {
                            Text(verbatim: "(\(hiddenCount))")
                                .monospacedDigit()
                        }
                    }
                }
                .accessibilityIdentifier("host-filter-disclosure")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onAppear { showsHosts = hostOptions.contains(where: filters.isHostExcluded) }
        .accessibilityIdentifier("filter-controls")
    }

    private func sourceRuleMenu(
        for source: MonitoringSource,
        save: @escaping (SourceIssueFilter, UUID) async -> Bool
    ) -> some View {
        let filter = Binding(
            get: { source.issueFilter ?? SourceIssueFilter() },
            set: { changed in
                guard !isSavingSourceFilter else { return }
                isSavingSourceFilter = true
                sourceFilterSaveFailed = false
                Task {
                    sourceFilterSaveFailed = !(await save(changed, source.id))
                    isSavingSourceFilter = false
                }
            }
        )
        return Menu {
            Menu(AppLocalization.string("Hosts", locale: locale)) {
                conditionToggles(filter.hostConditions)
            }
            Menu(AppLocalization.string("Services", locale: locale)) {
                conditionToggles(filter.serviceConditions)
                Divider()
                Toggle(
                    AppLocalization.string("Services bei Host-Wartung", locale: locale),
                    isOn: filter.hideServicesOfHostsInDowntime
                )
            }
            Divider()
            Toggle(
                AppLocalization.string("Ausstehende Prüfungen anzeigen", locale: locale),
                isOn: filter.showPendingChecks
            )
        } label: {
            Text(verbatim: AppLocalization.string("Probleme ausblenden", locale: locale))
        }
        .disabled(isSavingSourceFilter)
        .accessibilityIdentifier("source-filter-menu")
        .accessibilityHint(source.name)
    }

    private func conditionToggles(_ selection: Binding<Set<IssueFilterCondition>>) -> some View {
        ForEach(IssueFilterCondition.allCases, id: \.self) { condition in
            Toggle(condition.localizedName(locale: locale), isOn: Binding(
                get: { selection.wrappedValue.contains(condition) },
                set: { enabled in
                    if enabled {
                        selection.wrappedValue.insert(condition)
                    } else {
                        selection.wrappedValue.remove(condition)
                    }
                }
            ))
        }
    }

    private var hostPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(
                AppLocalization.string("Hosts durchsuchen", locale: locale),
                text: $hostSearch
            )
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("host-filter-search")

            if filteredHostOptions.isEmpty {
                ContentUnavailableView(
                    AppLocalization.string("Keine Treffer", locale: locale),
                    systemImage: "magnifyingglass"
                )
                .frame(maxWidth: .infinity)
                .frame(height: 126)
            } else {
                List(filteredHostOptions) { selection in
                    Toggle(
                        isOn: Binding(
                            get: { filters.isHostExcluded(selection) },
                            set: { filters.setHost(selection, excluded: $0) }
                        )
                    ) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: selection.hostName)
                                .lineLimit(1)
                            if let sourceName = sourceNames[selection.sourceID] {
                                Text(verbatim: sourceName)
                                    .font(.caption)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .frame(height: 126)
                .accessibilityIdentifier("host-filter-list")
            }
        }
        .padding(.top, 5)
    }

    private var sourcePicker: some View {
        Picker(AppLocalization.string("Instanz", locale: locale), selection: $filters.sourceID) {
            Text(verbatim: AppLocalization.string("Alle Instanzen", locale: locale)).tag("")
            ForEach(
                sourceNames.sorted(by: {
                    $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending
                }),
                id: \.key
            ) { sourceID, name in
                Text(verbatim: name).tag(sourceID.uuidString.lowercased())
            }
        }
        .labelsHidden()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var severityPicker: some View {
        Picker(AppLocalization.string("Status", locale: locale), selection: $filters.severity) {
            Text(verbatim: AppLocalization.string("Alle Zustände", locale: locale)).tag(PanelSeverityFilter.all)
            Text(verbatim: AppLocalization.string("Kritisch", locale: locale)).tag(PanelSeverityFilter.critical)
            Text(verbatim: AppLocalization.string("Warnung", locale: locale)).tag(PanelSeverityFilter.warning)
            Text(verbatim: AppLocalization.string("Unbekannt", locale: locale)).tag(PanelSeverityFilter.unknown)
            Text(verbatim: "DOWN").tag(PanelSeverityFilter.down)
            if hasPendingIssues || filters.severity == .pending {
                Text(verbatim: IssueFilterState.pending.localizedName(locale: locale)).tag(PanelSeverityFilter.pending)
            }
        }
        .labelsHidden()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var coveragePicker: some View {
        Picker(AppLocalization.string("Sichtbarkeit", locale: locale), selection: $filters.coverage) {
            Text(verbatim: AppLocalization.string("Alle Probleme", locale: locale)).tag(PanelCoverageFilter.all)
            Text(verbatim: AppLocalization.string("Benötigt Aufmerksamkeit", locale: locale)).tag(PanelCoverageFilter.attention)
            Text(verbatim: AppLocalization.string("Quittiert oder in Wartungszeit", locale: locale)).tag(PanelCoverageFilter.covered)
        }
        .labelsHidden()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filteredHostOptions: [PanelHostSelection] {
        let query = hostSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return hostOptions }
        return hostOptions.filter { selection in
            selection.hostName.localizedCaseInsensitiveContains(query)
                || (sourceNames[selection.sourceID] ?? "").localizedCaseInsensitiveContains(query)
        }
    }
}

private struct StatusPanelRowHighlight: ViewModifier {
    let severity: MonitoringSeverity
    var covered = false
    @Environment(\.panelPalette) private var palette
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .foregroundStyle(.primary)
            .background {
                palette.hoverColor.opacity(isHovered ? 1 : 0)
                    .background(palette.rowColor(for: severity, covered: covered))
            }
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(palette.color(for: severity))
                    .frame(width: 3)
                    .allowsHitTesting(false)
            }
            .onHover { isHovered = $0 }
    }
}

private struct StatusPanelSourceFailureRow: View {
    let failure: IssueLightModel.SourceFailure
    let rowHeight: CGFloat
    let sourceWidth: CGFloat
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: failure.source.name)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
                .frame(width: sourceWidth > 0 ? sourceWidth : nil, alignment: .leading)
            Text(verbatim: AppLocalization.string("Status konnte nicht geladen werden", locale: locale))
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .layoutPriority(1)
            Text(verbatim: failure.message)
                .font(.callout)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .frame(height: rowHeight)
        .modifier(StatusPanelRowHighlight(severity: .critical))
        .overlay(alignment: .bottom) { Divider().padding(.leading, 10) }
        .help(hoverText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hoverText)
    }

    private var hoverText: String {
        [
            failure.source.name,
            failure.source.endpoint.absoluteString,
            AppLocalization.string("Status konnte nicht geladen werden", locale: locale),
            failure.message,
        ]
        .joined(separator: "\n")
    }
}

struct StatusActionErrorBanner: View {
    let message: String
    let dismiss: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 8) {
            IssueLightSignalGlyph(state: .failed)
                .foregroundStyle(.red)
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
            Text(verbatim: message)
                .font(.callout)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .frame(width: 24, height: 24)
                    .pointerHoverFeedback()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AppLocalization.string("Abbrechen", locale: locale))
            .accessibilityIdentifier("dismiss-action-error")
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(Color.red.opacity(0.08))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("action-error")
    }
}

struct MonitoringIssueSearch {
    let query: String
    let sourceNames: [UUID: String]

    init(query: String, sourceNames: [UUID: String]) {
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceNames = sourceNames
    }

    func filter(_ issues: [MonitoringIssue]) -> [MonitoringIssue] {
        guard !query.isEmpty else { return issues }
        return issues.filter { issue in
            issue.displayName.localizedCaseInsensitiveContains(query)
                || issue.hostName.localizedCaseInsensitiveContains(query)
                || issue.summary.localizedCaseInsensitiveContains(query)
                || (sourceNames[issue.sourceID] ?? "").localizedCaseInsensitiveContains(query)
        }
    }
}

private struct StatusPanelIssueEntry: View {
    let issue: MonitoringIssue
    let sourceName: String
    let isPerformingAction: Bool
    let actions: Set<MonitoringActionKind>
    let openIssue: () -> Void
    let openSSH: (() -> Void)?
    let openRDP: (() -> Void)?
    let performRecheck: () -> Void
    let requestAcknowledgement: () -> Void
    let requestDowntime: () -> Void
    let rowHeight: CGFloat
    let columns: StatusPanelColumns
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 4) {
            Button(action: openIssue) {
                StatusPanelIssueRow(
                    issue: issue,
                    sourceName: sourceName,
                    columns: columns
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isPerformingAction {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 80)
            } else {
                quickAction(
                    AppLocalization.string("Erneut prüfen", locale: locale),
                    systemImage: "play.circle",
                    enabled: actions.contains(.recheck),
                    action: performRecheck
                )
                quickAction(
                    AppLocalization.string("Quittieren …", locale: locale),
                    systemImage: "checkmark.message",
                    enabled: actions.contains(.acknowledge) && !issue.isAcknowledged && issue.severity != .pending,
                    action: requestAcknowledgement
                )
                quickAction(
                    AppLocalization.string("Wartungszeit planen", locale: locale),
                    systemImage: "calendar.badge.clock",
                    enabled: actions.contains(.scheduleDowntime) && !issue.isInDowntime,
                    action: requestDowntime
                )
            }
        }
        .padding(.trailing, 8)
        .frame(height: rowHeight)
        .modifier(StatusPanelRowHighlight(severity: issue.severity, covered: !issue.requiresAttention))
        .overlay(alignment: .bottom) { Divider().padding(.leading, 34) }
        .contextMenu {
            Button(AppLocalization.string("Problemdetails kopieren", locale: locale), systemImage: "doc.on.doc") {
                let details = [sourceName, issue.hostName, issue.serviceName, issue.summary]
                    .compactMap { $0 }
                    .joined(separator: "\n")
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(details, forType: .string)
            }
            if let openSSH {
                Button("SSH für überwachten Host", systemImage: "terminal", action: openSSH)
            }
            if let openRDP {
                Button("RDP für überwachten Host", systemImage: "rectangle.connected.to.line.below", action: openRDP)
            }
        }
    }

    private func quickAction(
        _ title: String,
        systemImage: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 24, height: 28)
                .pointerHoverFeedback()
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .help(title)
        .accessibilityLabel(title)
    }
}

private struct IssueActionSheet: View {
    @ObservedObject var model: IssueLightModel
    let pendingAction: PendingIssueAction
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var author = NSFullUserName()
    @State private var comment = ""
    @State private var duration: TimeInterval = 3_600

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(verbatim: title)
                .font(.title2.bold())
            Text(verbatim: pendingAction.issue.summary)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            IssueActionInputFields(
                author: $author,
                comment: $comment,
                duration: $duration,
                includesDuration: pendingAction.kind == .scheduleDowntime
            )

            HStack {
                Spacer()
                Button(AppLocalization.string("Abbrechen", locale: locale)) { dismiss() }
                    .buttonStyle(.bordered)
                    .pointerHoverFeedback(cornerRadius: 7)
                    .keyboardShortcut(.cancelAction)
                Button(AppLocalization.string("Bestätigen", locale: locale)) {
                    let issue = pendingAction.issue
                    let action: MonitoringAction
                    if pendingAction.kind == .acknowledge {
                        action = .acknowledge(author: author, comment: comment)
                    } else {
                        let start = Date()
                        action = .scheduleDowntime(
                            author: author,
                            comment: comment,
                            start: start,
                            end: start.addingTimeInterval(duration)
                        )
                    }
                    dismiss()
                    Task { await model.perform(action, on: issue) }
                }
                .buttonStyle(.borderedProminent)
                .pointerHoverFeedback(cornerRadius: 7)
                .keyboardShortcut(.defaultAction)
                .disabled(
                    author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(22)
        .frame(width: 480)
        .opaqueInteractiveSurface()
    }

    private var title: String {
        pendingAction.kind == .acknowledge
            ? AppLocalization.string("Problem quittieren", locale: locale)
            : AppLocalization.string("Wartungszeit planen", locale: locale)
    }
}

struct IssueActionInputFields: View {
    @Binding var author: String
    @Binding var comment: String
    @Binding var duration: TimeInterval
    let includesDuration: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
            GridRow {
                Text(verbatim: AppLocalization.string("Autor", locale: locale))
                    .foregroundStyle(.secondary)
                TextField(AppLocalization.string("Autor", locale: locale), text: $author)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("action-author")
            }
            GridRow(alignment: .top) {
                Text(verbatim: AppLocalization.string("Kommentar", locale: locale))
                    .foregroundStyle(.secondary)
                    .padding(.top, 5)
                TextField(
                    AppLocalization.string("Kommentar", locale: locale),
                    text: $comment,
                    axis: .vertical
                )
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)
                .accessibilityIdentifier("action-comment")
            }
            if includesDuration {
                GridRow {
                    Text(verbatim: AppLocalization.string("Dauer", locale: locale))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $duration) {
                        Text(verbatim: AppLocalization.string("30 Minuten", locale: locale)).tag(TimeInterval(1_800))
                        Text(verbatim: AppLocalization.string("1 Stunde", locale: locale)).tag(TimeInterval(3_600))
                        Text(verbatim: AppLocalization.string("2 Stunden", locale: locale)).tag(TimeInterval(7_200))
                        Text(verbatim: AppLocalization.string("4 Stunden", locale: locale)).tag(TimeInterval(14_400))
                    }
                    .labelsHidden()
                    .accessibilityLabel(AppLocalization.string("Dauer", locale: locale))
                    .accessibilityIdentifier("action-duration")
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct StatusPanelResolution: Hashable, Comparable {
    let width: Int
    let height: Int

    init?(size: CGSize) {
        guard let width = Int(exactly: size.width.rounded()), width > 0,
              let height = Int(exactly: size.height.rounded()), height > 0 else { return nil }
        self.width = width
        self.height = height
    }

    init?(key: Substring) {
        let dimensions = key.split(separator: "x", omittingEmptySubsequences: false)
        guard dimensions.count == 2,
              let width = Int(dimensions[0]), width > 0,
              let height = Int(dimensions[1]), height > 0 else { return nil }
        self.width = width
        self.height = height
    }

    var key: String { "\(width)x\(height)" }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.width, lhs.height) < (rhs.width, rhs.height)
    }
}

struct StatusPanelWidths: Equatable {
    var panel: CGFloat = 0
    var columns: [StatusPanelColumn: CGFloat] = [:]
}

@MainActor
final class StatusPanelWidthSettings: ObservableObject {
    private static let screenPrefix = "panel.screen."
    private let defaults: UserDefaults
    private let globalWidths: StatusPanelWidths
    @Published private var profiles: [StatusPanelResolution: StatusPanelWidths]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        globalWidths = Self.read(prefix: "panel.", from: defaults)
        let resolutions = Set(defaults.dictionaryRepresentation().keys.compactMap { key -> StatusPanelResolution? in
            guard key.hasPrefix(Self.screenPrefix),
                  let component = key.dropFirst(Self.screenPrefix.count).split(separator: ".").first else { return nil }
            return StatusPanelResolution(key: component)
        })
        profiles = Dictionary(uniqueKeysWithValues: resolutions.map {
            ($0, Self.read(prefix: Self.prefix(for: $0), from: defaults))
        })
    }

    func widths(for resolution: StatusPanelResolution?) -> StatusPanelWidths {
        guard let resolution else { return globalWidths }
        if let exact = profiles[resolution] { return exact }
        if let smaller = profiles.keys.lazy.filter({ $0 < resolution }).max(),
           let inherited = profiles[smaller] { return inherited }
        return globalWidths
    }

    func setWidth(_ width: CGFloat, column: StatusPanelColumn?, for resolution: StatusPanelResolution) {
        guard width.isFinite, width >= 0 else { return }
        var updated = widths(for: resolution)
        if let column {
            updated.columns[column] = width > 0 ? width : nil
        } else {
            updated.panel = width
        }

        // Save inherited values with the first edit so either screen can be adjusted independently.
        let previous = profiles[resolution]
        guard previous != updated else { return }
        let prefix = Self.prefix(for: resolution)
        if previous?.panel != updated.panel {
            defaults.set(Double(updated.panel), forKey: prefix + "width")
        }
        for column in StatusPanelColumn.allCases where previous?.columns[column] != updated.columns[column] {
            let key = prefix + "columnWidth." + column.rawValue
            if let width = updated.columns[column] {
                defaults.set(Double(width), forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        profiles[resolution] = updated
    }

    private static func prefix(for resolution: StatusPanelResolution) -> String {
        screenPrefix + resolution.key + "."
    }

    private static func read(prefix: String, from defaults: UserDefaults) -> StatusPanelWidths {
        let panel = defaults.double(forKey: prefix + "width")
        let columns = StatusPanelColumn.allCases.compactMap { column -> (StatusPanelColumn, CGFloat)? in
            let width = defaults.double(forKey: prefix + "columnWidth." + column.rawValue)
            return width.isFinite && width > 0 ? (column, CGFloat(width)) : nil
        }
        return StatusPanelWidths(
            panel: panel.isFinite && panel > 0 ? CGFloat(panel) : 0,
            columns: Dictionary(uniqueKeysWithValues: columns)
        )
    }
}

struct StatusPanelColumnVisibility: DynamicProperty {
    @AppStorage("panel.column.source.visible") private var source = true
    @AppStorage("panel.column.host.visible") private var host = true
    @AppStorage("panel.column.service.visible") private var service = true
    @AppStorage("panel.column.message.visible") private var message = true
    @AppStorage("panel.column.duration.visible") private var duration = true
    @AppStorage("panel.column.attempt.visible") private var attempt = true
    @AppStorage("panel.column.nextCheck.visible") private var nextCheck = true
    @AppStorage("panel.column.coverage.visible") private var coverage = true

    var hidden: Set<StatusPanelColumn> {
        Set(StatusPanelColumn.allCases.filter { !binding(for: $0).wrappedValue })
    }

    func binding(for column: StatusPanelColumn) -> Binding<Bool> {
        switch column {
        case .source: $source
        case .host: $host
        case .service: $service
        case .message: $message
        case .duration: $duration
        case .attempt: $attempt
        case .nextCheck: $nextCheck
        case .coverage: $coverage
        }
    }

    func canToggle(_ column: StatusPanelColumn) -> Bool {
        guard StatusPanelColumn.basicColumns.contains(column), binding(for: column).wrappedValue else { return true }
        return StatusPanelColumn.basicColumns.subtracting(hidden).count > 1
    }
}

enum StatusPanelColumn: String, CaseIterable {
    case source, host, service, message, duration, attempt, nextCheck, coverage

    static let basicColumns: Set<Self> = [.source, .host, .message]

    var title: LocalizedStringResource {
        switch self {
        case .source: "Quelle"
        case .host: "Host"
        case .service: "Service"
        case .message: "Meldung"
        case .duration: "Dauer"
        case .attempt: "Versuch"
        case .nextCheck: "Nächste Prüfung"
        case .coverage: "Status"
        }
    }

    var minimumWidth: CGFloat {
        switch self {
        case .source: 68
        case .host: 88
        case .service: 80
        case .message: 150
        case .duration: 58
        case .nextCheck: 80
        case .attempt, .coverage: 55
        }
    }

    func compare(_ lhs: MonitoringIssue, _ rhs: MonitoringIssue, sourceNames: [UUID: String]) -> ComparisonResult {
        switch self {
        case .source:
            (sourceNames[lhs.sourceID] ?? "").localizedStandardCompare(sourceNames[rhs.sourceID] ?? "")
        case .host:
            lhs.hostName.localizedStandardCompare(rhs.hostName)
        case .service:
            (lhs.kind == .service ? lhs.displayName : "")
                .localizedStandardCompare(rhs.kind == .service ? rhs.displayName : "")
        case .message:
            lhs.summary.localizedStandardCompare(rhs.summary)
        case .duration:
            (rhs.stateChangedAt ?? .distantFuture).compare(lhs.stateChangedAt ?? .distantFuture)
        case .attempt:
            Self.compare(lhs.checkAttempt ?? 0, rhs.checkAttempt ?? 0)
        case .nextCheck:
            (lhs.nextCheckAt ?? .distantFuture).compare(rhs.nextCheckAt ?? .distantFuture)
        case .coverage:
            Self.compare(Self.coverage(lhs), Self.coverage(rhs))
        }
    }

    private static func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        return lhs < rhs ? .orderedAscending : .orderedDescending
    }

    private static func coverage(_ issue: MonitoringIssue) -> Int {
        (issue.isInDowntime ? 2 : 0) + (issue.isAcknowledged ? 1 : 0)
    }
}

struct StatusPanelSort {
    enum Direction {
        case ascending, descending
    }

    private(set) var column: StatusPanelColumn?
    private(set) var direction: Direction = .ascending

    mutating func click(_ selected: StatusPanelColumn) {
        if column != selected {
            column = selected
            direction = .ascending
        } else if direction == .ascending {
            direction = .descending
        } else {
            column = nil
        }
    }

    func rows(_ issues: [MonitoringIssue], sourceNames: [UUID: String]) -> [MonitoringIssue] {
        guard let column else { return issues }
        let order: ComparisonResult = direction == .ascending ? .orderedAscending : .orderedDescending
        return issues.sorted { lhs, rhs in
            if column == .nextCheck, (lhs.nextCheckAt == nil) != (rhs.nextCheckAt == nil) {
                return lhs.nextCheckAt != nil
            }
            return column.compare(lhs, rhs, sourceNames: sourceNames) == order
        }
    }
}

struct StatusPanelColumns {
    static let headerHeight: CGFloat = 29
    static let leading: CGFloat = 10
    static let actions: CGFloat = 92
    static let spacing: CGFloat = 8

    let panelWidth: CGFloat
    let tableWidth: CGFloat
    let visible: [StatusPanelColumn]
    private let widths: [StatusPanelColumn: CGFloat]

    subscript(column: StatusPanelColumn) -> CGFloat { widths[column, default: 0] }

    init(
        sourceNames: some Sequence<String>,
        issues: [MonitoringIssue],
        textScale: CGFloat,
        availableWidth: CGFloat,
        preferredWidth: CGFloat = 0,
        overrides: [StatusPanelColumn: CGFloat] = [:],
        hiddenColumns: Set<StatusPanelColumn> = []
    ) {
        var visible: [StatusPanelColumn] = [.source, .host]
        let services = issues.lazy.filter { $0.kind == .service }
        if overrides[.service] != nil || !services.isEmpty { visible.append(.service) }
        visible.append(.message)
        if overrides[.duration] != nil || issues.contains(where: { $0.stateChangedAt != nil }) { visible.append(.duration) }
        if overrides[.attempt] != nil || issues.contains(where: { $0.checkAttempt != nil && $0.maxCheckAttempts != nil }) {
            visible.append(.attempt)
        }
        if !hiddenColumns.contains(.nextCheck), issues.contains(where: { $0.nextCheckAt != nil }) { visible.append(.nextCheck) }
        if overrides[.coverage] != nil || issues.contains(where: { !$0.requiresAttention }) { visible.append(.coverage) }
        visible.removeAll(where: hiddenColumns.contains)
        if StatusPanelColumn.basicColumns.isDisjoint(with: visible) { visible.insert(.host, at: 0) }
        self.visible = visible

        let smallFont = NSFont.systemFont(ofSize: 11 * textScale, weight: .semibold)
        let nameFont = NSFont.systemFont(ofSize: 13 * textScale, weight: .medium)
        let messageFont = NSFont.systemFont(ofSize: 13 * textScale)
        let measured: [StatusPanelColumn: CGFloat] = [
            .source: Self.width(sourceNames, font: smallFont, max: 220),
            .host: Self.width(issues.lazy.map(\.hostName), font: nameFont, max: 360),
            .service: Self.width(services.map(\.displayName), font: nameFont, max: 340),
            .message: max(300, Self.width(issues.lazy.map(\.summary), font: messageFont, max: 520)),
            .duration: ceil(74 * textScale),
            .attempt: ceil(59 * textScale),
            .nextCheck: ceil(106 * textScale),
            .coverage: ceil(64 * textScale),
        ]
        let insets = Self.leading + Self.actions + CGFloat(visible.count - 1) * Self.spacing
        let automaticWidth = visible.reduce(insets) { width, column in
            width + max(column.minimumWidth, measured[column, default: 0])
        }
        let requestedWidth = preferredWidth.isFinite && preferredWidth > 0 ? max(520, preferredWidth) : max(720, automaticWidth)
        panelWidth = min(availableWidth, requestedWidth)

        // Keep custom widths at their preferred size. Overflow belongs to the scroll view.
        let maximumColumnWidth = max(0, availableWidth - Self.leading)
        var widths = Dictionary(uniqueKeysWithValues: visible.map { column in
            let requested = overrides[column].flatMap { $0.isFinite ? $0 : nil } ?? 0
            return (column, max(column.minimumWidth, min(requested, maximumColumnWidth)))
        })
        let minimum = widths.values.reduce(insets, +)
        tableWidth = max(panelWidth, minimum)
        var remaining = tableWidth - minimum
        let automatic = visible.filter { overrides[$0]?.isFinite != true }
        let idealExtra = automatic.reduce(CGFloat.zero) {
            $0 + max(0, measured[$1, default: 0] - $1.minimumWidth)
        }
        let scale = idealExtra > remaining ? remaining / idealExtra : 1
        for column in automatic {
            let extra = max(0, measured[column, default: 0] - column.minimumWidth) * scale
            widths[column, default: 0] += extra
            remaining -= extra
        }
        if automatic.contains(.message) {
            widths[.message, default: 0] += max(0, remaining)
        }
        self.widths = widths
    }

    private static func width(_ labels: some Sequence<String>, font: NSFont, max: CGFloat) -> CGFloat {
        var width: CGFloat = 0
        var measured = Set<String>()
        for label in labels where !label.isEmpty && measured.insert(label).inserted {
            width = Swift.max(width, ceil((label as NSString).size(withAttributes: [.font: font]).width) + 4)
            if width >= max { return max }
        }
        return width
    }
}

private struct StatusPanelHeader: View {
    let columns: StatusPanelColumns
    @Binding var sort: StatusPanelSort
    let screenResolution: StatusPanelResolution?
    let resize: (StatusPanelColumn, CGFloat, Bool) -> Void
    let reset: (StatusPanelColumn) -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        let handleWidth: CGFloat = 8
        HStack(spacing: StatusPanelColumns.spacing - handleWidth / 2) {
            ForEach(columns.visible, id: \.self) { column in
                let label = AppLocalization.string(column.title, locale: locale)
                HStack(spacing: 0) {
                    sortButton(column, label: label)
                        .frame(width: columns[column] - handleWidth / 2)
                    StatusPanelResizeHandle(
                        width: columns[column],
                        direction: 1,
                        label: label,
                        screenResolution: screenResolution,
                        resize: { width, finished in resize(column, width, finished) },
                        reset: { reset(column) }
                    )
                    .frame(width: handleWidth)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, StatusPanelColumns.leading)
        .padding(.trailing, StatusPanelColumns.actions - StatusPanelColumns.spacing)
        .frame(height: StatusPanelColumns.headerHeight)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func sortButton(_ column: StatusPanelColumn, label: String) -> some View {
        Button {
            sort.click(column)
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: label)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if sort.column == column {
                    Image(systemName: sort.direction == .ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .padding(.trailing, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.caption.weight(.semibold))
        .help(label)
        .accessibilityAddTraits(sort.column == column ? .isSelected : [])
        .accessibilityValue(sort.column == column
            ? AppLocalization.string(sort.direction == .ascending ? "Aufsteigend" : "Absteigend", locale: locale)
            : "")
        .accessibilityIdentifier("sort-\(column.rawValue)")
    }

}

private struct StatusPanelResizeHandle: NSViewRepresentable {
    let width: CGFloat
    let direction: CGFloat
    let label: String
    let screenResolution: StatusPanelResolution?
    let resize: (CGFloat, Bool) -> Void
    let reset: () -> Void
    @Environment(\.locale) private var locale

    func makeNSView(context: Context) -> HandleView { HandleView() }

    func updateNSView(_ view: HandleView, context: Context) {
        view.configuration = self
        view.setAccessibilityLabel(label)
        view.setAccessibilityValue(width)
        view.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(
                name: AppLocalization.string("Systemstandard", locale: locale),
                handler: {
                    reset()
                    return true
                }
            ),
        ])
    }

    final class HandleView: NSView {
        var configuration: StatusPanelResizeHandle? {
            didSet {
                if oldValue?.screenResolution != configuration?.screenResolution {
                    start = nil
                    didDrag = false
                }
            }
        }
        private var start: (x: CGFloat, width: CGFloat)?
        private var didDrag = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            setAccessibilityElement(true)
            setAccessibilityRole(.slider)
            addTrackingArea(NSTrackingArea(
                rect: .zero,
                options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
                owner: self,
                userInfo: nil
            ))
        }

        required init?(coder: NSCoder) { nil }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseEntered(with event: NSEvent) { NSCursor.resizeLeftRight.set() }

        override func mouseMoved(with event: NSEvent) { NSCursor.resizeLeftRight.set() }

        override func mouseExited(with event: NSEvent) {
            if start == nil, NSCursor.current == .resizeLeftRight { NSCursor.arrow.set() }
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.separatorColor.setFill()
            NSBezierPath(rect: NSRect(
                x: bounds.midX - 0.5, y: bounds.midY - 9, width: 1, height: 18
            )).fill()
        }

        override func mouseDown(with event: NSEvent) {
            guard let configuration, let window else { return }
            didDrag = false
            start = (window.convertPoint(toScreen: event.locationInWindow).x, configuration.width)
        }

        override func mouseDragged(with event: NSEvent) {
            guard start != nil else { return }
            NSCursor.resizeLeftRight.set()
            didDrag = true
            applyDrag(event, finished: false)
        }

        override func mouseUp(with event: NSEvent) {
            if didDrag {
                applyDrag(event, finished: true)
            } else if start != nil, event.clickCount == 2 {
                configuration?.reset()
            }
            start = nil
            if !visibleRect.contains(convert(event.locationInWindow, from: nil)), NSCursor.current == .resizeLeftRight {
                NSCursor.arrow.set()
            }
        }

        override func accessibilityPerformIncrement() -> Bool { adjust(by: 24) }

        override func accessibilityPerformDecrement() -> Bool { adjust(by: -24) }

        private func adjust(by amount: CGFloat) -> Bool {
            guard let configuration else { return false }
            configuration.resize(configuration.width + amount, true)
            return true
        }

        private func applyDrag(_ event: NSEvent, finished: Bool) {
            guard let start, let configuration, let window else { return }
            let delta = window.convertPoint(toScreen: event.locationInWindow).x - start.x
            configuration.resize(start.width + delta * configuration.direction, finished)
        }
    }
}

private struct StatusPanelIssueRow: View {
    let issue: MonitoringIssue
    let sourceName: String
    let columns: StatusPanelColumns
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: StatusPanelColumns.spacing) {
            ForEach(columns.visible, id: \.self) { column in
                cell(column)
                    .frame(width: columns[column], alignment: cellAlignment(column))
            }
        }
        .padding(.leading, StatusPanelColumns.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private func cell(_ column: StatusPanelColumn) -> some View {
        switch column {
        case .source:
            Text(verbatim: sourceName)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
                .help(sourceName)
        case .host:
            Text(verbatim: issue.hostName)
                .font(.callout.weight(.medium))
                .lineLimit(2)
                .help(issue.hostName)
        case .service:
            let name = issue.kind == .service ? issue.displayName : ""
            Text(verbatim: name)
                .font(.callout.weight(.medium))
                .lineLimit(2)
                .help(name)
        case .message:
            Text(verbatim: summaryText)
                .font(.callout)
                .lineLimit(2)
                .help([checkStateText, summaryText].compactMap { $0 }.joined(separator: "\n"))
        case .duration:
            Text(verbatim: durationText ?? "")
                .font(.caption.monospacedDigit())
                .lineLimit(2)
        case .attempt:
            Text(verbatim: attemptText ?? "")
                .font(.caption.monospacedDigit())
                .lineLimit(2)
        case .nextCheck:
            if let nextCheck = issue.nextCheckAt {
                Text(timerInterval: min(.now, nextCheck)...nextCheck, pauseTime: nextCheck)
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
                    .help(checkDate(nextCheck))
            } else {
                Text(verbatim: "—")
                    .font(.caption)
            }
        case .coverage:
            if issue.isAcknowledged || issue.isInDowntime {
                Image(systemName: issue.isInDowntime ? "calendar.badge.clock" : "checkmark.message")
                    .foregroundStyle(.secondary)
                    .help(coverageText)
            } else {
                Color.clear
            }
        }
    }

    private func cellAlignment(_ column: StatusPanelColumn) -> Alignment {
        switch column {
        case .duration, .attempt, .nextCheck: .trailing
        case .coverage: .center
        default: .leading
        }
    }

    private func checkDate(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: locale))
    }

    private var severityText: String {
        IssueFilterState(issue).localizedName(locale: locale)
    }

    private var summaryText: String {
        let summary = issue.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedSummary = summary.lowercased(with: locale)
        let knownPrefixes = ["CRITICAL", "WARNING", "UNKNOWN", "DOWN", severityText]
        let alreadyIncludesState = knownPrefixes.contains { prefix in
            let normalizedPrefix = prefix.lowercased(with: locale)
            return normalizedSummary == normalizedPrefix
                || normalizedSummary.hasPrefix("\(normalizedPrefix):")
                || normalizedSummary.hasPrefix("\(normalizedPrefix) ")
                || normalizedSummary.hasPrefix("\(normalizedPrefix) ·")
        }
        return alreadyIncludesState ? summary : "\(severityText) · \(summary)"
    }

    private var durationText: String? {
        guard let stateChangedAt = issue.stateChangedAt else { return nil }
        let interval = max(0, Date.now.timeIntervalSince(stateChangedAt))
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        formatter.zeroFormattingBehavior = .dropAll
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        formatter.calendar = calendar
        return formatter.string(from: interval)
    }

    private var attemptText: String? {
        guard let checkAttempt = issue.checkAttempt,
              let maxCheckAttempts = issue.maxCheckAttempts else {
            return nil
        }
        return "\(checkAttempt)/\(maxCheckAttempts)"
    }

    private var coverageText: String {
        switch (issue.isAcknowledged, issue.isInDowntime) {
        case (true, true):
            return AppLocalization.string("Quittiert · Wartungszeit", locale: locale)
        case (true, false):
            return AppLocalization.string("Quittiert", locale: locale)
        case (false, true):
            return AppLocalization.string("Wartungszeit", locale: locale)
        case (false, false):
            return ""
        }
    }

    private var checkStateText: String? {
        guard issue.severity != .pending else { return nil }
        return issue.activity.isSoftState.map { $0 ? "Soft State" : "Hard State" }
    }

    private var accessibilityText: String {
        let visibleValues: [String?] = columns.visible.map { column in
            switch column {
            case .source: sourceName
            case .host: issue.hostName
            case .service: issue.kind == .service ? issue.displayName : nil
            case .message: issue.summary
            case .duration: durationText
            case .attempt: attemptText
            case .nextCheck: issue.nextCheckAt.map(checkDate)
            case .coverage: coverageText
            }
        }
        return ([severityText, checkStateText] + visibleValues)
            .compactMap { value in
                guard let value, !value.isEmpty else { return nil }
                return value
            }
            .joined(separator: ", ")
    }
}

extension IssueFilterCondition {
    func localizedName(locale: Locale) -> String {
        switch self {
        case .downtime: AppLocalization.string("Wartungszeit", locale: locale)
        case .acknowledged: AppLocalization.string("Quittiert", locale: locale)
        case .flapping: "Flapping"
        case .notificationsDisabled: AppLocalization.string("Benachrichtigungen deaktiviert", locale: locale)
        case .softState: "Soft State"
        }
    }
}

extension IssueFilterState {
    func localizedName(locale: Locale) -> String {
        switch self {
        case .pending: AppLocalization.string("Ausstehend", locale: locale)
        case .down: "DOWN"
        case .unreachable: AppLocalization.string("Nicht erreichbar", locale: locale)
        case .critical: AppLocalization.string("Kritisch", locale: locale)
        case .warning: AppLocalization.string("Warnung", locale: locale)
        case .unknown: AppLocalization.string("Unbekannt", locale: locale)
        }
    }

    var abbreviation: String {
        switch self {
        case .pending: "P"
        case .down: "D"
        case .unreachable: "UNR"
        case .critical: "C"
        case .warning: "W"
        case .unknown: "U"
        }
    }
}
