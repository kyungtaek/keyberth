import AppKit
import XCTest
import MicroCore
@testable import MicroCompanion

final class CmuxFocusTests: XCTestCase {
    final class Fixture: @unchecked Sendable {
        let window = UUID(), workspace = UUID()
        let ids = [UUID(), UUID(), UUID()]
        let lock = NSRecursiveLock()
        var focused = 0
        var front = "com.cmuxterm.app"
        var flashDelay: TimeInterval = 0
        var flashes = [UUID]()
        var visits = [UUID]()
        var vanished = false
        var switchAppOnSelect = false
        var failFlash = false
        var didFlash: ((UUID) -> Void)?
        var attemptedFlash: (() -> Void)?
        func data(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
        var io: CmuxClient.FocusIO {
            .init(command: { try self.command($0) }, frontmost: { self.lock.lock(); defer { self.lock.unlock() }; return self.front },
                  activate: { self.lock.lock(); defer { self.lock.unlock() }; self.front = "com.cmuxterm.app" })
        }
        func target(_ i: Int) throws -> CmuxTarget {
            var result = try XCTUnwrap(CmuxTarget.targets(command(["tree"])).first { $0.id == ids[i] })
            result.agentSessionID = "qa-\(i)"
            return result
        }
        func command(_ args: [String]) throws -> Data {
            lock.lock(); defer { lock.unlock() }
            if args.contains("tree") {
                let surfaces: [[String:Any]] = ids.enumerated().filter { !vanished || $0.offset != 1 }.map {
                    ["id": $0.element.uuidString, "type": "terminal", "title": "QA", "active": $0.offset == focused]
                }
                return try data(["windows": [["id": window.uuidString, "workspaces": [["id": workspace.uuidString, "title": "QA", "panes": [["surfaces": surfaces]]]]]]])
            }
            if args.first == "current" {
                let agents: [[String: Any]] = ids.indices.map { i in
                    ["projections": [["panel_id": ids[i].uuidString, "workspace_id": workspace.uuidString]],
                     "agents": [["session_id": "qa-\(i)", "last_activity_at": "2026-12-27T00:00:00Z", "state": "working", "has_hook_lifecycle_state": true]],
                     "freshness": ["state": "current"], "lifecycle": "running"]
                }
                return try data(["items": agents, "owner_availability": ["agent_sessions": "available"], "truncated": false])
            }
            if args.first == "sessions" {
                return try data(["sessions": ids.indices.map { i in
                    ["surface_id": ids[i].uuidString, "workspace_id": workspace.uuidString, "session_id": "qa-\(i)"]
                }])
            }
            if args.contains("identify") { return try data(["focused": ["surface_id": ids[focused].uuidString]]) }
            if args.first == "select-workspace" { if switchAppOnSelect { front = "qa.other.app" }; return Data() }
            if args.first == "focus-panel" {
                let id = UUID(uuidString: args[2])!
                guard let i = ids.firstIndex(of: id), !(vanished && i == 1) else { throw CompanionError("gone") }
                focused = i; visits.append(id); return Data()
            }
            if args.first == "focus-window" { return Data() }
            if args.first == "trigger-flash" {
                let id = UUID(uuidString: args[2])!
                attemptedFlash?()
                let delay = flashDelay
                lock.unlock(); Thread.sleep(forTimeInterval: delay); lock.lock()
                if failFlash { throw CompanionError("flash failed") }
                flashes.append(id)
                didFlash?(id)
                return Data()
            }
            throw CompanionError("Unexpected command: \(args.first ?? "empty")")
        }
    }

    func testSlowFlashDoesNotSerializeRapidNextSessionInputs() async throws {
        let f = Fixture(); f.flashDelay = 0.2
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<8 { try await CmuxClient.perform(.turn(1), override: nil, io: f.io) }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertEqual(f.focused, 2)
        XCTAssertEqual(f.visits, [f.ids[1],f.ids[2],f.ids[0],f.ids[1],f.ids[2],f.ids[0],f.ids[1],f.ids[2]])
        XCTAssertLessThan(elapsed, 0.2, "Focus must not await each visual effect")
        print("8 navigation inputs with 200ms flash: \(elapsed * 1000)ms")
    }

