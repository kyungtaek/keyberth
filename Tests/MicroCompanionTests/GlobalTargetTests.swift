import XCTest
import MicroCore
@testable import MicroCompanion

final class GlobalTargetTests: XCTestCase {
    func testGlobalDestinationsAndExplicitTargets() {
        XCTAssertTrue(KeymapArchive.common("slack.open:https://app.slack.com/client/T123/D123"))
        XCTAssertTrue(KeymapArchive.common("appAction:codex:agent.sidebar"))
        XCTAssertTrue(KeymapArchive.common("appAction:cmux:agent.cmux.sidebarToggle"))
        XCTAssertFalse(KeymapArchive.common("appAction:codex:slack.K01"))
        XCTAssertFalse(KeymapArchive.common("appAction:unconfigured:agent.sidebar"))
        XCTAssertFalse(KeymapArchive.common("slack.open:https://example.com/archives/C123"))
    }
}
