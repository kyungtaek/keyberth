import Foundation
import MicroCore

/// A terminal listing is authoritative about presence; a failed read is not.
struct CmuxMonitor {
    struct Observation {
        let target: CmuxTarget
        /// Nil indicates that only this workspace's status could not be read.
        let light: SessionLight?
        let updated: Double
    }

    private struct Confirmed {
        let target: CmuxTarget
        let light: SessionLight
        let time: TimeInterval
    }

    private static let grace: TimeInterval = 12
    private var confirmed: [UUID: Confirmed] = [:]
    private var failureStarted: TimeInterval?
    private(set) var rows = [CmuxTarget?](repeating:nil,count:6)
    private(set) var lights = [SessionLight](repeating:.empty,count:6)

    mutating func publish(_ observations: [Observation], now: TimeInterval) {
        failureStarted = nil
        var next: [UUID: Confirmed] = [:]
        let resolved = observations.map { observation -> (Observation,SessionLight) in
            let target = observation.target
            if let light = observation.light {
                next[target.id] = Confirmed(target:target,light:light,time:now)
                return (observation,light)
            }
            if let prior = confirmed[target.id], prior.target.sameLocation(as:target), now-prior.time < Self.grace {
                next[target.id] = prior
                return (observation,prior.light)
            }
            // Presence is confirmed even if the agent status is unavailable.
            return (observation,target.active ? .active : .ready)
        }
        let ranked = resolved.sorted { a,b in
            let aw = Self.workPriority(a.1), bw = Self.workPriority(b.1)
            if aw != bw { return aw > bw }
            if a.0.updated != b.0.updated { return a.0.updated > b.0.updated }
            if a.0.updated == 0 && a.0.target.active != b.0.target.active { return a.0.target.active }
            return a.0.target.id.uuidString < b.0.target.id.uuidString
        }
        confirmed = next
        rows = (0..<6).map { ranked.indices.contains($0) ? ranked[$0].0.target : nil }
        lights = (0..<6).map { ranked.indices.contains($0) ? ranked[$0].1 : .empty }
    }

    static func workPriority(_ light:SessionLight) -> Int { light == .running || light == .attention ? 1 : 0 }

    mutating func treeFailed(now: TimeInterval) {
        if failureStarted == nil { failureStarted = now }
        guard let failureStarted, now-failureStarted >= Self.grace else { return }
        confirmed.removeAll()
        rows = .init(repeating:nil,count:6)
        lights = .init(repeating:.empty,count:6)
    }
}