    func testRapidPreviousAndMixedDirectionsKeepEveryDetent() async throws {
        for (steps,expected) in [([-1,-1,-1,-1],2), ([1,1,-1,1,-1],1)] {
            let f = Fixture(); f.flashDelay = 0.05
            for step in steps { try await CmuxClient.perform(.turn(step), override: nil, io: f.io) }
            XCTAssertEqual(f.focused, expected)
            XCTAssertEqual(f.visits.count, steps.count)
        }
    }

    func testSingleFocusStillFlashesWithoutRefocusingAfterLaterInput() async throws {
        let f = Fixture(); f.flashDelay = 0.08
        let flashed = expectation(description:"Latest target flashed")
        f.didFlash = { if $0 == f.ids[2] { flashed.fulfill() } }
        try CmuxClient.focus(f.target(1), io: f.io)
        try CmuxClient.focus(f.target(2), io: f.io)
        await fulfillment(of:[flashed],timeout:2)
        XCTAssertEqual(f.focused, 2)
        XCTAssertEqual(f.visits, [f.ids[1], f.ids[2]])
        XCTAssertEqual(f.flashes.last, f.ids[2])
    }

    func testMissingOrReboundSessionCannotMoveFocus() throws {
        let f = Fixture(); var target = try f.target(1)
        target.agentSessionID = "replaced"
        XCTAssertThrowsError(try CmuxClient.focus(target, io: f.io))
        target.agentSessionID = "qa-1"; f.vanished = true
        XCTAssertThrowsError(try CmuxClient.focus(target, io: f.io))
        XCTAssertEqual(f.focused, 0); XCTAssertTrue(f.visits.isEmpty)
    }

    func testSwitchingToAnotherAppCancelsRemainingFocusMutations() throws {
        let f = Fixture(); f.switchAppOnSelect = true
        XCTAssertThrowsError(try CmuxClient.focus(f.target(1), io: f.io))
        XCTAssertTrue(f.visits.isEmpty)
        XCTAssertEqual(f.front, "qa.other.app")
    }

    func testFlashFailureDoesNotFailSuccessfulFocus() async throws {
        let f = Fixture(); f.failFlash = true
        let attempted = expectation(description:"Failing cosmetic request attempted")
        f.attemptedFlash = { attempted.fulfill() }
        XCTAssertNoThrow(try CmuxClient.focus(f.target(1), io: f.io))
        await fulfillment(of:[attempted],timeout:2)
        XCTAssertEqual(f.focused, 1)
    }
}

extension CmuxFocusTests {
    func testRPCRoutesExplicitFocusTargetsAndLeavesCosmeticsIndependent() throws {
        let w = UUID().uuidString, ws = UUID().uuidString, sf = UUID().uuidString
        let request = try XCTUnwrap(CmuxFocusTransport.request(["focus-panel","--panel",sf,"--workspace",ws,"--window",w]))
        XCTAssertEqual(request.0,"surface.focus")
        XCTAssertEqual(request.1 as? [String:String],["window_id":w,"workspace_id":ws,"surface_id":sf])
        XCTAssertNil(CmuxFocusTransport.request(["trigger-flash","--surface",sf,"--workspace",ws,"--window",w]))
        XCTAssertNil(CmuxFocusTransport.request(["send","tree"]))
    }

