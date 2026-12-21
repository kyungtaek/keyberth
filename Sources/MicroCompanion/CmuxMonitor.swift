import Foundation
import MicroCore

/// A terminal listing is authoritative about presence; a failed read is not.
struct CmuxMonitor {
    struct Observation {
        let target: CmuxTarget
        let light: SessionLight
        let updated: Double
    }

    private static let grace: TimeInterval = 12
    private var failureStarted: TimeInterval?
    private(set) var rows = [CmuxTarget?](repeating:nil,count:6)
    private(set) var lights = [SessionLight](repeating:.empty,count:6)

    mutating func publish(_ observations: [Observation], now: TimeInterval) {
        failureStarted = nil
        var seen = Set<String>()
        let ranked = observations.sorted { a,b in
            let aw = Self.workPriority(a.light), bw = Self.workPriority(b.light)
            if aw != bw { return aw > bw }
            if a.updated != b.updated { return a.updated > b.updated }
            if a.updated == 0 && a.target.active != b.target.active { return a.target.active }
            return a.target.id.uuidString < b.target.id.uuidString
        }.filter { seen.insert(($0.target.agentSessionID ?? $0.target.id.uuidString).lowercased()).inserted }
        rows = (0..<6).map { ranked.indices.contains($0) ? ranked[$0].target : nil }
        lights = (0..<6).map { ranked.indices.contains($0) ? ranked[$0].light : .empty }
    }

    static func workPriority(_ light:SessionLight) -> Int { light == .running || light == .attention ? 1 : 0 }

    mutating func treeFailed(now: TimeInterval) {
        if failureStarted == nil { failureStarted = now }
        guard let failureStarted, now-failureStarted >= Self.grace else { return }
        rows = .init(repeating:nil,count:6)
        lights = .init(repeating:.empty,count:6)
    }
}
