import IssueLightCore
import SwiftUI
import XCTest

@MainActor
final class StatusMenuPerformanceTests: XCTestCase {
    func testSearchFiltersFiveThousandIssuesByObjectAndSourceText() {
        let fixture = issueFixture(count: 5_000)
        let sourceSearch = MonitoringIssueSearch(
            query: "  homelab  ",
            sourceNames: fixture.sourceNames
        )
        let objectSearch = MonitoringIssueSearch(
            query: "NEEDLE-TARGET",
            sourceNames: fixture.sourceNames
        )
        let emptySearch = MonitoringIssueSearch(query: "  ", sourceNames: fixture.sourceNames)
        let missingSearch = MonitoringIssueSearch(query: "not-present", sourceNames: fixture.sourceNames)

        let startedAt = ContinuousClock.now
        let sourceMatches = sourceSearch.filter(fixture.issues)
        let objectMatches = objectSearch.filter(fixture.issues)
        let elapsed = ContinuousClock.now - startedAt

        XCTAssertEqual(sourceMatches.count, 2_500)
        XCTAssertEqual(objectMatches.map(\.nativeID), ["service-04217"])
        XCTAssertEqual(emptySearch.filter(fixture.issues).count, 5_000)
        XCTAssertTrue(missingSearch.filter(fixture.issues).isEmpty)
        XCTAssertLessThan(elapsed, .seconds(1))
    }

    func testNativeMenuPanelRendersFiveThousandIssuesWithinFiveSeconds() throws {
        let fixture = issueFixture(count: 5_000)
        let screen = CGSize(width: 740, height: 384)
        let view = StatusMenuContent(
            hasConfiguredSource: true,
            hasEnabledSource: true,
            hasActiveSnapshot: true,
            actionableIssues: fixture.issues,
            coveredIssues: [],
            sourceNames: fixture.sourceNames,
            sourceFailures: [],
            filters: PanelFilterSettings(
                defaults: UserDefaults(suiteName: "StatusMenuPerformanceTests.\(UUID().uuidString)")!
            ),
            refreshState: .current,
            actionError: nil,
            supportedActions: { _ in [.recheck, .acknowledge, .scheduleDowntime] },
            activeActionIssueIDs: [],
            openSettings: {},
            quitApplication: {},
            openIssue: { _ in },
            openSSH: { _ in },
            openRDP: { _ in },
            hasSSH: { _ in true },
            hasRDP: { _ in true },
            performRecheck: { _ in },
            requestAcknowledgement: { _ in },
            requestDowntime: { _ in },
            dismissActionError: {},
            visibleScreenSize: screen
        )
        .environment(\.locale, Locale(identifier: "de_DE"))
        .environment(\.colorScheme, .light)

        let startedAt = ContinuousClock.now
        let size = NativeViewRenderer.fittingSize(for: view, maximumSize: CGSize(width: 1440, height: 900))
        let renderedExpectedSize = NativeViewRenderer.exerciseWindow(
            for: view,
            size: size
        )
        let elapsed = ContinuousClock.now - startedAt
        let holdSeconds = Int(ProcessInfo.processInfo.environment["ISSUELIGHT_UI_HOLD_SECONDS"] ?? "0") ?? 0

        XCTAssertTrue(renderedExpectedSize)
        XCTAssertEqual(size.width, 716, accuracy: 1)
        XCTAssertEqual(size.height, 360, accuracy: 1)
        XCTAssertLessThan(elapsed, .seconds(holdSeconds + 5))
        if let outputPath = ProcessInfo.processInfo.environment["ISSUELIGHT_VOLUME_SCREENSHOT_PATH"] {
            let pngData = try NativeViewRenderer.pngData(
                for: view,
                size: size
            )
            XCTAssertGreaterThan(pngData.count, 30_000)
            try pngData.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        }
    }

    func testInlineHostFilterRendersTwoHundredHostsWithinFiveSeconds() {
        let sourceID = UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")!
        let hostOptions = (0..<200).map { index in
            PanelHostSelection(
                sourceID: sourceID,
                hostName: String(format: "host-%03d", index)
            )
        }
        let suiteName = "HostFilterPerformanceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let filters = PanelFilterSettings(defaults: defaults)
        filters.setHost(hostOptions[0], excluded: true)
        filters.setHost(hostOptions[163], excluded: true)
        let view = PanelFilterControls(
            filters: filters,
            hostOptions: hostOptions,
            sourceNames: [sourceID: "Production"],
            sourceExcludedCount: 6
        )
        .environment(\.locale, Locale(identifier: "de_DE"))
        .environment(\.colorScheme, .light)

        let startedAt = ContinuousClock.now
        let renderedExpectedSize = NativeViewRenderer.exerciseWindow(
            for: view,
            size: CGSize(width: 720, height: 264)
        )
        let elapsed = ContinuousClock.now - startedAt

        XCTAssertTrue(renderedExpectedSize)
        XCTAssertEqual(filters.excludedHosts.count, 2)
        XCTAssertLessThan(elapsed, .seconds(5))
        if let outputPath = ProcessInfo.processInfo.environment[
            "ISSUELIGHT_HOST_FILTER_SCREENSHOT_PATH"
        ] {
            let pngData = try? NativeViewRenderer.pngData(
                for: view,
                size: CGSize(width: 720, height: 264)
            )
            XCTAssertNotNil(pngData)
            try? pngData?.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        }
    }

    private func issueFixture(count: Int) -> (issues: [MonitoringIssue], sourceNames: [UUID: String]) {
        let productionID = UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")!
        let homelabID = UUID(uuidString: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")!
        let nextCheck = Date.now.addingTimeInterval(60)
        let issues = (0..<count).map { index in
            let sourceID = index.isMultiple(of: 2) ? productionID : homelabID
            let severity: MonitoringSeverity = index.isMultiple(of: 5) ? .warning : .critical
            return MonitoringIssue(
                sourceID: sourceID,
                nativeID: String(format: "service-%05d", index),
                kind: .service,
                hostName: String(format: "host-%03d", index % 200),
                serviceName: "Service \(index)",
                displayName: "Service \(index)",
                severity: severity,
                summary: index == 4_217
                    ? "CRITICAL: needle-target has failed"
                    : "\(severity == .warning ? "WARNING" : "CRITICAL"): deterministic volume fixture \(index)",
                stateChangedAt: Date(timeIntervalSince1970: 1_794_574_720 - Double(index % 86_400)),
                nextCheckAt: nextCheck.addingTimeInterval(Double(index % 60)),
                checkAttempt: index % 4 + 1,
                maxCheckAttempts: 4,
                isAcknowledged: false,
                isInDowntime: false
            )
        }
        return (
            issues,
            [productionID: "Production", homelabID: "Homelab"]
        )
    }
}
