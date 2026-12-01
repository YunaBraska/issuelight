import AppKit
import Darwin
import XCTest

@MainActor
final class StatusMenuReviewTests: XCTestCase {
    func testMenuPanelStaysOnScreenWhileFiltersOpenAndClose() throws {
        continueAfterFailure = false
        let account = try XCTUnwrap(getpwuid(getuid()))
        let home = String(cString: account.pointee.pw_dir)
        let bundle = URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent("Applications/IssueLight Review.app", isDirectory: true)
        let app = XCUIApplication(url: bundle)
        if app.state == .notRunning { app.launch() }

        let item = app.statusItems.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        let populatedCounters = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            item.frame.width >= 90
        }, object: nil)
        XCTAssertEqual(
            XCTWaiter.wait(for: [populatedCounters], timeout: 45),
            .completed,
            "The review sources must populate several counters to exercise the wide-panel case"
        )

        let filter = app.buttons["issue-filter"]
        if filter.exists {
            item.click()
            XCTAssertTrue(filter.waitForNonExistence(timeout: 5))
        }
        item.click()
        defer { if filter.exists { item.click() } }
        XCTAssertTrue(filter.waitForExistence(timeout: 5))

        let dialog = app.dialogs.containing(.button, identifier: "issue-filter").firstMatch
        let panel = dialog.exists ? dialog : app.windows.containing(.button, identifier: "issue-filter").firstMatch
        XCTAssertTrue(panel.exists)
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let anchor = CGPoint(x: item.frame.midX, y: screen.frame.maxY - item.frame.midY)
        let display = try XCTUnwrap(NSScreen.screens.first { $0.frame.contains(anchor) })
        let visible = display.visibleFrame
        let bounds = CGRect(x: visible.minX, y: screen.frame.maxY - visible.maxY, width: visible.width, height: visible.height)
            .insetBy(dx: -1, dy: -1)
        let controls = app.descendants(matching: .any)["filter-controls"].firstMatch
        let search = app.textFields["issue-search"]

        for expanded in [false, true, false] {
            if controls.exists != expanded { filter.click() }
            let hasExpectedFilters = expanded
                ? controls.waitForExistence(timeout: 5)
                : controls.waitForNonExistence(timeout: 5)
            XCTAssertTrue(hasExpectedFilters)
            XCTAssertTrue(bounds.contains(panel.frame), "Panel \(panel.frame) exceeds display \(bounds)")
            XCTAssertTrue(bounds.contains(search.frame) && search.isHittable)
            XCTAssertTrue(bounds.contains(filter.frame) && filter.isHittable)
            print("Review panel filters=\(expanded) frame=\(panel.frame) display=\(visible)")

            if expanded {
                let attachment = XCTAttachment(screenshot: panel.screenshot())
                attachment.name = "Review menu panel with filters open"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}
