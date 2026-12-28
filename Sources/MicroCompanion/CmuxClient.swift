import Foundation
import AppKit
import MicroCore

enum CmuxClient {
    typealias Command = ([String]) throws -> Data
    struct FocusIO {
        let command: Command
        let frontmost: () -> String?
        let activate: () throws -> Void
        var isAllowed: () -> Bool = { true }
        func requiring(_ allowed: @escaping () -> Bool) -> Self {
            FocusIO(command: { args in
                guard self.isAllowed(), allowed() else { throw CancellationError() }
                return try command(args)
            },frontmost:frontmost,activate:activate,isAllowed:{ self.isAllowed() && allowed() })
        }
        static let live = FocusIO(command: { try CmuxFocusTransport.shared.command($0) },
            frontmost: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
            activate: { _ = try CmuxClient.run(["-a", "/Applications/cmux.app"], executable: "/usr/bin/open") })
    }
    static func run(_ args: [String], executable: String = "/Applications/cmux.app/Contents/Resources/bin/cmux", timeout: TimeInterval = 4) throws -> Data {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let fd = output.fileHandleForReading.fileDescriptor
        var data = Data(), bytes = [UInt8](repeating: 0, count: 8192)
        while ProcessInfo.processInfo.systemUptime < deadline && data.count <= 8_000_000 {
            var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&item, 1, 100) > 0 else { continue }
            let n = read(fd, &bytes, bytes.count)
            if n <= 0 {
                if process.isRunning { usleep(10000); continue }
                guard process.terminationStatus == 0 else {
                    throw CompanionError(String(decoding: data.prefix(400), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                }
                return data
            }
            data.append(contentsOf: bytes.prefix(n))
        }
        if process.isRunning { process.terminate() }
        throw CompanionError(URL(fileURLWithPath:executable).lastPathComponent + " 응답 시간 또는 크기 제한 초과")
    }
    static func list(command: Command = { try run($0) }) throws -> [CmuxTarget] {
        try CmuxTarget.targets(command(["--json", "--id-format", "uuids", "tree", "--all"]))
    }
    static func sessionRecords(command: Command = { try run($0) }) throws -> CmuxSessionRecords {
        try JSONDecoder().decode(CmuxSessionRecords.self,from:command(["sessions","list","--json","--limit","1000"]))
    }
    static func recentSessions(_ live:[CmuxTarget], command: Command = { try run($0) }) throws -> [(CmuxTarget,CmuxSessionRecords.Status)] {
        let current: CmuxCurrent?
        do {
            let data = try command(["current","--json","--limit","200"])
            current = try JSONDecoder().decode(CmuxCurrent.self, from:data)
        } catch where error.localizedDescription.lowercased().contains("unknown command") {
            current = nil
        }
        let records = try sessionRecords(command:command)
        return live.compactMap { surface in
            guard let status = records.status(for:surface,current:current) else { return nil }
            var target = surface
            target.agentSessionID = status.sessionID
            return (target,status)
        }
    }

    static func focusedID(command: Command = { try run($0) }) throws -> UUID {
        struct Focus: Decodable { let surface_id: UUID }
        struct Identity: Decodable { let focused: Focus }
        let data = try command(["--json","--id-format","uuids","identify","--no-caller"])
        return try JSONDecoder().decode(Identity.self,from:data).focused.surface_id
    }
    static func send(_ chord: String, to target: CmuxTarget) async throws {
        guard let key = FunctionKey.shortcut(chord),
              try focusedID() == target.id else {
            throw CompanionError("활성 터미널이 변경되어 단축키 전송을 취소했습니다.")
        }
        if key.split(separator:"+").dropLast().contains("cmd") {
            try await DesktopShortcut.send(key, to:.cmux)
            return
        }
        // cmux accepts the named "space" key but emits no byte for it.
        _ = try run([key == "space" ? "send" : "send-key", "--window", target.window.uuidString, "--workspace",
                     target.workspace.uuidString, "--surface", target.id.uuidString, key == "space" ? " " : key])
    }
    static func focus(_ target: CmuxTarget, io: FocusIO = .live) throws {
        guard io.isAllowed() else { throw CancellationError() }
        let origin = io.frontmost()
        let token = CmuxFocusFlash.shared.invalidate()
        let live = try list(command:io.command)
        guard let surface = live.first(where:{ $0.sameLocation(as:target) }),
              let expected = target.agentSessionID,
              try recentSessions([surface],command:io.command).first?.0.agentSessionID == expected else {
            throw CompanionError("cmux 대화가 종료되거나 변경됐습니다. 최근 세션을 확인하세요.")
        }
        try moveFocus(target, io:io, origin:origin, token:token)
    }

    private static func moveFocus(_ target: CmuxTarget, io: FocusIO, origin: String?, token: UUID) throws {
        let run = io.command
        func checkIntent() throws {
            guard io.isAllowed(), CmuxFocusFlash.shared.isCurrent(token),
                  io.frontmost() == origin || io.frontmost() == "com.cmuxterm.app" else {
                throw CancellationError()
            }
        }
        let window = ["--window", target.window.uuidString]
        let workspace = ["--workspace", target.workspace.uuidString] + window
        try checkIntent()
        _ = try run(["select-workspace"] + workspace)
        try checkIntent()
        _ = try run(["focus-panel", "--panel", target.id.uuidString] + workspace)
        try checkIntent()
        if io.frontmost() != "com.cmuxterm.app" { try io.activate() }
        try checkIntent()
        _ = try run(["focus-window"] + window)
        guard try focusedID(command:run) == target.id else { throw CompanionError("선택한 cmux 패널로 이동하지 못했습니다.") }
        CmuxFocusFlash.shared.schedule(token) {
            guard io.isAllowed(), io.frontmost() == "com.cmuxterm.app",
                  (try? focusedID(command:run)) == target.id,
                  CmuxFocusFlash.shared.isCurrent(token) else { return }
            _ = try? run(["trigger-flash","--surface",target.id.uuidString] + workspace)
        }
    }
}

extension CmuxClient {
    static func perform(_ input: DeckInput, override: String?, io: FocusIO = .live) async throws {
        guard io.isAllowed() else { throw CancellationError() }
        let run = io.command
        if override == nil, case .turn(let step) = input {
            let origin = io.frontmost()
            let token = CmuxFocusFlash.shared.invalidate()
            let live = try list(command:run)
            let focused = try focusedID(command:run)
            let sessions = try recentSessions(live,command:run).map { $0.0 }
            guard !sessions.isEmpty else { throw CompanionError("열려 있는 cmux 대화가 없습니다.") }
            let position = sessions.firstIndex { $0.id == focused } ?? (step > 0 ? -1 : 0)
            let next = sessions[(position + sessions.count + step) % sessions.count]
            // This fresh tree/registry snapshot already validates location and
            // agent identity; do not repeat both polling calls in focus().
            try moveFocus(next,io:io,origin:origin,token:token)
            return
        }
        if let navigation = CmuxNavigationAction.binding(input, override: override) {
            let location = try CmuxNavigationLocation.decodeIdentity(run(["--json", "--id-format", "uuids", "identify", "--no-caller"]))
            let list = try navigation.listCommand(at: location).map { try run($0) }
            // No neighboring workspace/tab means there is nowhere to move.
            if let command = try navigation.command(at: location, list: list) { _ = try run(command) }
            return
        }
        let live = try list(command:run)
        let focused = try focusedID(command:run)
        guard let index = live.firstIndex(where: { $0.id == focused }) else { throw CompanionError("활성 cmux 터미널이 없습니다.") }
        let target = live[index]
        let workspace = ["--workspace", target.workspace.uuidString, "--window", target.window.uuidString]
        let surface = ["--surface", target.id.uuidString] + workspace
        if let override {
            switch override {
            case "agent.recommended":
                func movement() throws -> Int {
                    let screen=String(decoding:try run(["read-screen"]+surface),as:UTF8.self)
                    guard let offset=RecommendedChoice.movement(in:screen) else {
                        throw CompanionError("현재 터미널에서 추천 표시가 있는 선택지를 확인할 수 없습니다.")
                    }
                    return offset
                }
                var offset=try movement()
                while offset != 0 {
                    let step=offset>0 ? 1 : -1
                    try await send(step>0 ? "down":"up",to:target)
                    try await Task.sleep(for:.milliseconds(80))
                    let next=try movement()
                    guard next==offset-step else { throw CompanionError("선택지가 변경됐습니다. 터미널을 확인하세요.") }
                    offset=next
                }
            case "agent.stop": try await send("ctrl+c",to:target)
            case "agent.wake","agent.hibernate":
                _ = try run(["agent-hibernation",override == "agent.wake" ? "wake" : "hibernate",target.id.uuidString])
            default: try await send(override,to:target)
            }
            return
        }
        switch input {
        case .turn: break // handled above with a single validated snapshot
        case .direction(let direction):
            try focusNeighbor(direction, target, workspace)
        case .key(8), .key(9): try reply(to: target, approve: input == .key(8), surface: surface)
        case .key(11): try await send("space", to: target)
        case .key(12):
            let record = try CodexBinding.recordForFork(target, surface: surface)
            guard let record, let checkpoint = record["checkpoint_id"] as? String, !checkpoint.isEmpty else {
                throw CompanionError("이 터미널에 포크할 대화 기록이 없습니다.")
            }
            let bin = "/Applications/cmux.app/Contents/Resources/bin/"
            let fork: String
            if record["kind"] as? String == "codex", let parent = UUID(uuidString: checkpoint) {
                let id = parent.uuidString.lowercased()
                fork = "env CMUX_AGENT_FORK_PARENT_SESSION_ID=" + id + " " + bin + "cmux-codex-wrapper fork " + id
            } else if (record["fork_command"] as? String)?.isEmpty == false ||
                        (record["fork_arguments"] as? [String])?.isEmpty == false {
                fork = bin + "cmux fork --surface " + target.id.uuidString
            } else {
                throw CompanionError("이 대화에는 실행 가능한 포크 명령이 없습니다.")
            }
            _ = try run(["new-split", "right", "--focus", "true", "--command", fork] + surface)
        case .key(13): try await send("enter", to: target)
        default: break
        }
    }

