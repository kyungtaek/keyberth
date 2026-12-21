import Foundation
import XCTest
import MicroCore
@testable import MicroCompanion

final class CodexTurnTests: XCTestCase {
    func testFirstObservedNewCompletionStaysGreenUntilViewed() {
        var indicator = CompletionIndicator()
        XCTAssertEqual(indicator.display(.done,id:"old",revision:"a"), .ready)
        XCTAssertEqual(indicator.display(.done,id:"fresh",revision:"b",newlyCompleted:true), .done)
        XCTAssertEqual(indicator.display(.done,id:"fresh",revision:"b"), .done)
        indicator.markViewed("fresh")
        XCTAssertEqual(indicator.display(.done,id:"fresh",revision:"b",newlyCompleted:true), .ready)
    }

    func testLegacyCodexWithoutHistoryUsesRollout() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:home) }
        let rollout = directory.appendingPathComponent("session.jsonl")
        try Data(#"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"t1"}}"#.utf8).write(to:rollout)
        let file = directory.appendingPathComponent("state_5.sqlite")
        _ = try CmuxClient.run([file.path, """
            CREATE TABLE threads(id TEXT,title TEXT,rollout_path TEXT,created_at INTEGER,archived INTEGER,originator TEXT,
                source TEXT,first_user_message TEXT,has_user_event INTEGER);
            INSERT INTO threads VALUES ('\(UUID().uuidString)','real','\(rollout.path)',1,0,'Codex Desktop','vscode','hi',0);
            """],executable:"/usr/bin/sqlite3")
        for _ in 1...7 {
            _ = try CmuxClient.run([file.path,"INSERT INTO threads VALUES ('\(UUID().uuidString)','invalid',NULL,3,0,'Codex Desktop','vscode','hi',0)"],executable:"/usr/bin/sqlite3")
        }
        let items=try DesktopSessions.readCodex(home:home)
        XCTAssertEqual(items.map(\.completionRevision),["t1"])
    }

    func testNewestTurnControlsEachSlotAcrossPolls() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:home) }
        let file = directory.appendingPathComponent("state_5.sqlite")
        let history = directory.appendingPathComponent("thread_history_1.sqlite")
        let id = UUID().uuidString.lowercased()
        let image = UUID().uuidString.lowercased()
        func execute(_ sql:String) throws {
            _ = try CmuxClient.run([file.path,"ATTACH DATABASE '\(history.path)' AS h; "+sql],executable:"/usr/bin/sqlite3")
        }
        try execute("""
            CREATE TABLE threads(id TEXT PRIMARY KEY, title TEXT, name TEXT, rollout_path TEXT, created_at INTEGER,
                recency_at_ms INTEGER, archived INTEGER, originator TEXT, source TEXT, first_user_message TEXT,
                has_user_event INTEGER, preview TEXT, attached_thread_parent_id TEXT);
            CREATE TABLE h.thread_turns(thread_id TEXT,turn_id TEXT,rollout_ordinal INTEGER,status TEXT,
                first_user_item_id TEXT, started_at INTEGER, completed_at INTEGER);
            INSERT INTO threads VALUES ('\(id)','old name','main',NULL,1,5000,0,'Codex Desktop','vscode','hello',0,'question',NULL),
                ('\(image)','','',NULL,3,3000,0,'codex_work_desktop','vscode','',0,'image',NULL);
            INSERT INTO h.thread_turns VALUES ('\(id)','old',4,'completed','u1',1,2),
                ('\(id)','current',18,'inProgress','u2',10,NULL), ('\(image)','picture',2,'completed','u3',3,4);
            """)
        for (source,author,parent,status) in [
            ("vscode","", "NULL","completed"), ("vscode","text", "'parent'","completed"),
            ("vscode","text","NULL","interrupted"), ("vscode","text","NULL","failed"),
            ("cli","text","NULL","completed"), ("exec","text","NULL","completed"),
            ("subagent","text","NULL","inProgress")
        ] {
            let other = UUID().uuidString.lowercased()
            try execute("""
                INSERT INTO threads VALUES ('\(other)','excluded','hidden',NULL,200,200000,0,'Codex Desktop','\(source)','\(author)',0,'preview',\(parent));
                INSERT INTO h.thread_turns VALUES ('\(other)','other',1,'\(status)',NULL,200,NULL);
                """)
        }
        let live = try DesktopSessions.readCodex(home:home)
        XCTAssertEqual(live.map { $0.url.lastPathComponent },[id,image])
        XCTAssertEqual(live.first?.light,.running)
        XCTAssertEqual(live.first?.updated,10)
        XCTAssertEqual(live.last?.light,.done)
        XCTAssertFalse(try XCTUnwrap(live.last?.title).isEmpty)
        for _ in 1...7 {
            let other = UUID().uuidString.lowercased()
            try execute("""
                INSERT INTO threads VALUES ('\(other)','recent','other',NULL,200,200000,0,'Codex Desktop','vscode','text',1,'preview',NULL);
                INSERT INTO h.thread_turns VALUES ('\(other)','done',1,'completed','u',200,201);
                """)
        }
        let ranked = try DesktopSessions.readCodex(home:home)
        XCTAssertEqual(ranked.count,6)
        XCTAssertEqual(ranked.first?.url.lastPathComponent,id)
        try execute("UPDATE h.thread_turns SET status='completed', completed_at=300 WHERE turn_id='current'")
        let final = try XCTUnwrap(DesktopSessions.readCodex(home:home).first)
        XCTAssertEqual(final.light,.done)
        XCTAssertEqual(final.completionRevision,"current")
        let rollout = directory.appendingPathComponent("session.jsonl")
        try Data(#"{"timestamp":"later","type":"event_msg","payload":{"type":"task_complete","turn_id":"current"}}"#.utf8).write(to:rollout)
        let fallback = DesktopSessions.rolloutState(rollout.path)
        XCTAssertEqual(fallback.1, final.completionRevision)
        var indicator = CompletionIndicator()
        XCTAssertEqual(indicator.display(.done,id:id,revision:final.completionRevision), .ready)
        XCTAssertEqual(indicator.display(fallback.0,id:id,revision:fallback.1), .ready)
        XCTAssertEqual(indicator.display(.unknown,id:id), .unknown)
        XCTAssertEqual(indicator.display(.done,id:id), .ready)
        XCTAssertEqual(indicator.display(.done,id:id,revision:final.completionRevision), .ready)
        XCTAssertEqual(indicator.display(.done,id:id,revision:"next"), .done)
    }
}
