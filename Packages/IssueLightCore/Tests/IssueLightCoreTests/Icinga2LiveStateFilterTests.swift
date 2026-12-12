import Foundation
@testable import IssueLightCore
import XCTest

final class Icinga2LiveStateFilterTests: XCTestCase {
    func testRealIcingaStatesDriveServiceFilters() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["ISSUELIGHT_LIVE_ICINGA_STATE_FILTER"] == "1" else {
            throw XCTSkip("Run the Icinga lab to exercise controlled state transitions")
        }
        let url = try XCTUnwrap(environment["ISSUELIGHT_LIVE_ICINGA_URL"].flatMap(URL.init(string:)))
        let password = try XCTUnwrap(environment["ISSUELIGHT_ICINGA_BASIC_PASSWORD"])
        let source = MonitoringSource(
            name: "Live Icinga filters",
            providerID: Icinga2Provider.id,
            endpoint: url,
            authentication: .basic(username: "issuelight-basic"),
            serverTrust: .disabled
        )
        let provider = Icinga2Provider()
        guard case .loaded(let snapshot) = await provider.loadSnapshot(
            from: source, access: ProviderAccess(credential: .password(password))
        ) else {
            return XCTFail("Could not load live Icinga filter fixtures")
        }

        for (condition, service) in [
            (IssueFilterCondition.softState, "probe-soft"),
            (.notificationsDisabled, "probe-muted"),
            (.flapping, "probe-flapping"),
        ] {
            let issue = try XCTUnwrap(snapshot.issues.first { $0.serviceName == service })
            let hard = try XCTUnwrap(snapshot.issues.first { $0.serviceName == "probe-hard" })
            var filter = SourceIssueFilter()
            filter.serviceConditions = [condition]
            XCTAssertTrue(filter.excludes(issue), service)
            XCTAssertFalse(filter.excludes(hard), service)
        }
    }
}
