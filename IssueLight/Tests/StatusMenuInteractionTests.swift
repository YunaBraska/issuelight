import AppKit
import IssueLightCore
import SwiftUI
import XCTest

@MainActor
final class StatusMenuInteractionTests: XCTestCase {
    func testMenuPanelWindowFitsScreenOnOpenMoveAndResize() {
        let screens = NSScreen.screens
        XCTAssertFalse(screens.isEmpty)
        for screen in screens {
            assertPanelPlacement(on: screen)
        }
    }

    private func assertPanelPlacement(on screen: NSScreen) {
        let visible = screen.visibleFrame
        let initial = NSRect(x: visible.minX - 100, y: visible.midY, width: 300, height: 100)
        let window = NSWindow(contentRect: initial, styleMask: [.borderless], backing: .buffered, defer: false)
        window.alphaValue = 0
        var attachedScreen: StatusPanelScreen?
        window.contentView = NSHostingView(rootView: Color.clear.background {
            StatusMenuWindowPlacement { attachedScreen = $0 }.frame(width: 0, height: 0)
        })
        window.setFrame(initial, display: false)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertEqual(window.frame.minX, visible.minX)
        XCTAssertEqual(window.frame.minY, initial.minY, accuracy: 0.5)
        XCTAssertEqual(attachedScreen?.resolution, StatusPanelResolution(size: screen.frame.size))
        XCTAssertEqual(attachedScreen?.visibleSize, visible.size)

        window.setFrameOrigin(NSPoint(x: visible.maxX - 200, y: visible.maxY - 30))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertEqual(window.frame.maxX, visible.maxX, accuracy: 1)
        XCTAssertEqual(window.frame.maxY, visible.maxY, accuracy: 1)

        window.setFrame(NSRect(
            x: visible.minX - 30, y: visible.minY - 30,
            width: visible.width + 60, height: visible.height + 60
        ), display: false)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertEqual(window.frame, visible)
    }

