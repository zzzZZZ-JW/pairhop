/// One official six-field form. Only the next empty position may be written.
/// The caller checks window identity, user activity and the whole-request deadline.
public struct InputProgress {
    public enum Focus: Equatable {
        case field(Int)
        case unavailable
        case elsewhere
    }

    public enum Action: Equatable {
        case send(Int)
        case retry(Int)
        case wait
        case awaitConnection
        case stop(String)
    }

    public private(set) var sent = 0
    public private(set) var acknowledged = 0
    public private(set) var retries = 0
    public private(set) var awaitingConnection = false
    private var lastPost = 0.0
    private var unchangedSince: Double?
    private var retryEligible = false
    private var preflightsRemaining = 1
    private var fastReads = 0
    private static let fastReadWindow = 0.030
    private static let settleTime = 0.300
    private static let stableTime = 0.060
    private static let progressTimeout = 0.750

    public init() {}

    /// Call only after both events were posted. A retry never advances the index.
    public mutating func didPost(at now: Double) {
        if sent == acknowledged { sent += 1 } else { retries += 1 }
        lastPost = now
        preflightsRemaining = 2
        fastReads = 0
        unchangedSince = nil
        retryEligible = retries == 0
    }

    /// Let the next focus notification wake us first. The sixth field has
    /// no next focus change, so check its value sooner.
    public var postDelayMS: Int { sent == 6 ? 2 : 5 }

    /// Only an actual post starts a short burst. The final digit gets one
    /// more timer in place of a focus wakeup. End the burst on submission.
    public mutating func reserveFastRead(at now: Double) -> Int? {
        let limit = sent == 6 ? 6 : 5
        guard sent > 0, !awaitingConnection, fastReads < limit,
              now - lastPost < Self.fastReadWindow else { return nil }
        fastReads += 1
        return fastReads == 1 ? postDelayMS : 3
    }

    /// Overlap permission work only on the initial frame and the first two
    /// quick reads after a post. A later send still requires a fresh check.
    public mutating func reservePreflight(at now: Double) -> Bool {
        guard sent < 6, preflightsRemaining > 0,
              sent == 0 || now - lastPost < Self.fastReadWindow else { return false }
        preflightsRemaining -= 1
        return true
    }

    /// The browser may publish a digit while we read its siblings. Read that
    /// position last, once, and restore form order for full-prefix validation.
    public func readFields(_ read: (Int) -> String?) -> [String]? {
        let pending = acknowledged < sent ? acknowledged : nil
        var values = Array(repeating: "", count: 6)
        for index in values.indices where index != pending {
            guard let value = read(index) else { return nil }
            values[index] = value
        }
        if let pending {
            guard values.indices.contains(pending), let value = read(pending) else { return nil }
            values[pending] = value
        }
        return values
    }

    private func retryReady(at now: Double) -> Bool {
        guard retryEligible, let unchangedSince else { return false }
        return now - unchangedSince >= Self.stableTime && now - lastPost < Self.progressTimeout
    }

    /// A brief mismatch is common while the browser updates value and focus.
    /// Keep the normal polling rate for a stalled field or a pending submission.
    public func pollDelayMS(at now: Double) -> Int {
        if sent == 6 { return 15 }
        return now - lastPost < Self.fastReadWindow ? 5 : 10
    }

    /// A late value can arrive while reading the focus or building the events.
    /// A failed last check permanently disarms replay for this position.
    public mutating func canPost(index: Int, focus: Focus, value: String?, now: Double) -> Bool {
        guard !awaitingConnection, index == acknowledged, (0..<6).contains(index),
              focus == .field(index), value == "" else {
            retryEligible = false
            return false
        }
        return index == sent || retryReady(at: now)
    }

    public mutating func next(values: [String]?, pin: String, focus: Focus, now: Double) -> Action {
        if awaitingConnection { return .awaitConnection }
        let elapsed = now - lastPost
        if sent < 6, focus == .elsewhere { return .stop("unexpected_input_or_focus") }
        guard let values else {
            retryEligible = false
            if sent == 6 { return .wait }
            return sent > 0 && elapsed < Self.progressTimeout ? .wait : .stop("target_unreadable")
        }
        guard let visible = PairingRules.matchingPrefix(values: values, pin: pin) else {
            return .stop(sent == 6 ? "values_changed_after_submit" : "unexpected_input_or_focus")
        }
        // A cleared form may already be submitting. Only observe the result from here.
        if sent == 6, visible == 0 {
            awaitingConnection = true
            return .awaitConnection
        }
        guard (acknowledged...sent).contains(visible) else {
            return .stop(sent == 6 ? "values_changed_after_submit" : "unexpected_input_or_focus")
        }
        acknowledged = visible
        if acknowledged == 6 {
            awaitingConnection = true
            return .awaitConnection
        }
        if acknowledged == sent, focus == .field(sent) { return .send(sent) }

        // Chrome publishes the value and focus through different AX attributes.
        // Either may arrive first. Never infer a completed digit from focus alone.
        if sent == 6, focus != .field(5) {
            retryEligible = false
            return .wait
        }
        guard sent > 0, focus == .field(sent - 1) || focus == .field(sent) || focus == .unavailable else {
            return .stop("unexpected_input_or_focus")
        }
        guard elapsed < Self.progressTimeout else {
            if sent == 6 {
                awaitingConnection = true
                return .awaitConnection
            }
            return .stop("input_progress_timeout")
        }
        // One replay per request, after two separated observations of the exact
        // pre-post state. Even a temporary advance rules out replay for this key.
        if acknowledged == sent || focus != .field(acknowledged) { retryEligible = false }
        if retryEligible, elapsed >= Self.settleTime {
            if unchangedSince == nil { unchangedSince = now }
            if retryReady(at: now) { return .retry(acknowledged) }
        }
        return .wait
    }
}
