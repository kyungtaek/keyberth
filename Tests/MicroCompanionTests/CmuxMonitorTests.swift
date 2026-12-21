import Foundation
import XCTest
import MicroCore
@testable import MicroCompanion

final class CmuxMonitorTests: XCTestCase {
    private let window = UUID(), workspace = UUID()
    private func target(_ id: UUID = UUID(), window: UUID? = nil, active: Bool = false) throws -> CmuxTarget {
        let tree = ["windows":[["id":(window ?? self.window).uuidString,"workspaces":[["id":workspace.uuidString,
            "title":"QA","panes":[["surfaces":[["id":id.uuidString,"type":"terminal","active":active]]]]]]]]]
        return try XCTUnwrap(CmuxTarget.targets(JSONSerialization.data(withJSONObject:tree)).first)
    }

    func testWorkingSurfaceCannotBeDisplacedBySixMoreRecentCompletedSurfaces() throws {
        var monitor = CmuxMonitor()
        let working = try target()
        let idle = try (0..<6).map { _ in try target() }
        let samples = [.init(target:working,light:.running,updated:1)] as [CmuxMonitor.Observation]
        monitor.publish(samples + idle.enumerated().map { .init(target:$0.element,light:.done,updated:Double($0.offset+10)) }, now:30)
        XCTAssertEqual(monitor.rows[0],working)
        XCTAssertEqual(monitor.lights[0],.running)
    }

    func testAttentionAndRunningRankByActualRecencyRatherThanStateType() throws {
        var monitor = CmuxMonitor()
        let attention = try target(), running = try target(), recentIdle = try target()
        monitor.publish([.init(target:attention,light:.attention,updated:1),
                         .init(target:running,light:.running,updated:2),
                         .init(target:recentIdle,light:.ready,updated:3)],now:10)
        XCTAssertEqual(monitor.rows.compactMap {$0},[running,attention,recentIdle])
    }

    func testFocusedSurfaceWinsWhenThereIsNoKnownWorkTimestamp() throws {
        var monitor = CmuxMonitor()
        let focus = try target(UUID(uuidString:"FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!,active:true)
        let other = try (1...6).map { i in try target(UUID(uuidString:String(format:"00000000-0000-0000-0000-%012d",i))!) }
        monitor.publish(other.map { .init(target:$0,light:.ready,updated:0) } + [.init(target:focus,light:.active,updated:0)],now:10)
        XCTAssertEqual(monitor.rows[0],focus)
    }

    func testSharedSessionUsesOneSlotAndRemovalCompactsImmediately() throws {
        var monitor = CmuxMonitor()
        var first = try target(), duplicate = try target(), other = try target()
        first.agentSessionID = "shared"
        duplicate.agentSessionID = "SHARED"
        other.agentSessionID = "other"
        monitor.publish([.init(target:first,light:.running,updated:20),
                         .init(target:duplicate,light:.running,updated:10),
                         .init(target:other,light:.done,updated:30)],now:1)
        XCTAssertEqual(monitor.rows.compactMap { $0 }, [first,other])
        monitor.publish([.init(target:other,light:.done,updated:30)],now:2)
        XCTAssertEqual(monitor.rows.compactMap { $0 }, [other])
        XCTAssertEqual(monitor.lights,[.done,.empty,.empty,.empty,.empty,.empty])
    }

    func testTreeFailureKeepsTheSnapshotTemporarilyAndThenClears() throws {
        var monitor = CmuxMonitor()
        let row = try target(active:true)
        monitor.publish([.init(target:row,light:.done,updated:1)], now: 1)
        monitor.treeFailed(now: 2)
        monitor.treeFailed(now: 13)
        XCTAssertEqual(monitor.rows[0],row)
        XCTAssertEqual(monitor.lights[0],.done)
        monitor.treeFailed(now: 14)
        XCTAssertTrue(monitor.rows.allSatisfy { $0 == nil })
        XCTAssertTrue(monitor.lights.allSatisfy { $0 == .empty })
        monitor.publish([.init(target:row,light:.running,updated:1)], now: 20)
        monitor.treeFailed(now: 21)
        XCTAssertEqual(monitor.lights[0],.running)
        monitor.publish([], now: 22)
        XCTAssertTrue(monitor.rows.allSatisfy { $0 == nil })
        XCTAssertTrue(monitor.lights.allSatisfy { $0 == .empty })
    }

    func testSamePanelNewSessionInvalidatesSlotID() throws {
        var original = try target()
        original.agentSessionID = "a"
        var replacement = original
        replacement.agentSessionID = "b"
        XCTAssertTrue(original.sameLocation(as:replacement))
        XCTAssertNotEqual(original.slotID,replacement.slotID)
    }
}
