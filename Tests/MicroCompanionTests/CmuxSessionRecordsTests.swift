import Foundation
import XCTest
import MicroCore
@testable import MicroCompanion

final class CmuxSessionRecordsTests: XCTestCase {
    private typealias Row = [String: Any]
    private let workspace = "00000000-0000-0000-0000-000000000001"
    private let panel = "00000000-0000-0000-0000-000000000002"
    private let sibling = "00000000-0000-0000-0000-000000000003"

    private func targets() throws -> [CmuxTarget] {
        let tree = """
        {"windows":[{"id":"00000000-0000-0000-0000-000000000004","workspaces":[
          {"id":"\(workspace)","title":"QA","panes":[
            {"surfaces":[{"id":"\(panel)","type":"terminal","tty":null,"active":false}]},
            {"surfaces":[{"id":"\(sibling)","type":"terminal","tty":null,"active":true}]}
          ]}
        ]}]}
        """
        return try CmuxTarget.targets(Data(tree.utf8))
    }

    private func records(_ rows: [Row] = []) throws -> CmuxSessionRecords {
        let data = try JSONSerialization.data(withJSONObject: ["sessions": rows])
        return try JSONDecoder().decode(CmuxSessionRecords.self, from: data)
    }

    private func record(_ id: String, active: Bool = true, alive: Bool = true, turn: String? = nil) -> Row {
        var row: Row = [
            "workspace_id": workspace, "surface_id": panel, "session_id": id,
            "active_for_surface": active, "active_for_workspace": false,
            "agent_lifecycle": "running", "updated_at_unix": 300,
            "pid": 123, "stored_pid_exists": alive
        ]
        row["last_prompt_turn_id"] = turn
        return row
    }

    private func agent(_ id: String, state: String, time: String = "1970-01-01T00:02:00Z") -> Row {
        ["session_id": id, "kind": "codex", "state": state,
         "has_hook_lifecycle_state": true, "last_activity_at": time]
    }

    private func item(_ agents: [Row], panelID: String? = nil, freshness: String = "current") -> Row {
        // The durable surface ID is intentionally different from the live panel ID.
        let projection = ["workspace_id": workspace, "panel_id": panelID ?? panel,
                          "stable_surface_id": "00000000-0000-0000-0000-000000000005"]
        return ["projections": [projection], "lifecycle": "running",
                "freshness": ["state": freshness], "agents": agents]
    }

    private func current(_ items: [Row], available: Bool = true, truncated: Bool = false) throws -> CmuxCurrent {
        let snapshot: Row = [
            "owner_availability": ["agent_sessions": available ? "available" : "unavailable"],
            "truncated": truncated, "items": items
        ]
        return try JSONDecoder().decode(CmuxCurrent.self, from: JSONSerialization.data(withJSONObject: snapshot))
    }

    func testFocusedEmptySiblingDoesNotInheritWorkingAgent() throws {
        let live = try targets()
        let snapshot = try current([item([agent("live", state: "working")]), item([], panelID: sibling)])
        let history = try records([record("live", active: false, turn: "turn1")])
        let status = try XCTUnwrap(history.status(for: live[0], current: snapshot))
        XCTAssertEqual(status.sessionID, "live")
        XCTAssertEqual(status.revision, "live/turn1")
        XCTAssertEqual(status.light, .running)
        XCTAssertEqual(status.updated, 120)
        XCTAssertNil(history.status(for: live[1], current: snapshot))
    }

    func testRegistryAbsenceExitOrStalenessOverridesActiveDiskRecord() throws {
        let target = try targets()[0]
        let history = try records([record("old", turn: "turn1")])
        let working = agent("old", state: "working")
        var noHooks = working
        noHooks["has_hook_lifecycle_state"] = false
        var closed = item([working])
        closed["lifecycle"] = "ended"
        let cases: [(String, [Row])] = [
            ("panel missing", []), ("empty shell", [item([])]),
            ("agent exited", [item([agent("old", state: "ended")])]),
            ("panel closed", [closed]), ("stale registry entry", [item([working], freshness: "stale")]),
            ("wrong panel", [item([working], panelID: sibling)]), ("no lifecycle hook", [item([noHooks])])
        ]
        for (reason, items) in cases {
            XCTAssertNil(history.status(for: target, current: try current(items)), reason)
        }
        XCTAssertNil(history.status(for: target, current: try current([item([])], truncated: true)),
                     "A truncated snapshot still owns a panel it explicitly lists.")
    }

    func testInputRequestBeforeFirstDiskWrite() throws {
        let target = try targets()[0]
        let snapshot = try current([item([agent("fresh", state: "needs_input")])])
        let status = try XCTUnwrap(records().status(for: target, current: snapshot))
        XCTAssertEqual(status.light, .attention)
        XCTAssertEqual(status.revision, "fresh")
    }

    func testIdleAtLaunchIsEmptyAndIdleAfterTurnIsDone() throws {
        let target = try targets()[0]
        let snapshot = try current([item([agent("live", state: "idle")])])
        let fresh = try records([record("live"), record("prior", turn: "stale")])
        XCTAssertNil(fresh.status(for: target, current: snapshot))
        let history = try records([record("live", turn: "turn1")])
        let status = try XCTUnwrap(history.status(for: target, current: snapshot))
        XCTAssertEqual(status.light, .done)
        XCTAssertEqual(status.revision, "live/turn1")
    }

    func testSamePanelReusedForAnotherSessionDoesNotInheritTurnOrSlotIdentity() throws {
        var target = try targets()[0]
        let history = try records([record("old", turn: "turn1")])
        let before = try current([item([agent("old", state: "working")])])
        target.agentSessionID = try XCTUnwrap(history.status(for: target, current: before)).sessionID
        let previousSlot = target.slotID
        let after = try current([item([agent("old", state: "ended", time: "1970-01-01T00:03:00Z"),
                                       agent("new", state: "working")])])
        let status = try XCTUnwrap(history.status(for: target, current: after))
        XCTAssertEqual(status.sessionID, "new")
        XCTAssertEqual(status.revision, "new")
        target.agentSessionID = status.sessionID
        XCTAssertNotEqual(target.slotID, previousSlot)
    }

    func testProcessExitBeforeNextHookAndFractionalTurnTimestamps() throws {
        let target = try targets()[0]
        let snapshot = try current([item([agent("old",state:"idle"),
            agent("live",state:"working",time:"1970-01-01T00:02:00.375Z")])])
        XCTAssertEqual(try records().status(for:target,current:snapshot)?.updated,120.375)
        let dead = try records([record("live",alive:false,turn:"last")])
        XCTAssertNil(dead.status(for:target,current:snapshot))
    }

    func testLegacyFallbackRequiresLiveProcessAndActiveSurfaceBinding() throws {
        let target = try targets()[0]
        let history = try records([record("live")])
        XCTAssertEqual(history.status(for: target, current: nil)?.light, .running)
        XCTAssertEqual(history.status(for: target, current: try current([], available: false))?.sessionID, "live")
        XCTAssertEqual(history.status(for: target, current: try current([], truncated: true))?.sessionID, "live")
        var missingPID = record("missing")
        missingPID.removeValue(forKey: "pid")
        for row in [record("inactive", active: false), record("dead", alive: false), missingPID] {
            XCTAssertNil(try records([row]).status(for: target, current: nil))
        }
    }
}
