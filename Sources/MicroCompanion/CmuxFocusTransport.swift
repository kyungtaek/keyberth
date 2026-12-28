import Foundation

/// The focus path reuses the same authenticated, signature-checked local socket
/// as held Space. CLI process startup/authentication is not repeated per RPC.
final class CmuxFocusTransport {
    static let shared = CmuxFocusTransport()
    private let lock = NSLock()
    private var connection: CmuxRepeatConnection?

    func command(_ args: [String]) throws -> Data {
        // Flash has its own connection/process: a slow cosmetic response must
        // never hold the navigation connection lock. Saved records are file I/O.
        guard let request = Self.request(args) else { return try CmuxClient.run(args) }
        lock.lock(); defer { lock.unlock() }
        do {
            if connection == nil {
                struct Identity: Decodable { let socket_path: String }
                let data = try CmuxClient.run(["--json","identify","--no-caller"])
                connection = try CmuxRepeatConnection(path:JSONDecoder().decode(Identity.self,from:data).socket_path)
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 1
            while true {
                do { return try connection!.call(request.0, params:request.1) }
                catch let error as CmuxRPCError where error.code == "rate_limited" {
                    let delay = Double(error.retryAfterMilliseconds) / 1000
                    guard ProcessInfo.processInfo.systemUptime + delay <= deadline else { throw error }
                    // Respect server backpressure on this connection. Reconnecting
                    // to reset a polling budget would defeat admission control.
                    Thread.sleep(forTimeInterval:delay)
                }
            }
        } catch {
            if let error = error as? CmuxRPCError, error.code == "rate_limited" { throw error }
            connection = nil
            // An unsupported method is known not to have run; only then use
            // the older CLI compatibility path. Never retry uncertain writes.
            if error.localizedDescription.hasPrefix("method_not_found:") { return try CmuxClient.run(args) }
            throw error
        }
    }
    static func request(_ args: [String]) -> (String,[String:Any])? {
        if args == ["--json","--id-format","uuids","tree","--all"] { return ("system.tree",["all_windows":true]) }
        if args == ["current","--json","--limit","200"] { return ("current.list",["limit":200]) }
        if args == ["--json","--id-format","uuids","identify","--no-caller"] { return ("system.identify",[:]) }
        let method: String
        switch args.first {
        case "select-workspace": method = "workspace.select"
        case "focus-panel": method = "surface.focus"
        case "focus-window": method = "window.focus"
        default: return nil
        }
        var params = [String:Any]()
        for (flag,key) in [("--window","window_id"),("--workspace","workspace_id"),("--panel","surface_id")] {
            if let i = args.firstIndex(of:flag), args.indices.contains(i+1), UUID(uuidString:args[i+1]) != nil { params[key] = args[i+1] }
        }
        return (method,params)
    }
}