    func testMenuBarLighthouseUsesVisibleNativeTemplateImage() throws {
        let image = try XCTUnwrap(
            IssueLightResources.bundle
                .image(forResource: NSImage.Name("MenuBarLighthouse"))
        )

        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.size, NSSize(width: 18, height: 18))
    }

    func testMenuBarShowsLighthouseOnlyWhenThereAreNoIssueCounts() {
        let issue = MonitoringIssue(
            sourceID: UUID(),
            nativeID: "critical-service",
            kind: .service,
            hostName: "api-01",
            serviceName: "Health",
            displayName: "Health",
            severity: .critical,
            summary: "Unavailable",
            isAcknowledged: false,
            isInDowntime: false
        )
        let counts = MenuBarIssueCounts(issues: [issue])
        let maximumSize = CGSize(width: 200, height: 40)
        let labelSize = NativeViewRenderer.fittingSize(
            for: StatusMenuLabel(
                counts: counts,
                accessibilityText: "One critical issue"
            )
            .font(.system(size: 14)),
            maximumSize: maximumSize
        )
        let countOnlySize = NativeViewRenderer.fittingSize(
            for: Text(verbatim: counts.compactText)
                .monospacedDigit()
                .font(.system(size: 14)),
            maximumSize: maximumSize
        )
        let emptySize = NativeViewRenderer.fittingSize(
            for: StatusMenuLabel(
                counts: MenuBarIssueCounts(issues: []),
                accessibilityText: "All clear"
            )
            .font(.system(size: 14)),
            maximumSize: maximumSize
        )

        XCTAssertEqual(labelSize.width, countOnlySize.width, accuracy: 0.5)
        XCTAssertEqual(labelSize.height, countOnlySize.height, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(emptySize.width, 17)
        XCTAssertGreaterThanOrEqual(emptySize.height, 17)
    }

    func testSSHSettingsDisclosureRespondsAcrossTheEntireRow() {
        var isExpanded = false
        let view = SSHSettingsDisclosureRow(
            isExpanded: Binding(
                get: { isExpanded },
                set: { isExpanded = $0 }
            )
        )
        .environment(\.locale, Locale(identifier: "de_DE"))
        .environment(\.colorScheme, .light)

        NativeViewRenderer.click(
            CGPoint(x: 496, y: 14),
            in: view,
            size: CGSize(width: 500, height: 28)
        )

        XCTAssertTrue(isExpanded)
    }

    func testSSHTunnelSettingsRenderAutomaticDefaultsAtCompactWidth() throws {
        let view = Form {
            SSHTunnelSettingsView(
                host: .constant(""),
                username: .constant(""),
                port: .constant(""),
                identityFilePath: .constant(""),
                preferredLocalPort: .constant(""),
                automaticHost: "monitoring.internal",
                chooseIdentity: {}
            )
        }
        .formStyle(.grouped)
        .environment(\.locale, Locale(identifier: "de_DE"))
        .environment(\.colorScheme, .light)

        let size = CGSize(width: 500, height: 260)
        XCTAssertTrue(NativeViewRenderer.exerciseWindow(for: view, size: size))
        XCTAssertTrue(
            NativeViewRenderer.exerciseWindow(
                for: view.environment(\.dynamicTypeSize, .accessibility1),
                size: CGSize(width: 500, height: 360)
            )
        )
        if let outputPath = ProcessInfo.processInfo.environment[
            "ISSUELIGHT_SSH_SETTINGS_SCREENSHOT_PATH"
        ] {
            let pngData = try NativeViewRenderer.pngData(for: view, size: size)
            XCTAssertGreaterThan(pngData.count, 10_000)
            try pngData.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        }
        if let outputPath = ProcessInfo.processInfo.environment[
            "ISSUELIGHT_SSH_SETTINGS_LARGE_TEXT_SCREENSHOT_PATH"
        ] {
            let pngData = try NativeViewRenderer.pngData(
                for: view.environment(\.dynamicTypeSize, .accessibility1),
                size: CGSize(width: 500, height: 360)
            )
            XCTAssertGreaterThan(pngData.count, 10_000)
            try pngData.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        }
    }

    func testSourceFilterEditorRendersExistingRulesInANativeWindow() throws {
        var source = MonitoringSource(
            name: "Infrastructure",
            providerID: Icinga2Provider.id,
            endpoint: URL(string: "https://monitoring.example.test")!,
            authentication: .basic(username: "operator")
        )
        var filter = SourceIssueFilter()
        filter.hostConditions.insert(.downtime)
        filter.serviceConditions.insert(.acknowledged)
        filter.patterns = [
            .init(service: "apt", states: [.warning, .pending, .unknown, .critical]),
            .init(service: "qnap-*", states: [.warning, .pending, .unknown, .critical]),
            .init(host: "edge-*", states: [.down, .unreachable]),
        ]
        source.issueFilter = filter
        let sourceID = source.id
        let issues = [("db-01", "apt"), ("db-02", "apt"), ("nas-01", "qnap-backup"), ("db-01", "HTTP")]
            .map { host, service in
                MonitoringIssue(
                    sourceID: sourceID, nativeID: "\(host)!\(service)", kind: .service,
                    hostName: host, serviceName: service, displayName: service, severity: .critical,
                    summary: "Critical", isAcknowledged: false, isInDowntime: false
                )
            }
        var savedFilter: SourceIssueFilter?
        let view = SourceIssueFilterEditor(source: source, issues: issues) { settings in
            savedFilter = settings
            return true
        }
        .environment(\.locale, Locale(identifier: "de"))
        .environment(\.colorScheme, .light)
        let size = CGSize(width: 620, height: 540)
        XCTAssertTrue(NativeViewRenderer.exerciseWindow(for: view, size: size))
        let screenshot = try NativeViewRenderer.pngData(for: view, size: size)
        XCTAssertGreaterThan(screenshot.count, 10_000)
        if let path = ProcessInfo.processInfo.environment["ISSUELIGHT_SOURCE_FILTER_SCREENSHOT_PATH"] {
            try screenshot.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        NativeViewRenderer.click(
            [
                CGPoint(x: 38, y: 410), CGPoint(x: 338, y: 364), CGPoint(x: 38, y: 279),
                CGPoint(x: 387, y: 506), CGPoint(x: 573, y: 147), CGPoint(x: 565, y: 28),
            ],
            in: view,
            size: size
        )
        XCTAssertEqual(savedFilter?.hostConditions, [])
        XCTAssertEqual(savedFilter?.serviceConditions, [.acknowledged, .flapping])
        XCTAssertEqual(savedFilter?.hideServicesOfHostsInDowntime, true)
        XCTAssertEqual(savedFilter?.showPendingChecks, true)
        XCTAssertEqual(savedFilter?.patterns, Array(filter.patterns.prefix(2)))
    }

    func testPortNumberFormatNeverAddsLocaleGrouping() {
        XCTAssertEqual(
            PortNumberField.format.locale(Locale(identifier: "de_DE")).format(3_389),
            "3389"
        )
        XCTAssertEqual(
            PortNumberField.format.locale(Locale(identifier: "sv_SE")).format(22_222),
            "22222"
        )
    }

    func testSettingsWindowConfigurationRestoresNativeResizeBehavior() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 648),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let configurationView = SettingsWindowConfigurationView()
        window.contentView = configurationView

        window.styleMask.remove(.resizable)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))

        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertEqual(window.contentMinSize, NSSize(width: 760, height: 560))
        XCTAssertEqual(window.contentMaxSize.width, CGFloat.greatestFiniteMagnitude)
        XCTAssertEqual(window.contentMaxSize.height, CGFloat.greatestFiniteMagnitude)
    }

    func testSettingsReportsOpenUntilClosedAndCanReopenTheSameWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 648),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let configurationView = SettingsWindowConfigurationView()
        var changes: [Bool] = []
        configurationView.windowOpenChanged = { changes.append($0) }
        window.contentView = configurationView
        XCTAssertTrue(changes.isEmpty)

        let center = NotificationCenter.default
        center.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertEqual(changes, [true])

        center.post(name: NSWindow.didResignKeyNotification, object: window)
        center.post(name: NSWindow.didMiniaturizeNotification, object: window)
        center.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertEqual(changes, [true])

        window.close()
        XCTAssertEqual(changes, [true, false])

        center.post(name: NSWindow.didBecomeKeyNotification, object: window)
        center.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertEqual(changes, [true, false, true, false])
    }

    func testSettingsButtonRespondsToPointerClick() {
        var openedSettings = false
        let view = StatusMenuContent(
            hasConfiguredSource: false,
            hasEnabledSource: false,
            hasActiveSnapshot: false,
            actionableIssues: [],
            coveredIssues: [],
            sourceNames: [:],
            sourceFailures: [],
            filters: PanelFilterSettings(
                defaults: UserDefaults(suiteName: "StatusMenuInteractionTests.\(UUID().uuidString)")!
            ),
            refreshState: .notConfigured,
            actionError: nil,
            supportedActions: { _ in [] },
            activeActionIssueIDs: [],
            openSettings: { openedSettings = true },
            quitApplication: {},
            openIssue: { _ in },
            openSSH: { _ in },
            openRDP: { _ in },
            hasSSH: { _ in false },
            hasRDP: { _ in false },
            performRecheck: { _ in },
            requestAcknowledgement: { _ in },
            requestDowntime: { _ in },
            dismissActionError: {}
        )
        .environment(\.locale, Locale(identifier: "de_DE"))
        .environment(\.colorScheme, .light)

        NativeViewRenderer.click(
            CGPoint(x: 657, y: 194),
            in: view,
            size: CGSize(width: 720, height: 220)
        )

        XCTAssertTrue(openedSettings)
    }

    func testPanelFilterCanShowProblemsWhenSourceRulesHideEveryRow() {
        let sourceID = UUID()
        let suiteName = "StatusMenuInteractionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let filters = PanelFilterSettings(defaults: defaults)
        let view = StatusMenuContent(
            hasConfiguredSource: true,
            hasEnabledSource: true,
            hasActiveSnapshot: true,
            actionableIssues: [],
            coveredIssues: [],
            sourceNames: [sourceID: "Production"],
            sourceFailures: [],
            filters: filters,
            refreshState: .current,
            actionError: nil,
            supportedActions: { _ in [] },
            activeActionIssueIDs: [],
            openSettings: {},
            quitApplication: {},
            openIssue: { _ in },
            openSSH: { _ in },
            openRDP: { _ in },
            hasSSH: { _ in false },
            hasRDP: { _ in false },
            performRecheck: { _ in },
            requestAcknowledgement: { _ in },
            requestDowntime: { _ in },
            dismissActionError: {},
            sourceExcludedCount: 6,
            visibleScreenSize: CGSize(width: 744, height: 324)
        )
        .environment(\.locale, Locale(identifier: "de"))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

        NativeViewRenderer.click(
            [CGPoint(x: 620, y: 276), CGPoint(x: 20, y: 199)],
            in: view,
            size: CGSize(width: 720, height: 300)
        )

        XCTAssertTrue(filters.includesSourceExclusions)
    }

    func testQuitButtonRespondsToPointerClick() {
        var quitApplication = false
        let view = StatusMenuContent(
            hasConfiguredSource: false,
            hasEnabledSource: false,
            hasActiveSnapshot: false,
            actionableIssues: [],
            coveredIssues: [],
            sourceNames: [:],
            sourceFailures: [],
            filters: PanelFilterSettings(
                defaults: UserDefaults(suiteName: "StatusMenuInteractionTests.\(UUID().uuidString)")!
            ),
            refreshState: .notConfigured,
            actionError: nil,
            supportedActions: { _ in [] },
            activeActionIssueIDs: [],
            openSettings: {},
            quitApplication: { quitApplication = true },
            openIssue: { _ in },
            openSSH: { _ in },
            openRDP: { _ in },
            hasSSH: { _ in false },
            hasRDP: { _ in false },
            performRecheck: { _ in },
            requestAcknowledgement: { _ in },
            requestDowntime: { _ in },
            dismissActionError: {}
        )
        .environment(\.locale, Locale(identifier: "de_DE"))
        .environment(\.colorScheme, .light)

        NativeViewRenderer.click(
            CGPoint(x: 694, y: 194),
            in: view,
            size: CGSize(width: 720, height: 220)
        )

        XCTAssertTrue(quitApplication)
    }

    func testPanelWidensForLongNamesAndQuickActionsRemainClickable() throws {
        let sourceID = UUID()
        let issue = MonitoringIssue(
            sourceID: sourceID,
            nativeID: "db-01!Disk",
            kind: .service,
            hostName: "production-europe-west-database-03",
            serviceName: "PostgreSQL replication slot lag",
            displayName: "PostgreSQL replication slot lag",
            severity: .critical,
            summary: "CRITICAL: the replication queue has exceeded its safe operating threshold for twelve minutes. The replica is 532 MB behind the primary.",
            stateChangedAt: Date(timeIntervalSinceNow: -180),
            nextCheckAt: Date(timeIntervalSinceNow: 195),
            checkAttempt: 3,
            maxCheckAttempts: 4,
            isAcknowledged: false,
            isInDowntime: false
        )
        var opened = 0
        var rechecked = 0
        var acknowledged = 0
        var scheduledDowntime = 0
        let view = StatusMenuContent(
            hasConfiguredSource: true,
            hasEnabledSource: true,
            hasActiveSnapshot: true,
            actionableIssues: [issue],
            coveredIssues: [],
            sourceNames: [sourceID: "Production Europe West"],
            sourceFailures: [],
            filters: PanelFilterSettings(
                defaults: UserDefaults(suiteName: "StatusMenuInteractionTests.\(UUID().uuidString)")!
            ),
            refreshState: .current,
            actionError: nil,
            supportedActions: { _ in [.recheck, .acknowledge, .scheduleDowntime] },
            activeActionIssueIDs: [],
            openSettings: {},
            quitApplication: {},
            openIssue: { _ in opened += 1 },
            openSSH: { _ in },
            openRDP: { _ in },
            hasSSH: { _ in true },
            hasRDP: { _ in true },
            performRecheck: { _ in rechecked += 1 },
            requestAcknowledgement: { _ in acknowledged += 1 },
            requestDowntime: { _ in scheduledDowntime += 1 },
            dismissActionError: {},
            visibleScreenSize: CGSize(width: 1440, height: 900)
        )
        .environment(\.locale, Locale(identifier: "de_DE"))
        .environment(\.colorScheme, .light)

        let fittedSize = NativeViewRenderer.fittingSize(
            for: view,
            maximumSize: CGSize(width: 1260, height: 520)
        )
        let largerTextSize = NativeViewRenderer.fittingSize(
            for: view.environment(\.dynamicTypeSize, .accessibility1),
            maximumSize: CGSize(width: 1260, height: 520)
        )
        NativeViewRenderer.click(
            [CGPoint(x: 300, y: 3), CGPoint(x: 300, y: 35)], in: view, size: fittedSize
        )
        NativeViewRenderer.click(CGPoint(x: fittedSize.width - 76, y: 19), in: view, size: fittedSize)
        NativeViewRenderer.click(CGPoint(x: fittedSize.width - 48, y: 19), in: view, size: fittedSize)
        NativeViewRenderer.click(CGPoint(x: fittedSize.width - 20, y: 19), in: view, size: fittedSize)

        XCTAssertGreaterThan(fittedSize.width, 1140)
        XCTAssertEqual(fittedSize.height, 117, accuracy: 1)
        XCTAssertGreaterThan(largerTextSize.height, fittedSize.height)
        XCTAssertEqual(opened, 2)
        XCTAssertEqual(rechecked, 1)
        XCTAssertEqual(acknowledged, 1)
        XCTAssertEqual(scheduledDowntime, 1)
        if let path = ProcessInfo.processInfo.environment["ISSUELIGHT_WIDE_PANEL_SCREENSHOT_PATH"] {
            try NativeViewRenderer.pngData(for: view, size: fittedSize)
                .write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    func testTableHeaderCyclesSortAndSupportsColumnAndPanelResize() throws {
        let suite = "IssueLight.SortPanel.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sourceID = UUID()
        let issues = ["node-2", "node-10", "node-1"].map { host in
            MonitoringIssue(
                sourceID: sourceID, nativeID: host, kind: .host, hostName: host,
                serviceName: nil, displayName: host, severity: .critical, summary: "Down",
                isAcknowledged: false, isInDowntime: false
            )
        }
        let sourceNames = [sourceID: "Production"]
        let screen = CGSize(width: 940, height: 650)
        let columns = StatusPanelColumns(
            sourceNames: sourceNames.values, issues: issues, textScale: 1, availableWidth: screen.width - 24
        )
        var opened: [String] = []
        func panel(defaults: UserDefaults, displaySize: CGSize, visibleSize: CGSize? = nil) throws -> some View {
            let resolution = try XCTUnwrap(StatusPanelResolution(size: displaySize))
            let settings = StatusPanelWidthSettings(defaults: defaults)
            return StatusMenuContent(
                hasConfiguredSource: true, hasEnabledSource: true, hasActiveSnapshot: true,
                actionableIssues: issues, coveredIssues: [], sourceNames: sourceNames, sourceFailures: [],
                filters: PanelFilterSettings(defaults: defaults),
                refreshState: .current, actionError: nil, supportedActions: { _ in [] }, activeActionIssueIDs: [],
                openSettings: {}, quitApplication: {}, openIssue: { opened.append($0.hostName) },
                openSSH: { _ in }, openRDP: { _ in }, hasSSH: { _ in false }, hasRDP: { _ in false },
                performRecheck: { _ in }, requestAcknowledgement: { _ in }, requestDowntime: { _ in },
                dismissActionError: {}, visibleScreenSize: visibleSize ?? displaySize,
                screenResolution: resolution,
                preferredWidths: settings.widths(for: resolution),
                saveWidth: { settings.setWidth($0, column: $1, for: resolution) }
            )
        }

        let view = try panel(defaults: defaults, displaySize: screen)
        let size = NativeViewRenderer.fittingSize(for: view, maximumSize: screen)
        let hostX = StatusPanelColumns.leading + columns[.source] + StatusPanelColumns.spacing + 12
        let header = CGPoint(x: hostX, y: 3 * 39 + 14)
        let first = CGPoint(x: hostX, y: 2 * 39 + 19)
        NativeViewRenderer.click([first, header, first, header, first, header, first], in: view, size: size)

        XCTAssertEqual(opened, ["node-2", "node-1", "node-10", "node-2"])

        if let output = ProcessInfo.processInfo.environment["ISSUELIGHT_SORTED_PANEL_SCREENSHOT_DIR"] {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try NativeViewRenderer.pngData(for: view, size: size, afterClicking: [header])
                .write(to: directory.appendingPathComponent("Ascending.png"), options: .atomic)
            try NativeViewRenderer.pngData(for: view, size: size, afterClicking: [header, header])
                .write(to: directory.appendingPathComponent("Descending.png"), options: .atomic)
        }

        let columnEdge = hostX - 12 + columns[.host] - 1
        let from = CGPoint(x: columnEdge, y: header.y)
        let to = CGPoint(x: columnEdge + 440, y: header.y)
        XCTAssertTrue(NativeViewRenderer.showsResizeCursor(at: from, in: view, size: size))
        NativeViewRenderer.drag(from: from, to: to, in: view, size: size)
        let savedHostWidth = defaults.double(forKey: "panel.screen.940x650.columnWidth.host")
        XCTAssertEqual(savedHostWidth, columns[.host] + 440, accuracy: 1)

        let fromEdge = CGPoint(x: 4, y: first.y)
        let beyondScreen = CGPoint(x: -600, y: first.y)
        XCTAssertTrue(NativeViewRenderer.showsResizeCursor(at: fromEdge, in: view, size: size))
        NativeViewRenderer.drag(from: fromEdge, to: beyondScreen, in: view, size: size)
        let reopenedDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let reopened = try panel(defaults: reopenedDefaults, displaySize: screen)
        let reopenedSize = NativeViewRenderer.fittingSize(for: reopened, maximumSize: screen)
        XCTAssertEqual(reopenedSize.width, screen.width - 24, accuracy: 1)
        XCTAssertEqual(reopenedDefaults.double(forKey: "panel.screen.940x650.width"), reopenedSize.width, accuracy: 1)

        let reopenedColumns = StatusPanelColumns(
            sourceNames: sourceNames.values, issues: issues, textScale: 1,
            availableWidth: screen.width - 24, preferredWidth: reopenedSize.width,
            overrides: [.host: savedHostWidth]
        )
        let reopenedEdge = StatusPanelColumns.leading + reopenedColumns[.source] + StatusPanelColumns.spacing
            + reopenedColumns[.host] - 1
        NativeViewRenderer.drag(
            from: CGPoint(x: reopenedEdge, y: header.y),
            to: CGPoint(x: reopenedEdge - 40, y: header.y),
            in: reopened, size: reopenedSize, clickCount: 2
        )
        let editedHostWidth = reopenedDefaults.double(forKey: "panel.screen.940x650.columnWidth.host")
        XCTAssertEqual(editedHostWidth, savedHostWidth - 40, accuracy: 1)

        let largerScreen = CGSize(width: 1200, height: 800)
        let largerPanel = try panel(defaults: reopenedDefaults, displaySize: largerScreen)
        let inheritedSize = NativeViewRenderer.fittingSize(for: largerPanel, maximumSize: largerScreen)
        XCTAssertEqual(inheritedSize.width, reopenedSize.width, accuracy: 1)
        XCTAssertNil(reopenedDefaults.object(forKey: "panel.screen.1200x800.width"))
        NativeViewRenderer.drag(from: fromEdge, to: beyondScreen, in: largerPanel, size: inheritedSize)
        XCTAssertEqual(reopenedDefaults.double(forKey: "panel.screen.1200x800.width"), largerScreen.width - 24, accuracy: 1)
        XCTAssertEqual(reopenedDefaults.double(forKey: "panel.screen.1200x800.columnWidth.host"), editedHostWidth, accuracy: 1)
        XCTAssertEqual(reopenedDefaults.double(forKey: "panel.screen.940x650.width"), reopenedSize.width, accuracy: 1)

        let reducedWorkArea = CGSize(width: 1100, height: 730)
        let reducedPanel = try panel(defaults: reopenedDefaults, displaySize: largerScreen, visibleSize: reducedWorkArea)
        let reducedSize = NativeViewRenderer.fittingSize(for: reducedPanel, maximumSize: reducedWorkArea)
        XCTAssertEqual(reducedSize.width, reducedWorkArea.width - 24, accuracy: 1)
        XCTAssertEqual(reopenedDefaults.double(forKey: "panel.screen.1200x800.width"), largerScreen.width - 24, accuracy: 1)
    }

    func testManualColumnsKeepTheirWidthsWhenTheTableNeedsHorizontalScrolling() {
        let columns = StatusPanelColumns(
            sourceNames: ["Office"], issues: [], textScale: 1, availableWidth: 1000,
            preferredWidth: 550, overrides: [.host: 310, .message: 340]
        )

        XCTAssertEqual(columns.panelWidth, 550)
        XCTAssertEqual(columns[.host], 310)
        XCTAssertEqual(columns[.message], 340)
        XCTAssertGreaterThan(columns.tableWidth, columns.panelWidth)
    }

    func testWidthSettingsChooseTheNearestSmallerProfileAndKeepCustomProfilesIndependent() throws {
        let suite = "IssueLight.DisplayWidths.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(710, forKey: "panel.width")
        defaults.set(104, forKey: "panel.columnWidth.host")
        let small = try XCTUnwrap(StatusPanelResolution(size: CGSize(width: 1280, height: 720)))
        let medium = try XCTUnwrap(StatusPanelResolution(size: CGSize(width: 1280, height: 800)))
        let large = try XCTUnwrap(StatusPanelResolution(size: CGSize(width: 1920, height: 1080)))
        let larger = try XCTUnwrap(StatusPanelResolution(size: CGSize(width: 2560, height: 1440)))
        let settings = StatusPanelWidthSettings(defaults: defaults)

        settings.setWidth(800, column: nil, for: small)
        settings.setWidth(110, column: .host, for: small)
        settings.setWidth(1200, column: nil, for: large)
        XCTAssertEqual(settings.widths(for: medium), StatusPanelWidths(panel: 800, columns: [.host: 110]))
        XCTAssertEqual(settings.widths(for: larger), StatusPanelWidths(panel: 1200, columns: [.host: 110]))
        settings.setWidth(130, column: .host, for: medium)
        settings.setWidth(170, column: .host, for: small)

        let reloaded = StatusPanelWidthSettings(defaults: defaults)
        XCTAssertEqual(reloaded.widths(for: small), StatusPanelWidths(panel: 800, columns: [.host: 170]))
        XCTAssertEqual(reloaded.widths(for: medium), StatusPanelWidths(panel: 800, columns: [.host: 130]))
        XCTAssertEqual(reloaded.widths(for: large), StatusPanelWidths(panel: 1200, columns: [.host: 110]))
        reloaded.setWidth(0, column: .host, for: medium)
        reloaded.setWidth(0, column: nil, for: medium)
        XCTAssertEqual(StatusPanelWidthSettings(defaults: defaults).widths(for: medium), StatusPanelWidths())

        let smallest = try XCTUnwrap(StatusPanelResolution(size: CGSize(width: 1024, height: 768)))
        XCTAssertEqual(reloaded.widths(for: smallest), StatusPanelWidths(panel: 710, columns: [.host: 104]))
    }

    func testDesktopNotificationSwitchHandlesGrantDisableAndSystemSettings() throws {
        let size = CGSize(width: 620, height: 370)
        let suiteName = "IssueLightDesktopNotificationSwitch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let client = RecordingNotificationCenterClient()
        let coordinator = IssueNotificationCoordinator(
            policyStore: IssueNotificationPolicyStore(defaults: defaults),
            notificationCenter: client,
            locale: Locale(identifier: "en")
        )
        let view = GeneralSettingsView(
            languageSettings: AppLanguageSettings(selection: .system),
            notificationCoordinator: coordinator
        )
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.colorScheme, .light)

        func capture(_ state: String) throws {
            if let directory = ProcessInfo.processInfo.environment["ISSUELIGHT_NOTIFICATION_SCREENSHOT_DIR"] {
                try NativeViewRenderer.pngData(for: view, size: size)
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent("Notifications-\(state).png"))
            }
        }

        let toggle = CGPoint(x: 570, y: 335)
        try capture("Off")
        NativeViewRenderer.click(toggle, in: view, size: size)
        XCTAssertTrue(coordinator.desktopNotificationsEnabled)
        XCTAssertEqual(client.authorizationRequests, 1)
        try capture("On")

        NativeViewRenderer.click(toggle, in: view, size: size)
        XCTAssertFalse(coordinator.desktopNotificationsEnabled)

        client.authorizationStatus = .denied
        NativeViewRenderer.click(toggle, in: view, size: size)
        XCTAssertFalse(coordinator.desktopNotificationsEnabled)
        XCTAssertEqual(client.authorizationRequests, 1)
        XCTAssertEqual(client.settingsOpens, 1)
        try capture("Permission")
    }

    func testGeneralSettingsRendersNativeMenuColorControlsAndResetRestoresDefaults() throws {
        let suite = "IssueLight.PanelColors.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let colors = PanelColorSettings(defaults: defaults)
        defaults.set(["warning": 0xFFFF00], forKey: "panel.colors")
        let oldColors = PanelColorSettings(defaults: defaults)
        XCTAssertEqual(NSColor(oldColors.palette.rowColor(for: .warning)).alphaComponent, 0.09, accuracy: 0.01)
        colors.setColor(Color(nsColor: .systemTeal.withAlphaComponent(0.42)), for: .warning)
        colors.setHoverColor(Color(nsColor: .systemBlue.withAlphaComponent(0.31)))
        XCTAssertEqual(NSColor(colors.palette.rowColor(for: .warning)).alphaComponent, 0.42, accuracy: 0.005)
        XCTAssertEqual(NSColor(colors.palette.hoverColor).alphaComponent, 0.31, accuracy: 0.005)
        XCTAssertEqual(NSColor(colors.palette.color(for: .warning)).alphaComponent, 1, accuracy: 0.005)
        XCTAssertNotEqual(colors.palette, PanelPalette())
        XCTAssertEqual(PanelColorSettings(defaults: defaults).palette, colors.palette)
        XCTAssertEqual(colors.palette.color(for: .critical), PanelPalette().color(for: .critical))

        let view = GeneralSettingsView(
            languageSettings: AppLanguageSettings(selection: .system),
            notificationCoordinator: IssueNotificationCoordinator(
                policyStore: IssueNotificationPolicyStore(defaults: defaults),
                notificationCenter: RecordingNotificationCenterClient(),
                locale: Locale(identifier: "en")
            ),
            panelColors: colors
        )
        .environment(\.locale, Locale(identifier: "en"))
        let size = CGSize(width: 720, height: 480)
        if let directory = ProcessInfo.processInfo.environment["ISSUELIGHT_NOTIFICATION_SCREENSHOT_DIR"] {
            try NativeViewRenderer.pngData(for: view, size: size)
                .write(to: URL(fileURLWithPath: directory).appendingPathComponent("Menu-Colors.png"))
        }
        let nativePicker = NSColorPanel.shared
        let previousOpacity = nativePicker.alphaValue
        nativePicker.alphaValue = 0
        defer {
            nativePicker.orderOut(nil)
            nativePicker.alphaValue = previousOpacity
        }
        NativeViewRenderer.click(CGPoint(x: 665, y: 253), in: view, size: size)
        XCTAssertTrue(nativePicker.isVisible)
        nativePicker.orderOut(nil)
        XCTAssertTrue(nativePicker.showsAlpha)
        NativeViewRenderer.click(CGPoint(x: 110, y: 73), in: view, size: size)
        XCTAssertEqual(colors.palette, PanelPalette())
        XCTAssertEqual(PanelColorSettings(defaults: defaults).palette, PanelPalette())
    }

    func testGeneralSettingsCheckboxPersistsColumnVisibility() throws {
        let suite = "IssueLight.ColumnVisibility.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = GeneralSettingsView(
            languageSettings: AppLanguageSettings(selection: .system),
            notificationCoordinator: IssueNotificationCoordinator(
                policyStore: IssueNotificationPolicyStore(defaults: defaults),
                notificationCenter: RecordingNotificationCenterClient(),
                locale: Locale(identifier: "en")
            )
        )
        .defaultAppStorage(defaults)
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.colorScheme, .light)
        let size = CGSize(width: 720, height: 620)
        if let directory = ProcessInfo.processInfo.environment["ISSUELIGHT_NOTIFICATION_SCREENSHOT_DIR"] {
            try NativeViewRenderer.pngData(for: settings, size: size)
                .write(to: URL(fileURLWithPath: directory).appendingPathComponent("Table-Columns.png"))
        }

        let hostCheckbox = CGPoint(x: 206, y: 112)
        NativeViewRenderer.click(hostCheckbox, in: settings, size: size)
        let saved = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(saved.object(forKey: "panel.column.host.visible") as? Bool, false)
        NativeViewRenderer.click(hostCheckbox, in: settings, size: size)
        XCTAssertEqual(saved.object(forKey: "panel.column.host.visible") as? Bool, true)
    }

    func testNextCheckColumnUsesScheduledIssuesAndSortsUndatedChecksLast() {
        let sourceID = UUID()
        func issue(_ name: String, nextCheck: Date?) -> MonitoringIssue {
            MonitoringIssue(
                sourceID: sourceID, nativeID: name, kind: .host, hostName: name,
                serviceName: nil, displayName: name, severity: .critical, summary: "Down",
                nextCheckAt: nextCheck, isAcknowledged: false, isInDowntime: false
            )
        }

        let unscheduled = issue("Not scheduled", nextCheck: nil)
        let later = issue("Later", nextCheck: Date(timeIntervalSince1970: 1_800_000_120))
        let earlier = issue("Earlier", nextCheck: Date(timeIntervalSince1970: 1_800_000_060))
        let entries = [unscheduled, later, earlier]
        let normal = StatusPanelColumns(sourceNames: ["Office"], issues: entries, textScale: 1, availableWidth: 1000)
        XCTAssertTrue(normal.visible.contains(.nextCheck))
        let hidden = StatusPanelColumns(
            sourceNames: ["Office"], issues: entries, textScale: 1, availableWidth: 1000,
            overrides: [.message: 340], hiddenColumns: [.host, .message, .nextCheck]
        )
        XCTAssertEqual(hidden.visible, [.source])
        let unavailable = StatusPanelColumns(
            sourceNames: ["Office"], issues: [unscheduled], textScale: 1, availableWidth: 1000,
            overrides: [.nextCheck: 105]
        )
        XCTAssertFalse(unavailable.visible.contains(.nextCheck))

        var sort = StatusPanelSort()
        sort.click(.nextCheck)
        XCTAssertEqual(sort.rows(entries, sourceNames: [:]), [earlier, later, unscheduled])
        sort.click(.nextCheck)
        XCTAssertEqual(sort.rows(entries, sourceNames: [:]), [later, earlier, unscheduled])
    }

    func testSourceSettingsShowOnlyTheSelectedSourcesNotificationPolicy() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("IssueLightSourcePolicy-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SourceStore(fileURL: directory.appendingPathComponent("sources.json"))
        let sources = ["Production", "Lab"].map { name in
            MonitoringSource(
                name: name,
                providerID: Icinga2Provider.id,
                endpoint: URL(string: "https://\(name.lowercased()).example.test:5665")!,
                authentication: .basic(username: "monitoring")
            )
        }
        try await store.save(sources)
        let model = IssueLightModel(
            sourceStore: store,
            providerRegistry: .builtIn(),
            passwordVault: KeychainVault(),
            identityCatalog: KeychainIdentityCatalog(),
            certificateCatalog: KeychainServerCertificateCatalog(vault: KeychainVault(
                bundleIdentifier: "berlin.yuna.issuelight.source-policy-tests"
            )),
            startsAutomatically: false
        )
        await model.load()
        var renderedSourceIDs = Set<UUID>()
        let view = SourceSetupView(model: model) { id in
            renderedSourceIDs.insert(id)
            return .constant(id == sources[0].id ? .criticalOnly : .disabled)
        }
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.colorScheme, .light)
        let size = CGSize(width: 920, height: 610)
        for source in sources {
            await model.selectSource(id: source.id)
            renderedSourceIDs.removeAll()
            XCTAssertTrue(NativeViewRenderer.exerciseWindow(for: view, size: size))
            XCTAssertEqual(renderedSourceIDs, [source.id])
        }
        if let directory = ProcessInfo.processInfo.environment["ISSUELIGHT_NOTIFICATION_SCREENSHOT_DIR"] {
            await model.selectSource(id: sources[0].id)
            try NativeViewRenderer.pngData(for: view, size: size)
                .write(to: URL(fileURLWithPath: directory).appendingPathComponent("Source-Policy.png"))
        }
    }

    func testHostExclusionFiltersPanelRowsAndMenuBarCountsTogether() {
        let sourceID = UUID()
        let hiddenIssue = MonitoringIssue(
            sourceID: sourceID,
            nativeID: "api-01!Health",
            kind: .service,
            hostName: "api-01",
            serviceName: "Health",
            displayName: "Health",
            severity: .critical,
            summary: "CRITICAL: unavailable",
            isAcknowledged: false,
            isInDowntime: false
        )
        let selectedIssue = MonitoringIssue(
            sourceID: sourceID,
            nativeID: "database-01!Replication",
            kind: .service,
            hostName: "database-01",
            serviceName: "Replication",
            displayName: "Replication",
            severity: .warning,
            summary: "WARNING: delayed",
            isAcknowledged: false,
            isInDowntime: false
        )
        let suiteName = "StatusMenuHostFilterTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let filters = PanelFilterSettings(defaults: defaults)
        filters.setHost(PanelHostSelection(issue: hiddenIssue), excluded: true)
        var openedIssueID: String?
        let view = StatusMenuContent(
            hasConfiguredSource: true,
            hasEnabledSource: true,
            hasActiveSnapshot: true,
            actionableIssues: [hiddenIssue, selectedIssue],
            coveredIssues: [],
            sourceNames: [sourceID: "Production"],
            sourceFailures: [],
            filters: filters,
            refreshState: .current,
            actionError: nil,
            supportedActions: { _ in [] },
            activeActionIssueIDs: [],
            openSettings: {},
            quitApplication: {},
            openIssue: { openedIssueID = $0.id },
            openSSH: { _ in },
            openRDP: { _ in },
            hasSSH: { _ in false },
            hasRDP: { _ in false },
            performRecheck: { _ in },
            requestAcknowledgement: { _ in },
            requestDowntime: { _ in },
            dismissActionError: {}
        )
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.colorScheme, .light)

        let fittedSize = NativeViewRenderer.fittingSize(
            for: view,
            maximumSize: CGSize(width: 720, height: 520)
        )
        NativeViewRenderer.click(CGPoint(x: 300, y: 19), in: view, size: fittedSize)
        let visibleMenuIssues = [hiddenIssue, selectedIssue].filter(filters.includesHost)

        XCTAssertEqual(fittedSize.height, 117, accuracy: 1)
        XCTAssertEqual(openedIssueID, selectedIssue.id)
        XCTAssertEqual(MenuBarIssueCounts(issues: visibleMenuIssues).compactText, "W:1")
    }

    func testFailedSourceRendersAsCompactPanelRowWithoutSnapshot() {
        let source = MonitoringSource(
            name: "Production",
            providerID: Icinga2Provider.id,
            endpoint: URL(string: "https://icinga.internal:5665")!,
            authentication: .basic(username: "monitoring")
        )
        let view = StatusMenuContent(
            hasConfiguredSource: true,
            hasEnabledSource: true,
            hasActiveSnapshot: false,
            actionableIssues: [],
            coveredIssues: [],
            sourceNames: [source.id: source.name],
            sourceFailures: [
                IssueLightModel.SourceFailure(
                    source: source,
                    message: "Der Server ist nicht erreichbar."
                )
            ],
            filters: PanelFilterSettings(
                defaults: UserDefaults(suiteName: "StatusMenuInteractionTests.\(UUID().uuidString)")!
            ),
            refreshState: .failed("Production: Der Server ist nicht erreichbar."),
            actionError: nil,
            supportedActions: { _ in [] },
            activeActionIssueIDs: [],
            openSettings: {},
            quitApplication: {},
            openIssue: { _ in },
            openSSH: { _ in },
            openRDP: { _ in },
            hasSSH: { _ in false },
            hasRDP: { _ in false },
            performRecheck: { _ in },
            requestAcknowledgement: { _ in },
            requestDowntime: { _ in },
            dismissActionError: {}
        )
        .environment(\.locale, Locale(identifier: "de_DE"))
        .environment(\.colorScheme, .light)

        let fittedSize = NativeViewRenderer.fittingSize(
            for: view,
            maximumSize: CGSize(width: 720, height: 520)
        )

        XCTAssertEqual(fittedSize.height, 117, accuracy: 1)
    }

    func testActionErrorCanBeDismissedWithoutAWindowModal() {
        var dismissed = false
        let view = StatusActionErrorBanner(
            message: "Icinga rejected the action.",
            dismiss: { dismissed = true }
        )
        .environment(\.colorScheme, .light)

        NativeViewRenderer.click(
            CGPoint(x: 389, y: 25),
            in: view,
            size: CGSize(width: 400, height: 50)
        )

        XCTAssertTrue(dismissed)
    }

    func testSourceAddButtonRespondsToPointerClick() {
        var added = false
        let view = SourceSidebarFooter(addSource: { added = true })
            .environment(\.locale, Locale(identifier: "de_DE"))
            .environment(\.colorScheme, .light)

        NativeViewRenderer.click(
            CGPoint(x: 75, y: 21),
            in: view,
            size: CGSize(width: 250, height: 42)
        )

        XCTAssertTrue(added)
    }

    func testNewSourceDraftHasAVisibleCompactSidebarRow() {
        let view = SourceDraftRow(name: "Production Icinga", providerName: "Icinga 2")
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.colorScheme, .light)
        let size = NativeViewRenderer.fittingSize(
            for: view,
            maximumSize: CGSize(width: 250, height: 80)
        )

        XCTAssertGreaterThanOrEqual(size.height, 32)
        XCTAssertLessThan(size.height, 60)
        XCTAssertTrue(
            NativeViewRenderer.exerciseWindow(
                for: view,
                size: CGSize(width: 250, height: ceil(size.height))
            )
        )
    }

    func testOpaqueConfirmationRendersAtReadableSize() {
        let view = OpaqueConfirmationView(
            title: "Remove source?",
            message: "The saved source and its IssueLight credentials will be removed.",
            confirmTitle: "Remove source",
            cancelTitle: "Cancel",
            confirm: {},
            cancel: {}
        )
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.colorScheme, .light)
        let size = NativeViewRenderer.fittingSize(
            for: view,
            maximumSize: CGSize(width: 500, height: 300)
        )

        XCTAssertEqual(size.width, 440, accuracy: 1)
        XCTAssertGreaterThan(size.height, 120)
        XCTAssertLessThan(size.height, 300)
        XCTAssertTrue(NativeViewRenderer.exerciseWindow(for: view, size: size))
    }

    func testActionFieldsKeepEnoughIntrinsicHeightInsideMenuPanelSheet() {
        let acknowledgement = IssueActionInputFields(
            author: .constant("Operator"),
            comment: .constant("Investigating"),
            duration: .constant(3_600),
            includesDuration: false
        )
        .environment(\.locale, Locale(identifier: "de_DE"))
        let downtime = IssueActionInputFields(
            author: .constant("Operator"),
            comment: .constant("Maintenance"),
            duration: .constant(3_600),
            includesDuration: true
        )
        .environment(\.locale, Locale(identifier: "de_DE"))

        let acknowledgementSize = NativeViewRenderer.fittingSize(
            for: acknowledgement,
            maximumSize: CGSize(width: 436, height: 400)
        )
        let downtimeSize = NativeViewRenderer.fittingSize(
            for: downtime,
            maximumSize: CGSize(width: 436, height: 400)
        )

        XCTAssertGreaterThanOrEqual(acknowledgementSize.height, 70)
        XCTAssertGreaterThan(downtimeSize.height, acknowledgementSize.height)
    }
}