    private static func focusNeighbor(_ direction: String, _ target: CmuxTarget, _ workspace: [String]) throws {
        struct Pane: Decodable {
            struct Frame: Decodable { let x, y, width, height: Double }
            let id: UUID
            let selected_surface_id: UUID?
            let pixel_frame: Frame
        }
        struct Layout: Decodable { let panes: [Pane] }
        let panes = try JSONDecoder().decode(Layout.self, from: run(["--json","--id-format","uuids","list-panes"] + workspace)).panes
        guard let current = panes.first(where: { $0.selected_surface_id == target.id }) else { return }
        let a = current.pixel_frame
        let horizontal = ["left","right"].contains(direction)
        let positive = ["right","down"].contains(direction)
        func axes(_ f: Pane.Frame) -> (Double,Double,Double,Double) {
            horizontal ? (f.x,f.x+f.width,f.y,f.y+f.height) : (f.y,f.y+f.height,f.x,f.x+f.width)
        }
        let (start,end,low,high) = axes(a)
        let options = panes.compactMap { p -> (UUID,Double,Double)? in
            let (s,e,l,h) = axes(p.pixel_frame)
            let gap = positive ? s-end : start-e
            guard p.id != current.id, gap >= -1, min(high,h) > max(low,l) else { return nil }
            return (p.id, gap, abs(low+high-l-h))
        }
        if let id = options.min(by: { ($0.1,$0.2) < ($1.1,$1.2) })?.0 {
            _ = try run(["focus-pane","--pane",id.uuidString] + workspace)
        }
    }

