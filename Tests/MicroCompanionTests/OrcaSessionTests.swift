import XCTest
import MicroCore
@testable import MicroCompanion

final class OrcaSessionTests: XCTestCase {
    func testSourceAndNewPresetCanUseUnmodifiedOrca() throws {
        let profile = AppProfile.orca
        XCTAssertTrue(profile.hasRecentSessions)
        XCTAssertEqual(profile.agentActions["recent.1"], "최근 세션 1")
        for binding in KeyMap.preset(profile).values where binding.hasPrefix("orca.") {
            let action = try XCTUnwrap(OrcaCatalog.byBinding[binding])
            if OrcaControls.agent(for: action.id) == nil {
                XCTAssertNoThrow(try OrcaControls.chord(for: action, overrides: [:]))
            }
        }
        XCTAssertEqual(OrcaControls.agent(for: "tab.newAgent.claude"), "claude")
    }

    func testLocalRowsMapStatesAndIgnorePrivateTextAndInvalidIDs() throws {
        let data = Data("""
        {"ok":true,"result":{"agents":[
          {"orcaSessionId":"3540ecf3-47c3-4876-b825-81bf5d6b3595","kind":"terminal","state":"working","title":"Run","workspace":"Fixture","updatedAt":1796250000123,"lastAssistantMessage":"must not be displayed"},
          {"orcaSessionId":"3540ecf3-47c3-4876-b825-81bf5d6b3596","kind":"chat","state":"blocked","workspace":"Fixture","updatedAt":1796250000124},
          {"orcaSessionId":"orca_session_id:3540ecf3-47c3-4876-b825-81bf5d6b3597","kind":"terminal","state":"done","workspace":"Fixture","updatedAt":1796250000125},
          {"orcaSessionId":"bad","kind":"terminal","state":"done"},
          {"orcaSessionId":null,"kind":"terminal","state":"working"}
        ],"truncated":false}}
        """.utf8)
        let rows = try OrcaSessions.decode(data)
        XCTAssertEqual(rows.map(\.light), [.done,.attention,.running])
        XCTAssertEqual(rows.last?.title, "Run")
        XCTAssertEqual(rows.last?.updated, 1796250000.123)
        XCTAssertNotNil(rows.first?.completionRevision)
    }

    func testWaitingAndCompletionUseExistingAlertPipeline() throws {
        let id = "3540ecf3-47c3-4876-b825-81bf5d6b3595"
        func row(_ state: String, at time: Int) throws -> DesktopSession {
            let input = Data("""
            {"ok":true,"result":{"agents":[{"orcaSessionId":"\(id)","kind":"chat","state":"\(state)","updatedAt":\(time)}]}}
            """.utf8)
            return try XCTUnwrap(OrcaSessions.decode(input).first)
        }
        var display = CompletionIndicator()
        let running = try row("working", at: 1796250000123)
        XCTAssertEqual(display.display(running.light, id: running.url.absoluteString), .running)
        let waiting = try row("waiting", at: 1796250000124)
        XCTAssertEqual(waiting.light, .attention)
        XCTAssertEqual(display.display(waiting.light, id: waiting.url.absoluteString), .attention)
        let complete = try row("done", at: 1796250000125)
        XCTAssertEqual(display.display(complete.light, id: complete.url.absoluteString, revision: complete.completionRevision), .done)
        display.markViewed(complete.url.absoluteString)
        XCTAssertEqual(display.display(complete.light, id: complete.url.absoluteString, revision: complete.completionRevision), .ready)
    }

    func testUnavailableIsNotAnEmptySuccessfulFeed() throws {
        XCTAssertThrowsError(try OrcaSessions.decode(Data(#"{"ok":false,"error":{"code":"runtime_unavailable"}}"#.utf8)))
        XCTAssertEqual(try OrcaSessions.decode(Data(#"{"ok":true,"result":{"agents":[]}}"#.utf8)).count,0)
    }

    func testFocusRequiresConfirmedNavigation() throws {
        XCTAssertNoThrow(try OrcaSessions.verifyFocus(Data(#"{"ok":true,"result":{"focus":{"navigated":true}}}"#.utf8)))
        XCTAssertThrowsError(try OrcaSessions.verifyFocus(Data(#"{"ok":true,"result":{"focus":{"navigated":false}}}"#.utf8)))
        XCTAssertThrowsError(try OrcaSessions.verifyFocus(Data(#"{"ok":true,"result":{"focus":{}}}"#.utf8)))
    }

    func testOnlyUniqueExactTerminalPaneCanBeFocused() throws {
        let terminals = Data(#"{"ok":true,"result":{"terminals":[{"tabId":"tab","leafId":"wrong","handle":"term_wrong"},{"tabId":"tab","leafId":"leaf","handle":"term_right"}]}}"#.utf8)
        XCTAssertEqual(try OrcaSessions.terminalHandle(in: terminals, paneKey: "tab:leaf"), "term_right")
        XCTAssertThrowsError(try OrcaSessions.terminalHandle(in: terminals, paneKey: "tab:missing"))
        let duplicates = Data(#"{"ok":true,"result":{"terminals":[{"tabId":"tab","leafId":"leaf","handle":"term_a"},{"tabId":"tab","leafId":"leaf","handle":"term_b"}]}}"#.utf8)
        XCTAssertThrowsError(try OrcaSessions.terminalHandle(in: duplicates, paneKey: "tab:leaf"))
    }
}
