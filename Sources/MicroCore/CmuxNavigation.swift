import Foundation

/// UI navigation is independent of whether the focused surface is a terminal.
public struct CmuxNavigationLocation: Decodable, Equatable {
    public let window_id: UUID
    public let workspace_id: UUID
    public let pane_id: UUID?
    public let surface_id: UUID?

    private struct Identity: Decodable { let focused: CmuxNavigationLocation }

    public static func decodeIdentity(_ data: Data) throws -> Self {
        try JSONDecoder().decode(Identity.self, from: data).focused
    }

    fileprivate var windowArgs: [String] { ["--window", window_id.uuidString] }
    fileprivate var workspaceArgs: [String] { ["--workspace", workspace_id.uuidString] + windowArgs }
}

public enum CmuxNavigationAction: String, CaseIterable {
    case previousWorkspace = "agent.cmux.previousWorkspace"
    case nextWorkspace = "agent.cmux.nextWorkspace"
    case previousTab = "agent.cmux.previousTab"
    case nextTab = "agent.cmux.nextTab"
    case newWorkspace = "agent.cmux.newWorkspace"
    case newTab = "agent.cmux.newTab"
    case sidebarToggle = "agent.cmux.sidebarToggle"
    case sidebarSessions = "agent.cmux.sidebarSessions"
    case sidebarFiles = "agent.cmux.sidebarFiles"
    case sidebarFind = "agent.cmux.sidebarFind"
    case splitLeft = "agent.cmux.splitLeft"
    case splitUp = "agent.cmux.splitUp"
    case splitRight = "agent.splitRight"
    case splitDown = "agent.splitDown"

    public var title: String {
        switch self {
        case .previousWorkspace: return "이전 워크스페이스"
        case .nextWorkspace: return "다음 워크스페이스"
        case .previousTab: return "현재 패널의 이전 탭"
        case .nextTab: return "현재 패널의 다음 탭"
        case .newWorkspace: return "새 워크스페이스"
        case .newTab: return "현재 패널에 새 터미널 탭"
        case .sidebarToggle: return "오른쪽 사이드 패널 전환"
        case .sidebarSessions: return "사이드 패널 · 세션"
        case .sidebarFiles: return "사이드 패널 · 파일"
        case .sidebarFind: return "사이드 패널 · 검색"
        case .splitLeft: return "왼쪽 터미널 분할"
        case .splitUp: return "위쪽 터미널 분할"
        case .splitRight: return "오른쪽 터미널 분할"
        case .splitDown: return "아래 터미널 분할"
        }
    }

    public static func binding(_ input: DeckInput, override: String?) -> Self? {
        if let override { return Self(rawValue: override) }
        switch input {
        case .key(7): return .newWorkspace
        case .key(10): return .sidebarToggle
        default: return nil
        }
    }

    /// For navigation within a window or pane, only the matching collection's IDs matter.
    public func listCommand(at location: CmuxNavigationLocation) -> [String]? {
        switch self {
        case .previousWorkspace, .nextWorkspace:
            return ["--json", "--id-format", "uuids", "workspace", "list"] + location.windowArgs
        case .previousTab, .nextTab:
            return ["--json", "--id-format", "uuids", "list-panes"] + location.workspaceArgs
        default: return nil
        }
    }

    public func command(at location: CmuxNavigationLocation, list: Data? = nil) throws -> [String]? {
        let args = location.workspaceArgs
        switch self {
        case .previousWorkspace, .nextWorkspace:
            struct Workspace: Decodable { let id: UUID }
            struct List: Decodable { let workspaces: [Workspace] }
            guard let list,
                  let next = Self.neighbor(try JSONDecoder().decode(List.self, from: list).workspaces.map(\.id),
                                           current: location.workspace_id, delta: self == .previousWorkspace ? -1 : 1)
            else { return nil }
            return ["workspace", "select", next.uuidString] + location.windowArgs
        case .previousTab, .nextTab:
            struct Pane: Decodable { let id: UUID; let surface_ids: [UUID] }
            struct List: Decodable { let panes: [Pane] }
            guard let list, let current = location.surface_id, let pane = try JSONDecoder().decode(List.self, from: list).panes.first(where: { $0.id == location.pane_id }),
                  let next = Self.neighbor(pane.surface_ids, current: current, delta: self == .previousTab ? -1 : 1)
            else { return nil }
            return ["focus-panel", "--panel", next.uuidString] + args
        case .newWorkspace:
            return ["new-workspace", "--focus", "true"] + location.windowArgs
        case .newTab:
            guard let pane = location.pane_id else { return nil }
            return ["new-surface", "--type", "terminal", "--pane", pane.uuidString, "--focus", "true"] + args
        case .sidebarToggle:
            return ["right-sidebar", "toggle"] + args
        case .sidebarSessions, .sidebarFiles, .sidebarFind:
            let mode = [Self.sidebarSessions: "sessions", .sidebarFiles: "files", .sidebarFind: "find"][self]!
            return ["right-sidebar", "set", mode, "--no-focus"] + args
        case .splitLeft, .splitUp, .splitRight, .splitDown:
            guard let surface = location.surface_id else { return nil }
            let direction = [Self.splitLeft: "left", .splitUp: "up", .splitRight: "right", .splitDown: "down"][self]!
            return ["new-split", direction, "--focus", "true", "--surface", surface.uuidString] + args
        }
    }

    private static func neighbor(_ ordered: [UUID], current: UUID, delta: Int) -> UUID? {
        guard ordered.count > 1, let index = ordered.firstIndex(of: current) else { return nil }
        return ordered[(index + ordered.count + delta) % ordered.count]
    }
}
