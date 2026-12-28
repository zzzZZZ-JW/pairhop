import Foundation

public enum PairingRules {
    public static let extensionID = "pejdijmoenmkgeppbflobdenhhabjlaj"
    private static let popup = "chrome-extension://\(extensionID)/page_popup.html"
    private static let completion = "chrome-extension://\(extensionID)/completion_list.html"

    public static func pin(from text: String) -> String? {
        var digits = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 48...57:
                guard digits.utf8.count < 6 else { return nil }
                digits.unicodeScalars.append(scalar)
            case 9, 10, 13, 32, 0x00a0, 0x202f, 0x2009: continue
            default: return nil
            }
        }
        return digits.utf8.count == 6 ? digits : nil
    }

    public static func isPopupURL(_ text: String) -> Bool { matches(text, page: popup) }
    public static func isCompletionURL(_ text: String) -> Bool { matches(text, page: completion) }

    /// Compare the literal scheme, authority and path before any URL decoding.
    private static func matches(_ text: String, page: String) -> Bool {
        if text == page { return true }
        guard text.hasPrefix(page + "?") || text.hasPrefix(page + "#") else { return false }
        return URLComponents(string: text) != nil
    }

    public static func isExpectedProgress(values: [String], pin: String, entered: Int) -> Bool {
        matchingPrefix(values: values, pin: pin) == entered
    }

    /// Only a contiguous, exact ASCII prefix followed by empty fields is meaningful.
    static func matchingPrefix(values: [String], pin: String) -> Int? {
        guard values.count == 6, pin.utf8.count == 6 else { return nil }
        var count = 0
        for (index, digit) in pin.utf8.enumerated() {
            guard (48...57).contains(digit) else { return nil }
            let field = values[index].utf8
            if field.isEmpty { continue }
            guard index == count, field.count == 1, field.first == digit else { return nil }
            count += 1
        }
        return count
    }
}

/// No raw PIN, page text, account name or website URL belongs in this type.
public struct AttemptRecord: Codable {
    public enum Activity: String, Codable {
        case keyboard, modifier, mouse
    }

    /// Aggregate durations only. Never include field values or per-key traces.
    public struct InputTiming: Codable {
        public var readyToLastPostMS: Double?
        public var scheduledWaitMS = 0.0
        public var permissionWaitMS = 0.0
        public var revalidationMS = 0.0
        public var readbackMS = 0.0
        public var focusWakeups = 0
        public var readbacks = 0

        public init() {}
    }

    /// Times and counters only. No accessibility elements or interface text.
    public struct ConfirmationTiming: Codable {
        public enum Trigger: String, Codable { case timer, precise }
        public internal(set) var checks = 0
        public internal(set) var extraChecks: Int? = 0
        public internal(set) var scanMS = 0.0
        public internal(set) var confirmedBy: Trigger?
        public internal(set) var lastNegativeToMatchMS: Double?
        public internal(set) var maxTimerWaitMS: Double?
    }

    public let id: String
    public let timestamp: Date
    public let outcome: String
    public let readyToInputMS: Double?
    public let observedToInputMS: Double?
    public let observedToConfirmedMS: Double?
    /// Kept for compatibility: distinct positions posted, including an unacknowledged last key.
    public let enteredDigits: Int
    public let acknowledgedDigits: Int?
    public let retryCount: Int?
    public let inputActivity: Activity?
    public let timing: InputTiming?
    public let confirmation: ConfirmationTiming?
    public let reason: String?
    public init(id: String, outcome: String, readyToInputMS: Double?, observedToInputMS: Double?,
                observedToConfirmedMS: Double?, enteredDigits: Int, reason: String?,
                acknowledgedDigits: Int? = nil, retryCount: Int? = nil, inputActivity: Activity? = nil,
                timing: InputTiming? = nil, confirmation: ConfirmationTiming? = nil) {
        self.id = id; self.timestamp = Date(); self.outcome = outcome
        self.readyToInputMS = readyToInputMS; self.observedToInputMS = observedToInputMS
        self.observedToConfirmedMS = observedToConfirmedMS; self.enteredDigits = enteredDigits; self.reason = reason
        self.acknowledgedDigits = acknowledgedDigits; self.retryCount = retryCount; self.inputActivity = inputActivity
        self.timing = timing
        self.confirmation = confirmation
    }
}
