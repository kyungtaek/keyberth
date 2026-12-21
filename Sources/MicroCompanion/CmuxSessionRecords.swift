import Foundation
import MicroCore

/// Live registry projections use panel_id, not the durable surface identifier.
/// A shell with lifecycle "running" can have no agent at all.
struct CmuxCurrent: Decodable {
    struct Item: Decodable {
        struct Projection: Decodable { let panel_id, workspace_id: UUID? }
        struct Freshness: Decodable { let state: String }
        struct Agent: Decodable {
            let session_id, last_activity_at: String?
            let state: String
            let has_hook_lifecycle_state: Bool
            var timestamp: Double? {
                guard let last_activity_at else { return nil }
                let format = Date.ISO8601FormatStyle(includingFractionalSeconds:last_activity_at.contains("."))
                return try? format.parse(last_activity_at).timeIntervalSince1970
            }
        }
        let projections: [Projection]
        let agents: [Agent]
        let freshness: Freshness
        let lifecycle: String
    }
    let items: [Item]
    let owner_availability: [String:String]
    let truncated: Bool

    func agents(for target: CmuxTarget) -> [Item.Agent]? {
        guard owner_availability["agent_sessions"] == "available" else { return nil }
        let matches = items.filter { item in
            item.projections.contains { $0.panel_id == target.id && $0.workspace_id == target.workspace }
        }
        if matches.isEmpty && truncated { return nil }
        return matches.filter { $0.freshness.state == "current" && $0.lifecycle == "running" }.flatMap(\.agents)
    }
}

struct CmuxSessionRecords: Decodable {
    struct Status {
        let sessionID: String
        let light: SessionLight
        let updated: Double
        let revision: String
    }
    private struct Record: Decodable {
        let workspace_id, surface_id, session_id: String?
        let active_for_surface: Bool?
        let agent_lifecycle, runtime_status: String?
        let updated_at_unix: Double?
        let active_prompt_turn_id, last_prompt_turn_id: String?
        let pid: Int?
        let stored_pid_exists: Bool?
        var turn: String? { active_prompt_turn_id ?? last_prompt_turn_id }
        var state: String? {
            agent_lifecycle == nil || agent_lifecycle == "unknown" ? runtime_status : agent_lifecycle
        }
    }
    private let sessions: [Record]

    func status(for target: CmuxTarget, current: CmuxCurrent?) -> Status? {
        let records = sessions.filter { row in
            row.surface_id.flatMap(UUID.init(uuidString:)) == target.id &&
            row.workspace_id.flatMap(UUID.init(uuidString:)) == target.workspace
        }
        if let agents = current?.agents(for:target) {
            // The wrapper can leave active_for_surface false during a real turn.
            // The live registry owns the binding. Disk records supply turn identity.
            let candidates = agents.filter { $0.has_hook_lifecycle_state && $0.state != "ended" && $0.session_id != nil }
            guard let agent = candidates.max(by:{ ($0.timestamp ?? 0) < ($1.timestamp ?? 0) }),
                  let id = agent.session_id, !id.isEmpty else { return nil }
            let record = records.first { $0.session_id == id }
            // A process can exit before the next registry update arrives.
            if let record, record.pid != nil && record.stored_pid_exists == false { return nil }
            let time = agent.timestamp
            return status(id:id,state:agent.state,time:time ?? record?.updated_at_unix,turn:record?.turn)
        }

        // Older cmux versions have no current.list. Require positive process and
        // binding evidence, even in workspaces containing just one terminal.
        guard let record = records.filter({ $0.active_for_surface == true }).max(by:{
            ($0.updated_at_unix ?? 0) < ($1.updated_at_unix ?? 0)
        }), let id = record.session_id, !id.isEmpty, let state = record.state,
           record.pid != nil, record.stored_pid_exists == true else { return nil }
        return status(id:id,state:state,time:record.updated_at_unix,turn:record.turn)
    }

    private func status(id:String,state:String,time:Double?,turn:String?) -> Status? {
        guard let time, time.isFinite, time > 0 else { return nil }
        let light: SessionLight
        switch state {
        case "working","running","backgroundWork": light = .running
        case "needs_input","needsInput","blocked": light = .attention
        case "done": light = .done
        case "idle":
            guard let turn, !turn.isEmpty else { return nil }
            light = .done
        default: return nil
        }
        return Status(sessionID:id,light:light,updated:time,revision:id + (turn.map { "/"+$0 } ?? ""))
    }
}
