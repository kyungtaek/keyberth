import AppKit
import MicroCore

/// Reads Orca's host-scoped CLI. Conversation text is neither decoded nor stored.
enum OrcaSessions {
    struct Reply<T: Decodable>: Decodable {
        let ok: Bool
        let result: T?
        struct Failure: Decodable { let code: String? }
        let error: Failure?
    }

    struct Agent: Decodable {
        let orcaSessionId, kind, state, title, workspace, worktreeId, paneKey: String?
        let updatedAt: Double?
    }

    struct AgentList: Decodable { let agents: [Agent] }
    struct Places: Decodable { let places: [Agent] }
    struct Focus: Decodable {
        struct Receipt: Decodable { let navigated: Bool? }
        let focus: Receipt
    }
    struct Terminals: Decodable {
        struct Row: Decodable { let tabId, leafId, handle: String? }
        let terminals: [Row]
    }

    static func result<T: Decodable>(_ type: T.Type, in data: Data) throws -> T {
        let reply = try JSONDecoder().decode(Reply<T>.self, from: data)
        guard reply.ok, let result = reply.result else {
            if reply.error?.code == "runtime_unavailable" {
                throw CompanionError("Orca가 실행 중일 때 세션을 확인할 수 있습니다.")
            }
            throw CompanionError("Orca 세션 정보를 확인할 수 없습니다.")
        }
        return result
    }

    private static func sessionUUID(_ id: String?) -> UUID? {
        let prefix = "orca_session_id:"
        guard let id else { return nil }
        // The JSON uses bare UUIDs; the CLI adds the prefix to human-readable addresses.
        return UUID(uuidString: id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : id)
    }

    static func decode(_ data: Data) throws -> [DesktopSession] {
        let rows = try result(AgentList.self, in: data).agents
        let states: [String: SessionLight] = ["working": .running, "waiting": .attention,
                                             "blocked": .attention, "done": .done, "idle": .ready]
        var byID = [UUID: DesktopSession]()
        for row in rows {
            guard let id = sessionUUID(row.orcaSessionId),
                  row.kind == "chat" || row.kind == "terminal",
                  let url = URL(string: "keyberth-orca://session/" + id.uuidString.lowercased()) else { continue }
            let rawTime = row.updatedAt ?? 0
            let instant = rawTime.isFinite && rawTime > 0 ? rawTime / 1000 : 0
            let light = states[row.state ?? ""] ?? .unknown
            let title = [row.title, row.workspace].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "Orca 세션"
            let item = DesktopSession(url: url, title: String(title.prefix(160)), light: light,
                                      completionRevision: light == .done && instant > 0 ? String(rawTime) : nil,
                                      updated: instant)
            if byID[id] == nil || byID[id]!.updated < item.updated { byID[id] = item }
        }
        return byID.values.sorted {
            $0.updated == $1.updated ? $0.url.absoluteString < $1.url.absoluteString : $0.updated > $1.updated
        }
    }

    static func appURL() -> URL? {
        guard let bundleID = AppProfile.orca.bundleIDs.first else { return nil }
        let fallback = URL(fileURLWithPath: "/Applications/Orca.app")
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) ??
            (Bundle(url: fallback)?.bundleIdentifier == bundleID ? fallback : nil)
    }

    static func run(_ arguments: [String], app: URL? = nil, timeout: TimeInterval = 2) throws -> Data {
        guard let app = app ?? appURL() else { throw CompanionError("Orca 앱을 찾을 수 없습니다.") }
        let cli = app.appendingPathComponent("Contents/Resources/bin/orca").path
        guard FileManager.default.isExecutableFile(atPath: cli) else {
            throw CompanionError("Orca의 CLI를 찾을 수 없습니다.")
        }
        return try CmuxClient.run(arguments + ["--environment", "local", "--json"], executable: cli, timeout: timeout)
    }

    static func read() throws -> [DesktopSession] {
        try decode(run(["agent", "list"]))
    }

    static func terminalHandle(in data: Data, paneKey: String) throws -> String {
        let rows = try result(Terminals.self, in: data).terminals
        let matches = Set(rows.compactMap { row -> String? in
            guard let tab = row.tabId, let leaf = row.leafId, tab + ":" + leaf == paneKey,
                  let handle = row.handle, handle.hasPrefix("term_") else { return nil }
            return handle
        })
        guard matches.count == 1, let handle = matches.first else {
            throw CompanionError("이 Orca 세션의 터미널을 하나로 확인할 수 없습니다.")
        }
        return handle
    }

    static func verifyFocus(_ data: Data) throws {
        let receipt = try result(Focus.self, in: data)
        guard receipt.focus.navigated == true else {
            throw CompanionError("Orca에서 터미널 탭 이동을 확인하지 못했습니다.")
        }
    }

    @MainActor static func focus(_ item: DesktopSession) async throws {
        guard item.url.scheme == "keyberth-orca", item.url.host == "session",
              let id = UUID(uuidString: item.url.lastPathComponent) else {
            throw CompanionError("올바르지 않은 Orca 세션입니다.")
        }
        try await Task.detached {
            let places = try result(Places.self, in: run(["agent", "show", "orca_session_id:" + id.uuidString.lowercased()])).places
            guard places.count == 1, let place = places.first else {
                throw CompanionError("Orca 세션이 닫혔거나 여러 창에 열려 있습니다.")
            }
            guard place.kind == "terminal", let pane = place.paneKey, let worktree = place.worktreeId else {
                throw CompanionError("Orca 채팅 알림은 지원하지만, 채팅 탭 이동은 Orca에서 직접 해주세요.")
            }
            let selector = worktree.hasPrefix("folder:") || worktree.hasPrefix("id:") ? worktree : "id:" + worktree
            let terminals = try run(["terminal", "list", "--worktree", selector])
            let handle = try terminalHandle(in: terminals, paneKey: pane)
            try verifyFocus(run(["terminal", "switch", "--terminal", handle]))
        }.value
    }
}