    func testLiveReadOnlyFocusTransport() throws {
        guard ProcessInfo.processInfo.environment["KEYBERTH_CMUX_FOCUS_READONLY"] == "1" else {
            throw XCTSkip("Opt-in: read-only comparison against installed cmux")
        }
        var baseline = [Double]()
        for _ in 0..<3 {
            let start = ProcessInfo.processInfo.systemUptime
            let targets = try CmuxClient.list()
            _ = try CmuxClient.focusedID()
            _ = try CmuxClient.recentSessions(targets)
            baseline.append((ProcessInfo.processInfo.systemUptime-start)*1000)
        }
        print("live CLI list+identify+recent ms: \(baseline)")
        let transport = CmuxFocusTransport()
        var measurements = [Double]()
        for _ in 0..<10 {
            let start = ProcessInfo.processInfo.systemUptime
            let targets = try CmuxClient.list(command:transport.command)
            XCTAssertFalse(targets.isEmpty)
            let focused = try CmuxClient.focusedID(command:transport.command)
            XCTAssertTrue(targets.contains { $0.id == focused })
            _ = try CmuxClient.recentSessions(targets, command:transport.command)
            measurements.append((ProcessInfo.processInfo.systemUptime-start)*1000)
        }
        print("live RPC list+identify+recent ms: \(measurements)")
    }
}

extension CmuxFocusTests {
    /// Full opt-in acceptance test. Never raise cmux over a user working in
    /// another app unless an idle, disposable-window test was explicitly enabled.
    func testLiveIsolatedSessionTurns() async throws {
        guard let workspace = ProcessInfo.processInfo.environment["KEYBERTH_CMUX_FOCUS_QA_WORKSPACE"].flatMap(UUID.init(uuidString:)) else {
            throw XCTSkip("Opt-in: a disposable cmux workspace with three surfaces")
        }
        guard ProcessInfo.processInfo.environment["KEYBERTH_CMUX_FOCUS_QA_ALLOW_ACTIVATION"] == "1" else {
            throw XCTSkip("Window activation not enabled; leave the user's foreground application untouched")
        }
        let transport = CmuxFocusTransport()
        let targets = try CmuxClient.list().filter { $0.workspace == workspace }
        XCTAssertEqual(targets.count,3)
        guard targets.count == 3 else { return }
        let oldID = try CmuxClient.focusedID()
        let old = try CmuxClient.list().first { $0.id == oldID }
        let originalApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let qaIDs = Set(targets.map(\.id))
        let visitsLock = NSLock()
        var visits = [UUID]()
        let command: CmuxClient.Command = { args in
            if args.contains("tree") {
                let tree = try JSONSerialization.jsonObject(with:transport.command(args)) as! [String:Any]
                let windows = (tree["windows"] as! [[String:Any]]).compactMap { window -> [String:Any]? in
                    var result = window
                    let workspaces = (window["workspaces"] as! [[String:Any]]).filter { ($0["id"] as? String)?.lowercased() == workspace.uuidString.lowercased() }
                    guard !workspaces.isEmpty else { return nil }
                    result["workspaces"] = workspaces
                    return result
                }
                return try JSONSerialization.data(withJSONObject:["windows":windows])
            }
            if args.first == "current" {
                let items: [[String:Any]] = targets.enumerated().map { i,t in
                    ["projections":[["panel_id":t.id.uuidString,"workspace_id":workspace.uuidString]],
                     "agents":[["session_id":"qa-\(i)","last_activity_at":"2026-12-27T00:00:00Z","state":"working","has_hook_lifecycle_state":true]],
                     "freshness":["state":"current"],"lifecycle":"running"]
                }
                return try JSONSerialization.data(withJSONObject:["items":items,"owner_availability":["agent_sessions":"available"],"truncated":false])
            }
            if args.first == "sessions" {
                return try JSONSerialization.data(withJSONObject:["sessions":targets.enumerated().map { i,t in
                    ["surface_id":t.id.uuidString,"workspace_id":workspace.uuidString,"session_id":"qa-\(i)"]
                }])
            }
            if args.first == "focus-panel" {
                let id = UUID(uuidString:args[2])!
                guard qaIDs.contains(id) else { throw CompanionError("Non-QA target rejected") }
                visitsLock.lock(); visits.append(id); visitsLock.unlock()
            }
            return try transport.command(args)
        }
        let io = CmuxClient.FocusIO(command:command,frontmost:CmuxClient.FocusIO.live.frontmost,activate:CmuxClient.FocusIO.live.activate)
        defer {
            _ = CmuxFocusFlash.shared.invalidate()
            if let old, (try? CmuxClient.focusedID()).map(qaIDs.contains) == true {
                _ = try? transport.command(["select-workspace","--workspace",old.workspace.uuidString,"--window",old.window.uuidString])
                _ = try? transport.command(["focus-panel","--panel",old.id.uuidString,"--workspace",old.workspace.uuidString,"--window",old.window.uuidString])
                if let originalApp, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.cmuxterm.app" {
                    NSRunningApplication.runningApplications(withBundleIdentifier:originalApp).first?.activate(options:[])
                }
            }
        }
        var first = targets[0]; first.agentSessionID = "qa-0"
        try CmuxClient.focus(first,io:io)
        visitsLock.withLock { visits.removeAll() }
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<8 { try await CmuxClient.perform(.turn(1),override:nil,io:io) }
        let elapsed = (ProcessInfo.processInfo.systemUptime-start)*1000
        XCTAssertEqual(try CmuxClient.focusedID(),targets[2].id)
        XCTAssertEqual(visits,[targets[1].id,targets[2].id,targets[0].id,targets[1].id,targets[2].id,targets[0].id,targets[1].id,targets[2].id])
        try await Task.sleep(for:.milliseconds(250))
        XCTAssertEqual(try CmuxClient.focusedID(),targets[2].id)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.bundleIdentifier,"com.cmuxterm.app")
        print("isolated real cmux RPC 8 turns ms: \(elapsed); synthetic agent metadata")
    }
}

