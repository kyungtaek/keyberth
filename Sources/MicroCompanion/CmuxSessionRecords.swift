import Foundation
import MicroCore

/// `cmux sessions list --json` reports saved records, including historical turns.
/// Match the current binding of a live surface, never the newest historical row.
struct CmuxSessionRecords: Decodable {
    struct Status {
        let light: SessionLight
        let updated: Double?
        let revision: String?
    }
    private struct Record: Decodable {
        let workspace_id, surface_id, session_id: String?
        let active_for_surface: Bool?
        let agent_lifecycle, runtime_status: String?
        let updated_at_unix: Double?
        let active_prompt_turn_id, last_prompt_turn_id: String?
        let pid: Int?
        let stored_pid_exists: Bool?

        var updated: Double? {
            guard let value = updated_at_unix, value.isFinite, value > 0 else { return nil }
            return value
        }
        var revision: String? {
            guard let session_id else { return nil }
            return session_id + (active_prompt_turn_id ?? last_prompt_turn_id).map { "/"+$0 }.orEmpty
        }
        var light: SessionLight? {
            let state = agent_lifecycle == nil || agent_lifecycle == "unknown" ? runtime_status : agent_lifecycle
            switch state {
            case "running", "working", "backgroundWork": return .running
            case "needsInput", "needs_input", "blocked": return .attention
            case "idle", "done": return .done
            default: return nil
            }
        }
        var processEnded: Bool { pid != nil && stored_pid_exists == false }
    }
    private let sessions: [Record]

    func status(for target: CmuxTarget, workspace: WorkspaceSignal?, terminalCount: Int) -> Status? {
        let neutral = Status(light:target.active ? .active : .ready,updated:nil,revision:nil)
        let matches = sessions.filter { row in
            row.active_for_surface == true && row.surface_id.flatMap(UUID.init(uuidString:)) == target.id &&
            row.workspace_id.flatMap(UUID.init(uuidString:)) == target.workspace
        }
        if let record = matches.max(by: { a,b in
            if a.updated != b.updated { return (a.updated ?? 0) < (b.updated ?? 0) }
            return (a.session_id ?? "") < (b.session_id ?? "")
        }) {
            // An old hook binding can survive process exit. Do not mark it as working.
            if record.processEnded && (record.light == .running || record.light == .attention) { return neutral }
            if let light = record.light { return Status(light:light,updated:record.updated,revision:record.revision) }
        }
        // The aggregate signal cannot identify a surface in a split/tabbed workspace.
        if terminalCount > 1 { return neutral }
        return workspace.map { Status(light:$0.light(active:target.active),updated:nil,revision:nil) }
    }
}

private extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}
