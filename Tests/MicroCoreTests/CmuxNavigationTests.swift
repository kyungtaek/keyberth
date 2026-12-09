import XCTest
@testable import MicroCore

final class CmuxNavigationTests: XCTestCase {
    private let window = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private let workspace = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    private let pane = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    private let surface = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
    private let other = UUID(uuidString: "00000000-0000-0000-0000-000000000005")!

    private func location() throws -> CmuxNavigationLocation {
        try CmuxNavigationLocation.decodeIdentity(Data("""
        {"focused":{"window_id":"\(window)","workspace_id":"\(workspace)","pane_id":"\(pane)","surface_id":"\(surface)","surface_type":"browser"}}
        """.utf8))
    }

    func testSidebarCommandsAreIndependentOfTerminalType() throws {
        let current = try location()
        let windowArgs = ["--window", window.uuidString]
        let workspaceArgs = ["--workspace", workspace.uuidString] + windowArgs
        XCTAssertEqual(try CmuxNavigationAction.binding(.key(10), override: nil)?.command(at: current), ["right-sidebar", "toggle"] + workspaceArgs)
        XCTAssertEqual(try CmuxNavigationAction.sidebarSessions.command(at: current), ["right-sidebar", "set", "sessions", "--no-focus"] + workspaceArgs)
        XCTAssertEqual(try CmuxNavigationAction.newWorkspace.command(at: current), ["new-workspace", "--focus", "true"] + windowArgs)
        XCTAssertEqual(try CmuxNavigationAction.newTab.command(at: current), ["new-surface", "--type", "terminal", "--pane", pane.uuidString, "--focus", "true"] + workspaceArgs)
        XCTAssertNil(CmuxNavigationAction.binding(.key(10), override: "ctrl+c"))
    }

    func testWorkspaceNavigationWrapsWithinWindowAndRejectsStaleCurrentWorkspace() throws {
        let current = try location()
        let list = Data("""
        {"workspaces":[{"id":"\(workspace)"},{"id":"\(other)"}]}
        """.utf8)
        let expected = ["workspace", "select", other.uuidString, "--window", window.uuidString]
        XCTAssertEqual(try CmuxNavigationAction.previousWorkspace.command(at: current, list: list), expected)
        XCTAssertEqual(try CmuxNavigationAction.nextWorkspace.command(at: current, list: list), expected)
        let stale = Data("""
        {"workspaces":[{"id":"\(other)"}]}
        """.utf8)
        XCTAssertNil(try CmuxNavigationAction.nextWorkspace.command(at: current, list: stale))
    }

    func testTabNavigationOnlyCyclesFocusedPane() throws {
        let current = try location()
        let list = Data("""
        {"panes":[{"id":"\(other)","surface_ids":["\(window)"]},{"id":"\(pane)","surface_ids":["\(surface)","\(other)"]}]}
        """.utf8)
        let expected = ["focus-panel", "--panel", other.uuidString, "--workspace", workspace.uuidString, "--window", window.uuidString]
        XCTAssertEqual(try CmuxNavigationAction.previousTab.command(at: current, list: list), expected)
        XCTAssertEqual(try CmuxNavigationAction.nextTab.command(at: current, list: list), expected)
        let stale = Data("""
        {"panes":[{"id":"\(pane)","surface_ids":["\(window)","\(other)"]}]}
        """.utf8)
        XCTAssertNil(try CmuxNavigationAction.nextTab.command(at: current, list: stale))
    }

    func testSplitsUseTheFocusedSurfaceAndBothContextIDs() throws {
        let current = try location()
        for (action, direction) in [(CmuxNavigationAction.splitLeft, "left"), (.splitUp, "up"), (.splitDown, "down"), (.splitRight, "right")] {
            XCTAssertEqual(try action.command(at: current), ["new-split", direction, "--focus", "true", "--surface", surface.uuidString, "--workspace", workspace.uuidString, "--window", window.uuidString])
        }
    }

    func testNavigationActionsAreExposedAndDefaultSidebarToggles() {
        let actions = AppProfile.cmux.agentActions
        for binding in ["agent.cmux.previousWorkspace", "agent.cmux.nextWorkspace", "agent.cmux.previousTab", "agent.cmux.nextTab", "agent.cmux.newTab", "agent.cmux.sidebarToggle", "agent.cmux.sidebarSessions", "agent.cmux.splitLeft", "agent.cmux.splitUp"] {
            XCTAssertNotNil(actions[binding], binding)
        }
        XCTAssertEqual(Deck.labels[3], "오른쪽 사이드 패널 전환")
        XCTAssertEqual(AppProfile.cmux.defaultBinding("K10"), "K10")
    }
}