extension CmuxFocusTests {
    func testOneSelectionStillProducesItsVisualEffect() async throws {
        let f = Fixture()
        let flashed = expectation(description:"Single selection flashed")
        f.didFlash = { _ in flashed.fulfill() }
        try CmuxClient.focus(f.target(1),io:f.io)
        await fulfillment(of:[flashed],timeout:2)
        XCTAssertEqual(f.flashes,[f.ids[1]])
        XCTAssertEqual(f.visits,[f.ids[1]])
    }

    func testLaterFocusRequestCancelsAnOlderValidationInFlight() async throws {
        let f = Fixture()
        let oldTarget = try f.target(1), newTarget = try f.target(2)
        let started = expectation(description:"Old request reached its read")
        let release = DispatchSemaphore(value:0)
        let io = f.io
        let delayed = CmuxClient.FocusIO(command: { args in
            if args.contains("tree") { started.fulfill(); _ = release.wait(timeout:.now()+2) }
            return try io.command(args)
        },frontmost:io.frontmost,activate:io.activate)
        let old = Task.detached { try CmuxClient.focus(oldTarget,io:delayed) }
        await fulfillment(of:[started],timeout:1)
        try CmuxClient.focus(newTarget,io:io)
        release.signal()
        do { try await old.value; XCTFail("Old request must be superseded") } catch {}
        XCTAssertEqual(f.focused,2)
        XCTAssertEqual(f.visits,[f.ids[2]])
    }

    func testRelativeNavigationAfterLeavingCmuxDoesNotStealFocus() async throws {
        let f = Fixture(); f.front = "qa.other.app"
        let intent = CmuxNavigationIntent()
        let io = f.io.requiring { intent.isActive }
        intent.cancel()
        do { try await CmuxClient.perform(.turn(1),override:nil,io:io); XCTFail("Old queued input must be cancelled") }
        catch is CancellationError {}
        XCTAssertTrue(f.visits.isEmpty)
        XCTAssertEqual(f.front,"qa.other.app")
    }
}

extension CmuxFocusTests {
    func testNewExplicitNavigationFromAnotherAppStillWorks() async throws {
        let f = Fixture(); f.front = "qa.other.app"
        try await CmuxClient.perform(.turn(1),override:nil,io:f.io)
        XCTAssertEqual(f.focused,1)
        XCTAssertEqual(f.front,"com.cmuxterm.app")
    }
}