    static func resume(_ surface: [String]) throws -> [String:Any]? {
        let data = try run(["--json","surface","resume","get"] + surface)
        let root = try JSONSerialization.jsonObject(with: data) as? [String:Any]
        return root?["restore_record"] as? [String:Any] ?? root?["resume_binding"] as? [String:Any]
    }
    private static func reply(to target: CmuxTarget, approve: Bool, surface: [String]) throws {
        let record = try? resume(surface)
        let checkpoint = (record?["checkpoint_id"] ?? record?["checkpoint"]) as? String
        let data = try run(["--json","--id-format","uuids","rpc","feed.list"])
        let feed = try JSONSerialization.jsonObject(with: data) as? [String:Any]
        let matches = (feed?["items"] as? [[String:Any]] ?? []).filter { item in
            guard item["kind"] as? String == "permissionRequest", item["status"] as? String == "pending" else { return false }
            if let id = item["surface_id"] as? String { return UUID(uuidString: id) == target.id }
            guard let checkpoint, !checkpoint.isEmpty, let workstream = item["workstream_id"] as? String else { return false }
            if workstream == checkpoint { return true }
            let fields = workstream.components(separatedBy: ":")
            guard fields.count == 3, fields[0] == "cmux-feed-v1", let session = Data(base64Encoded: fields[2]) else { return false }
            return String(data: session, encoding: .utf8) == checkpoint
        }
        guard matches.count == 1, let id = matches[0]["request_id"] as? String else {
            throw CompanionError("현재 대화의 승인 요청 한 건을 식별할 수 없습니다. cmux Feed를 확인하세요.")
        }
        let params = try JSONSerialization.data(withJSONObject: ["request_id":id,"mode":approve ? "once" : "deny"])
        guard try focusedID() == target.id else { throw CompanionError("활성 세션이 바뀌었습니다.") }
        let response = try run(["--json","rpc","feed.permission.reply",String(decoding: params, as: UTF8.self)])
        guard (try JSONSerialization.jsonObject(with: response) as? [String:Any])?["delivered"] as? Bool == true else {
            throw CompanionError("승인 요청이 이미 종료됐습니다.")
        }
    }
}
