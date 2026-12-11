import Foundation

// One control per incoming-mail operation, shared with the socket before login.
// Cancellation wakes synchronous waits as well as closing the connection.
final class MailOperation: @unchecked Sendable {
    @TaskLocal static var current: MailOperation?
    private let lock = NSLock()
    private var cancelled = false
    private var handlers = [UUID: () -> Void]()
    private let deadline: DispatchTime

    init(timeout: TimeInterval = 120) { deadline = .now() + timeout }

    @discardableResult func onCancel(_ action: @escaping () -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        let run = cancelled
        if !run { handlers[id] = action }
        lock.unlock()
        if run { action() }
        return id
    }
    func removeHandler(_ id: UUID) {
        lock.lock(); handlers[id] = nil; lock.unlock()
    }
    func cancel() {
        lock.lock()
        cancelled = true
        let actions = Array(handlers.values)
        handlers.removeAll()
        lock.unlock()
        for action in actions { action() }
    }
    func check() throws {
        lock.lock(); let stopped = cancelled; lock.unlock()
        if stopped || Task.isCancelled { throw CancellationError() }
        guard DispatchTime.now() < deadline else {
            throw MailError("Tempo massimo dell’operazione di posta superato.")
        }
    }
    func wait(_ semaphore: DispatchSemaphore, idleTimeout: TimeInterval = 25) throws {
        try check()
        let id = onCancel { semaphore.signal() }
        defer { removeHandler(id) }
        let end = min(deadline, .now() + idleTimeout)
        let result = semaphore.wait(timeout:end)
        try check()
        if result == .timedOut { throw MailError("Il server non ha risposto entro 25 secondi.") }
    }
}
