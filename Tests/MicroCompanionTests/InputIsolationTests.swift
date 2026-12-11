import XCTest
import AppKit
@testable import MicroCompanion

final class InputIsolationTests: XCTestCase {
    func testSourceAllowsPhysicalInput() throws {
        let source = try XCTUnwrap(SyntheticInput.source())
        // Quartz assigns each private state its own runtime ID.
        XCTAssertNotEqual(source.sourceStateID, .combinedSessionState)
        XCTAssertNotEqual(source.sourceStateID, .hidSystemState)
        let other = try XCTUnwrap(SyntheticInput.source())
        XCTAssertNotEqual(source.sourceStateID, other.sourceStateID)
        XCTAssertEqual(source.localEventsSuppressionInterval, 0)
        for state in [CGEventSuppressionState.eventSuppressionStateSuppressionInterval, .eventSuppressionStateRemoteMouseDrag] {
            let allowed = source.getLocalEventsFilterDuringSuppressionState(state)
            XCTAssertTrue(allowed.contains(.permitLocalKeyboardEvents))
            XCTAssertTrue(allowed.contains(.permitLocalMouseEvents))
            XCTAssertTrue(allowed.contains(.permitSystemDefinedEvents))
        }
    }

    func testSyntheticInputPathsUseExplicitIsolatedSources() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for name in ["DesktopShortcut", "MacActions", "CodexControls", "T3Controls"] {
            let source = try String(contentsOf:root.appendingPathComponent("Sources/MicroCompanion/\(name).swift"),encoding:.utf8)
            XCTAssertFalse(source.contains("EventSource:nil"), "\(name) must not create events with an implicit source")
            XCTAssertFalse(source.contains("Event2Source:nil"), "\(name) must not create scroll events with an implicit source")
        }
    }
}
