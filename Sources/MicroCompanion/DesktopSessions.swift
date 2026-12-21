import AppKit
import MicroCore

struct DesktopSession {
    let url: URL
    let title: String
    var light: SessionLight
    var completionRevision: String? = nil
    var updated:Double = 0
}

enum DesktopSessions {
    static func visibleCodexSession(in items: [DesktopSession]) -> URL? {
        guard let window = try? ClaudeControls.window(.codex),
              let web = window.descendants({ $0.role == "AXWebArea" }, first:true).first,
              let location = web.url("AXURL") else { return nil }
        let route = (location.fragment ?? location.path).components(separatedBy:"?")[0]
        let parts = route.split(separator:"/")
        if parts.count >= 2, ["local","threads"].contains(String(parts[parts.count-2])),
           let id = UUID(uuidString:String(parts.last!)) {
            return items.first { UUID(uuidString:$0.url.lastPathComponent) == id }?.url
        }
        // Some desktop versions expose the shell URL and the chat title separately.
        let title = ClaudeControls.label(web)
        let matches = items.filter { !$0.title.isEmpty && $0.title == title }
        return matches.count == 1 ? matches[0].url : nil
    }
    static func read(_ profile: AppProfile, pendingT3Only: Bool = false) throws -> [DesktopSession] {
        if profile == .claude { return try ClaudeControls.sessions() }
        if profile == .orca { return try OrcaSessions.read() }
        let home = FileManager.default.homeDirectoryForCurrentUser
        if profile == .codex { return try readCodex(home:home) }
        let db = home.appendingPathComponent(".t3/userdata/statev2.sqlite")
        let pending = "EXISTS (SELECT 1 FROM orchestration_v2_projection_runtime_requests q WHERE q.thread_id=t.thread_id AND q.status='pending')"
        let settled = "(coalesce(json_extract(t.payload_json,'$.settledOverride'),'')='settled' OR json_extract(t.payload_json,'$.settledAt') IS NOT NULL)"
        let scope = "AND NOT "+settled+(pendingT3Only ? " AND "+pending : "")
        let limit = pendingT3Only ? "" : "LIMIT 6"
        let sql = """
            SELECT thread_id AS id,substr(title,1,160) AS title, (julianday(max(t.created_at,
            coalesce((SELECT coalesce(completed_at,requested_at) FROM orchestration_v2_projection_runs r WHERE r.thread_id=t.thread_id ORDER BY ordinal DESC LIMIT 1),''),
            coalesce((SELECT max(coalesce(resolved_at,created_at)) FROM orchestration_v2_projection_runtime_requests q WHERE q.thread_id=t.thread_id),''),
            coalesce(json_extract(t.payload_json,'$.settledAt'),'')))-2440587.5)*86400 AS updated,
            (SELECT CAST(r.ordinal AS TEXT) FROM orchestration_v2_projection_runs r WHERE r.thread_id=t.thread_id ORDER BY r.ordinal DESC LIMIT 1) AS revision,
            CASE WHEN \(settled) THEN 'settled'
            WHEN \(pending)
            THEN 'attention' ELSE (SELECT r.status FROM orchestration_v2_projection_runs r WHERE r.thread_id=t.thread_id ORDER BY r.ordinal DESC LIMIT 1) END AS status
            FROM orchestration_v2_projection_threads t WHERE archived_at IS NULL AND deleted_at IS NULL \(scope) ORDER BY updated DESC,thread_id \(limit)
            """
        func query(_ location: String) throws -> Data {
            return try CmuxClient.run(["-readonly","-json",location,sql], executable:"/usr/bin/sqlite3")
        }
        let data: Data
        do { data = try query(db.path) }
        catch {
            // A closed WAL-mode database can lack shared memory. Only use the
            // checkpoint when there is no WAL containing newer transactions.
            guard !FileManager.default.fileExists(atPath:db.path+"-wal") else { throw error }
            data = try query(db.absoluteString+"?immutable=1")
        }
        guard !data.isEmpty else { return [] }
        struct Row: Decodable { let updated:Double?; let id: String; let title, status, revision: String? }
        let rows = try JSONDecoder().decode([Row].self, from:data)
        let environment = try String(contentsOf:db.deletingLastPathComponent().appendingPathComponent("environment-id")).trimmingCharacters(in:.whitespacesAndNewlines)
        var version = ""
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier:profile.bundleIDs[0]) {
            version = Bundle(url:app)?.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
        }
        return rows.compactMap { row in
            guard let url = T3Navigation.url(installedVersion:version,target:Key(environment:environment,thread:row.id)) else { return nil }
            let states: [String:SessionLight] = ["attention":.attention,"running":.running,"completed":.done,"settled":.empty,"stopped":.empty,"interrupted":.ready,"cancelled":.empty]
            return DesktopSession(url:url,title:row.title ?? row.id,light:states[row.status ?? ""] ?? .unknown,completionRevision:row.revision,updated:row.updated ?? 0)
        }
    }

    // T3's shortcut toggles settlement. Check the exact local thread first so
    // pressing the key on a settled chat cannot reopen it.
    static func t3NeedsSettlement(route:URL, home:URL = FileManager.default.homeDirectoryForCurrentUser) throws -> Bool {
        let directory = home.appendingPathComponent(".t3/userdata")
        let environment = try String(contentsOf:directory.appendingPathComponent("environment-id")).trimmingCharacters(in:.whitespacesAndNewlines)
        let path = route.fragment?.components(separatedBy:"?").first ?? route.path
        let parts = path.split(separator:"/")
        guard parts.count == 2, parts[0] == environment, let thread = UUID(uuidString:String(parts[1])) else {
            throw CompanionError("현재 로컬 T3 세션을 확인할 수 없습니다.")
        }
        let sql = """
            SELECT CASE WHEN json_extract(payload_json,'$.settledOverride')='settled'
                OR json_extract(payload_json,'$.settledAt') IS NOT NULL THEN 0 ELSE 1 END
            FROM orchestration_v2_projection_threads
            WHERE thread_id='\(thread.uuidString.lowercased())' AND archived_at IS NULL AND deleted_at IS NULL
            """
        let data = try CmuxClient.run(["-readonly",directory.appendingPathComponent("statev2.sqlite").path,sql],executable:"/usr/bin/sqlite3")
        switch String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines) {
        case "0": return false
        case "1": return true
        default: throw CompanionError("정리할 T3 세션을 찾을 수 없습니다.")
        }
    }

    /// A desktop originator is shared by the user-facing conversation, its
    /// subagents and background jobs. Filter those before allocating six slots.
    static func readCodex(home: URL) throws -> [DesktopSession] {
        let directory = home.appendingPathComponent(".codex")
        let db = directory.appendingPathComponent("state_5.sqlite")
        let history = directory.appendingPathComponent("thread_history_1.sqlite")
        let hasHistory = FileManager.default.fileExists(atPath: history.path)
        let attach = "ATTACH DATABASE '" + history.absoluteString.replacingOccurrences(of:"'", with:"''") + "?mode=ro' AS turns;"
        func query(_ location: String, history: Bool, legacy: Bool) throws -> Data {
            // Older state databases predate previews and attached threads.
            let visibility = legacy ? "" : "AND t.attached_thread_parent_id IS NULL AND t.preview <> ''"
            let name = legacy ? "t.title" : "coalesce(nullif(trim(t.name),''),t.title)"
            let activity = legacy ? "t.created_at" : "coalesce(nullif(t.recency_at_ms,0)/1000.0,t.created_at)"
            let activityTime = history ? "coalesce(h.completed_at,h.started_at,\(activity))" : activity
            let join = history ? """
                LEFT JOIN turns.thread_turns h ON h.thread_id=t.id AND h.turn_id=(
                    SELECT turn_id FROM turns.thread_turns WHERE thread_id=t.id ORDER BY rollout_ordinal DESC LIMIT 1)
                """ : ""
            let status = history ? "h.status,h.turn_id" : "NULL AS status,NULL AS turn_id"
            let evidence = history ? "OR h.first_user_item_id IS NOT NULL" : ""
            let priority = history ? "CASE WHEN h.status='inProgress' THEN 1 ELSE 0 END DESC," : ""
            let ended = history ? "AND coalesce(h.status,'') NOT IN ('interrupted','failed','cancelled','stopped')" : ""
            let sql = """
                SELECT t.id,substr(\(name),1,160) AS title,t.rollout_path,\(activityTime) AS updated,\(status)
                FROM threads t \(join)
                WHERE t.archived=0 AND t.originator IN ('Codex Desktop','codex_work_desktop')
                AND t.source IN ('vscode','{"custom":"atlas"}','{"custom":"chatgpt"}')
                AND (trim(t.first_user_message,char(9)||char(10)||char(13)||' ')<>'' OR t.has_user_event=1 \(evidence))
                \(visibility) \(ended)
                ORDER BY \(priority) updated DESC,t.id LIMIT 96
                """
            return try CmuxClient.run(["-readonly","-json",location,(history ? attach : "") + sql],executable:"/usr/bin/sqlite3")
        }
        func fetch(_ location: String, history: Bool) throws -> Data {
            do { return try query(location, history:history, legacy:false) }
            catch where error.localizedDescription.contains("no such column: t.") {
                return try query(location,history:history,legacy:true)
            }
        }
        func snapshot(_ location: String) throws -> Data {
            if hasHistory, let data = try? fetch(location,history:true) { return data }
            return try fetch(location,history:false)
        }
        let data: Data
        do { data = try snapshot(db.path) }
        catch {
            guard !FileManager.default.fileExists(atPath:db.path+"-wal") else { throw error }
            data = try snapshot(db.absoluteString+"?immutable=1")
        }
        guard !data.isEmpty else { return [] }
        struct Row: Decodable {
            let id: String
            let title, rollout_path, status, turn_id: String?
            let updated: Double
        }
        // Keep extra candidates for old databases where turns are verified from
        // local rollouts. Stop reading files as soon as six valid slots exist.
        var result = [DesktopSession]()
        for row in try JSONDecoder().decode([Row].self,from:data) {
            guard UUID(uuidString:row.id) != nil, let url=URL(string:"codex://threads/"+row.id) else { continue }
            let light: SessionLight
            let revision: String?
            switch row.status {
            case "inProgress": (light,revision) = (.running,nil)
            case "completed": (light,revision) = (.done,row.turn_id)
            default:
                (light,revision) = rolloutState(row.rollout_path)
                guard light == .running || light == .done else { continue }
            }
            let title = row.title?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            result.append(DesktopSession(url:url,title:title.isEmpty ? "Codex" : title,light:light,
                                         completionRevision:revision,updated:row.updated))
            if result.count == 6 { break }
        }
        return result
    }

    static func rolloutState(_ path: String?) -> (SessionLight,String?) {
        guard let path, let file = FileHandle(forReadingAtPath:path) else { return (.unknown,nil) }
        defer { try? file.close() }
        guard let end = try? file.seekToEnd() else { return (.unknown,nil) }
        do {
            try file.seek(toOffset:end > 131072 ? end-131072 : 0)
            let data = try file.read(upToCount:131072) ?? Data()
            for line in data.split(separator:10).reversed() {
                guard let event = try? JSONSerialization.jsonObject(with:line) as? [String:Any],event["type"] as? String == "event_msg",
                      let payload = event["payload"] as? [String:Any] else { continue }
                switch payload["type"] as? String {
                case "task_complete","turn_complete": return (.done,payload["turn_id"] as? String)
                case "turn_aborted": return (.ready,nil)
                case "task_started","turn_started": return (.running,nil)
                default: continue
                }
            }
        } catch {}
        return (.unknown,nil)
    }

    @MainActor static func open(_ item: DesktopSession, profile: AppProfile) async throws {
        if profile == .orca { return try await OrcaSessions.focus(item) }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier:(profile == .claudeCode ? AppProfile.claude : profile).bundleIDs[0]) else { throw CompanionError(profile.title+" 앱을 찾을 수 없습니다.") }
        if profile == .claude { try ClaudeControls.open(item.url); return }
        _ = try await NSWorkspace.shared.open([item.url], withApplicationAt:app, configuration:.init())
    }
}
