/// The original timer stays armed. Add read-only probes only when the system
/// has delivered a regular check at least one full interval late.
public struct ConfirmationSchedule {
    public typealias Trigger = AttemptRecord.ConfirmationTiming.Trigger
    public static let pollMS = 15
    private static let lateAfter = Double(pollMS * 2) / 1000
    private static let window = 0.500
    public private(set) var timing = AttemptRecord.ConfirmationTiming()
    private var startedAt: Double?
    private var pendingSince: Double?
    private var lastNegative: Double?
    private var lastEnd: Double?
    private var delayed = false

    public init() {}

    public mutating func arm(acknowledged: Int, now: Double) {
        guard acknowledged == 6, timing.confirmedBy == nil else { return }
        if startedAt == nil { startedAt = now }
        pendingSince = now
    }

    public func shouldSupplement(at now: Double) -> Bool {
        guard let startedAt, pendingSince != nil, delayed else { return false }
        return now - startedAt < Self.window && (timing.extraChecks ?? 0) < 28
    }

    public func canReadNow(at now: Double) -> Bool {
        guard shouldSupplement(at: now), let lastEnd else { return false }
        return now - lastEnd >= 0.012
    }

    public mutating func record(_ trigger: Trigger, start: Double, end: Double, matched: Bool) {
        timing.checks += 1
        timing.scanMS += (end - start) * 1000
        lastEnd = end
        if trigger == .precise {
            timing.extraChecks = (timing.extraChecks ?? 0) + 1
        } else if let pendingSince {
            let wait = start - pendingSince
            timing.maxTimerWaitMS = max(timing.maxTimerWaitMS ?? 0, wait * 1000)
            // A precise wakeup can deliver the normal timer too. That one
            // on-time callback does not mean background deferral has ended.
            if wait >= Self.lateAfter { delayed = true }
            self.pendingSince = nil
        }
        if matched {
            timing.confirmedBy = trigger
            timing.lastNegativeToMatchMS = lastNegative.map { (end - $0) * 1000 }
            pendingSince = nil
        } else {
            lastNegative = start
        }
    }
}
