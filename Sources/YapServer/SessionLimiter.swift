import Foundation

public final class SessionLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private let maxConcurrent: Int
    private var count = 0

    public init(maxConcurrent: Int = 4) {
        self.maxConcurrent = maxConcurrent
    }

    public func tryAcquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard count < maxConcurrent else {
            return false
        }
        count += 1
        return true
    }

    public func release() {
        lock.lock()
        defer { lock.unlock() }
        precondition(count > 0, "SessionLimiter.release() called without matching tryAcquire()")
        count -= 1
    }

    public var activeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
