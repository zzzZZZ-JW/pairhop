import Dispatch

/// Accessed only on the service queue. Each readback has a single winner, even
/// when Chrome sends a focus notification at the fallback timer's deadline.
public struct ReadbackSchedule {
    private var generation: UInt64 = 0
    private var pending = false
    private var acceptsFocus = false

    public init() {}

    public mutating func arm(acceptFocus: Bool) -> UInt64 {
        generation &+= 1
        pending = true
        acceptsFocus = acceptFocus
        return generation
    }

    /// A timer may fire before Chrome delivers the focus change. Preserve
    /// that wakeup for a follow-up read, but never grant a second one.
    public mutating func rearm() -> UInt64 {
        arm(acceptFocus: acceptsFocus)
    }

    public mutating func takeFocus() -> Bool {
        guard pending, acceptsFocus else { return false }
        pending = false
        acceptsFocus = false
        return true
    }

    public mutating func takeTimer(_ ticket: UInt64) -> Bool {
        guard pending, ticket == generation else { return false }
        pending = false
        return true
    }
}

/// A fresh permission query for one proposed key, never shared between keys.
/// The background job receives no window, digit, or mutable pairing state.
/// Its result is written once and only read after the group has completed.
public final class PostAccessCheck: @unchecked Sendable {
    public enum Result: Equatable { case allowed, denied, expired, timedOut }

    private let done = DispatchGroup()
    private var granted = false
    private var completedAt: UInt64 = 0

    public init(on queue: DispatchQueue, check: @escaping @Sendable () -> Bool) {
        done.enter()
        queue.async {
            self.granted = check()
            self.completedAt = DispatchTime.now().uptimeNanoseconds
            self.done.leave()
        }
    }

    public func result(until deadline: DispatchTime, maxAgeNS: UInt64 = 30_000_000) -> Result {
        guard done.wait(timeout: deadline) == .success else { return .timedOut }
        guard granted else { return .denied }
        let age = DispatchTime.now().uptimeNanoseconds - completedAt
        return age < maxAgeNS ? .allowed : .expired
    }
}
