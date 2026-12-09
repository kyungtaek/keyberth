import Foundation
import XCTest
import MicroCore
@testable import MicroCompanion

final class CmuxSessionRecordsTests: XCTestCase {
    private let window = UUID(), workspace = UUID(), working = UUID(), idle = UUID()
    private func targets() throws -> [CmuxTarget] {
        let tree = ["windows":[["id":window.uuidString,"workspaces":[["id":workspace.uuidString,"title":"QA","panes":[["surfaces":[["id":working.uuidString,"type":"terminal","active":false],["id":idle.uuidString,"type":"terminal","active":true]]]]]]]]]
        return try CmuxTarget.targets(JSONSerialization.data(withJSONObject:tree))
    }
    private func signal(running:Bool) throws -> WorkspaceSignal {
        let data = try JSONSerialization.data(withJSONObject:["workspace_id":workspace.uuidString,"effective":running ? "inProgress" : "todo","signals":["any_agent_needs_input":false,"any_agent_running":running]])
        return try JSONDecoder().decode(WorkspaceSignal.self,from:data)
    }
    private func records(_ items:[[String:Any]]) throws -> CmuxSessionRecords {
        try JSONDecoder().decode(CmuxSessionRecords.self,from:JSONSerialization.data(withJSONObject:["sessions":items]))
    }
    private func record(_ surface:UUID, session:String, lifecycle:String, active:Bool, updated:Double, stored:Bool=true, space:UUID?=nil) -> [String:Any] {
        ["workspace_id":(space ?? workspace).uuidString,"surface_id":surface.uuidString,"session_id":session,
         "agent_lifecycle":lifecycle,"active_for_surface":active,"updated_at_unix":updated,"pid":123,
         "stored_pid_exists":stored,"runtime_status":lifecycle]
    }
    func testLiveCmuxScratchMetadata() throws {
        // Set only for manual QA with an isolated two-terminal shell workspace.
        guard let value = ProcessInfo.processInfo.environment["KEYBERTH_CMUX_QA_WORKSPACE"], let id = UUID(uuidString:value) else {
            throw XCTSkip("No isolated cmux QA workspace requested")
        }
        let live = try CmuxClient.list().filter { $0.workspace == id }
        XCTAssertGreaterThanOrEqual(live.count,2)
        let records = try CmuxClient.sessionRecords()
        let aggregate = try CmuxClient.signal(try XCTUnwrap(live.first))
        for target in live {
            let status = try XCTUnwrap(records.status(for:target,workspace:aggregate,terminalCount:live.count))
            XCTAssertEqual(status.light,target.active ? .active : .ready)
            XCTAssertNil(status.updated)
        }
    }

    func testPerSurfaceLifecycleOverridesWorkspaceAggregateAndIgnoresHistoricalRecords() throws {
        let live = try targets(), aggregate = try signal(running:true)
        let list = try records([record(working,session:"live",lifecycle:"running",active:true,updated:10),
                                record(idle,session:"idle",lifecycle:"idle",active:true,updated:20),
                                record(working,session:"old",lifecycle:"idle",active:false,updated:30),
                                record(idle,session:"wrong-workspace",lifecycle:"running",active:true,updated:40,space:UUID())])
        XCTAssertEqual(list.status(for:live[0],workspace:aggregate,terminalCount:2)?.light,.running)
        XCTAssertEqual(list.status(for:live[0],workspace:aggregate,terminalCount:2)?.updated,10)
        XCTAssertEqual(list.status(for:live[1],workspace:aggregate,terminalCount:2)?.light,.done)
        XCTAssertEqual(list.status(for:live[1],workspace:aggregate,terminalCount:2)?.updated,20)
    }
    func testAggregateCannotPaintUnboundSiblingRunning() throws {
        let live = try targets(), aggregate = try signal(running:true), list = try records([])
        XCTAssertEqual(list.status(for:live[0],workspace:aggregate,terminalCount:2)?.light,.ready)
        XCTAssertEqual(list.status(for:live[1],workspace:aggregate,terminalCount:2)?.light,.active)
        XCTAssertEqual(list.status(for:live[0],workspace:aggregate,terminalCount:1)?.light,.running)
    }
    func testDeadProcessCannotPromoteStaleRunningRecord() throws {
        let live = try targets(), list = try records([record(working,session:"dead",lifecycle:"running",active:true,updated:100,stored:false)])
        XCTAssertEqual(list.status(for:live[0],workspace:try signal(running:true),terminalCount:2)?.light,.ready)
        XCTAssertNil(list.status(for:live[0],workspace:try signal(running:true),terminalCount:2)?.updated)
    }
}
