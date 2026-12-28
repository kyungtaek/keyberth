import Foundation

/// Cosmetic work never owns the input queue. Keep at most the latest pending
/// flash, and never select a workspace/panel from this worker.
final class CmuxFocusFlash {
    static let shared = CmuxFocusFlash()
    private let lock = NSLock()
    private let worker = DispatchQueue(label: "keyberth.cmux.flash", qos: .userInitiated)
    private var generation = UUID()
    private var pending: (() -> Void)?
    private var running = false

    func invalidate() -> UUID {
        lock.lock(); defer { lock.unlock() }
        generation = UUID()
        pending = nil
        return generation
    }
    func isCurrent(_ token: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return generation == token
    }
    func schedule(_ token: UUID, effect: @escaping () -> Void) {
        lock.lock()
        guard generation == token else { lock.unlock(); return }
        pending = { [weak self] in if self?.isCurrent(token) == true { effect() } }
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()
        worker.async { [self] in
            while true {
                lock.lock()
                guard let next = pending else { running = false; lock.unlock(); return }
                pending = nil
                lock.unlock()
                next()
            }
        }
    }
}

/// An app/profile change invalidates queued and already-dispatched inputs,
/// including a worker that has not begun its first request yet.
final class CmuxNavigationIntent {
    private let lock = NSLock()
    private var active = true
    var isActive: Bool { lock.lock(); defer { lock.unlock() }; return active }
    func cancel() { lock.lock(); active = false; lock.unlock() }
}
