import Foundation
import XCTest
import MicroCore
@testable import MicroCompanion

final class RecentSlotsTests: XCTestCase {
    func testDefaultAppsAndLivePanelPreferenceBeforeLimit() throws {
        XCTAssertEqual(AppProfile.initial,[.cmux,.codex])
        let id = UUID().uuidString
        let desktop = ([id] + (1...6).map { _ in UUID().uuidString }).enumerated().map { index,id in
            DesktopSession(url:URL(string:"codex://threads/"+id.lowercased())!,title:"QA",
                           light:.ready,updated:Double(10-index))
        }
        let tree = ["windows":[["id":UUID().uuidString,"workspaces":[["id":UUID().uuidString,
            "title":"QA","panes":[["surfaces":[["id":UUID().uuidString,"type":"terminal"]]]]]]]]]
        var target = try XCTUnwrap(CmuxTarget.targets(JSONSerialization.data(withJSONObject:tree)).first)
        target.agentSessionID = id
        var monitor = CmuxMonitor()
        monitor.publish([.init(target:target,light:.attention,updated:1)],now:10)
        func slots(_ apps:[AppProfile]) -> [Companion.CombinedSlot] {
            Companion.recentSlots(enabled:apps,monitor:monitor,activity:SessionActivity(),desktop:desktop)
        }
        let result = slots([.cmux,.codex,.t3,.orca])
        XCTAssertEqual(result.first?.surface,target)
        XCTAssertEqual(result.dropFirst().map { $0.item.url },desktop[1...5].map(\.url))
        XCTAssertTrue(slots([.t3,.orca]).isEmpty)
        XCTAssertEqual(slots([.codex]).first?.item.url,desktop.first?.url)
        XCTAssertEqual(slots([.cmux]).count,1)
    }

    /// Runs only against a caller-provided disposable cmux workspace.
    @MainActor func testLiveRecentSlots() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let workspace = env["KEYBERTH_CMUX_QA_WORKSPACE"].flatMap(UUID.init(uuidString:)) else {
            throw XCTSkip("Set KEYBERTH_CMUX_QA_WORKSPACE to an isolated cmux workspace")
        }
        let targets = try CmuxClient.list().filter { $0.workspace == workspace }
        XCTAssertFalse(targets.isEmpty)
        let recent = try CmuxClient.recentSessions(targets)
        let model = Companion()
        model.refresh()
        for _ in 0..<80 {
            try await Task.sleep(nanoseconds:100_000_000)
            if model.cmuxStatus.contains("연결됨"), model.combined.contains(where:{ $0.source == .codex }) { break }
        }
        XCTAssertTrue(model.cmuxStatus.contains("연결됨"),model.cmuxStatus)
        let slots = model.combined
        print("QA cmux panels=\(targets.count) eligible=\(recent.count), slots=\(slots.map { $0.source.rawValue + "/" + $0.item.light.rawValue })")
        XCTAssertTrue(slots.allSatisfy { [.codex,.cmux].contains($0.source) && $0.item.light != .empty })
        XCTAssertTrue(slots.contains { $0.source == .codex })
        let workspaceSlots = slots.filter { $0.surface?.workspace == workspace }
        guard let id = env["KEYBERTH_CMUX_QA_SURFACE"].flatMap(UUID.init(uuidString:)) else {
            XCTAssertTrue(recent.isEmpty)
            XCTAssertTrue(workspaceSlots.isEmpty)
            return
        }
        XCTAssertEqual(recent.map { $0.0.id },[id])
        let target = try XCTUnwrap(workspaceSlots.first?.surface)
        XCTAssertEqual(target.id,id)
        var stale = target
        stale.agentSessionID = UUID().uuidString
        let initial = try CmuxClient.focusedID()
        XCTAssertThrowsError(try CmuxClient.focus(stale))
        XCTAssertEqual(try CmuxClient.focusedID(),initial)
        try CmuxClient.focus(target)
        XCTAssertEqual(try CmuxClient.focusedID(),id)
    }
}
