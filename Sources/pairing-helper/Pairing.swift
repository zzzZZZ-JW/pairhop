import AppKit
import ApplicationServices
import CoreGraphics
import PairingCore

func monotonic() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }

/// Only compare counters. No keyboard listener, key contents or counter values in records.
struct HardwareInput {
    private let keyboard = CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown)
    private let modifier = CGEventSource.counterForEventType(.hidSystemState, eventType: .flagsChanged)
    private let left = CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDown)
    private let right = CGEventSource.counterForEventType(.hidSystemState, eventType: .rightMouseDown)
    private let other = CGEventSource.counterForEventType(.hidSystemState, eventType: .otherMouseDown)

    func change() -> AttemptRecord.Activity? {
        let current = HardwareInput()
        if keyboard != current.keyboard { return .keyboard }
        if left != current.left || right != current.right || other != current.other { return .mouse }
        if modifier != current.modifier { return .modifier }
        return nil
    }
}

final class Attempt {
    let id = UUID().uuidString
    let source: PinWindow
    let target: Popup
    let observedAt: Double
    let readyAt = monotonic()
    let hardwareInput: HardwareInput
    var progress = InputProgress()
    var readback = ReadbackSchedule()
    var readbackTimer: ReadTimer?
    var confirmation = ConfirmationSchedule()
    var confirmationTimer: ReadTimer?
    var timing = AttemptRecord.InputTiming()
    var waitingSince: Double?
    var needsRevalidation = false
    var inputAt: Double?
    var deadline: Double { readyAt + 3 }

    init(source: PinWindow, target: Popup, observedAt: Double, hardwareInput: HardwareInput) {
        self.source = source
        self.target = target
        self.observedAt = observedAt
        self.hardwareInput = hardwareInput
    }

    func readProgress() -> InputProgress.Action {
        if progress.awaitingConnection { return .awaitConnection }
        let start = monotonic()
        let values = target.values(for: progress)
        let focus = target.focus
        let now = monotonic()
        timing.readbackMS += (now - start) * 1000
        timing.readbacks += 1
        let action = progress.next(values: values, pin: source.pin, focus: focus, now: now)
        if progress.acknowledged == 6, inputAt == nil { inputAt = now }
        return action
    }
}

extension PairingService {
    /// AX IPC may have blocked since the last check. Recheck the environment at
    /// the actual post boundary, including after a potentially slow rediscovery.
    private func canContinue(_ a: Attempt) -> Bool {
        guard active === a else { return false }
        guard !stopped, !suspended, AXIsProcessTrusted(),
              !a.target.process.app.isTerminated, !a.source.process.app.isTerminated else {
            interrupt(a, reason: "permission_or_process_changed")
            return false
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == a.target.process.app.processIdentifier else {
            interrupt(a, reason: "foreground_changed")
            return false
        }
        if let activity = a.hardwareInput.change() {
            interrupt(a, reason: "user_input_detected", activity: activity)
            return false
        }
        guard monotonic() < a.deadline else {
            interrupt(a, reason: "bounded_wait_expired")
            return false
        }
        return true
    }

    func tick(_ a: Attempt) {
        if let start = a.waitingSince {
            a.timing.scheduledWaitMS += (monotonic() - start) * 1000
            a.waitingSince = nil
        }
        guard canContinue(a) else { return }
        let entering = a.progress.sent < 6
        if entering, a.needsRevalidation {
            guard originalRequestIsUnique(a) else { interrupt(a, reason: "request_changed"); return }
            a.needsRevalidation = false
        }
        // Overlap the independent system check with AX IPC. Never authorize
        // from the notification itself, nor carry a result into a later tick.
        let preflight = a.progress.reservePreflight(at: monotonic())
            ? PostAccessCheck(on: postAccessQueue) { CGPreflightPostEventAccess() } : nil
        guard a.target.isCurrent else { interrupt(a, reason: "target_closed"); return }
        if entering, !a.source.isCurrent { interrupt(a, reason: "source_changed"); return }

        // Timestamp the actual readback before walking the connected-state UI.
        // A disappearing form can still provide positive evidence in this tick.
        var action = a.readProgress()
        if a.progress.sent == 6, checkConnection(a, trigger: .timer) { return }
        if case .retry = action {
            // A delayed original can arrive during the scan. Read the form again
            // and act on that newer snapshot, never the stale retry decision.
            guard originalRequestIsUnique(a), a.source.isCurrent, a.target.isCurrent else {
                interrupt(a, reason: "request_changed")
                return
            }
            guard canContinue(a) else { return }
            a.needsRevalidation = false
            action = a.readProgress()
        }
        switch action {
        case .send(let index):
            postDigit(at: index, for: a, preflight: preflight)
        case .retry(let index):
            postDigit(at: index, for: a, preflight: nil)
        case .wait:
            later(a, milliseconds: a.progress.pollDelayMS(at: monotonic()))
        case .awaitConnection:
            a.confirmation.arm(acknowledged: a.progress.acknowledged, now: monotonic())
            later(a, milliseconds: ConfirmationSchedule.pollMS)
            scheduleExtraCheck(a)
        case .stop(let reason):
            interrupt(a, reason: reason)
        }
    }

    private func allowedToPost(_ a: Attempt, preflight: PostAccessCheck?) -> Bool {
        let start = monotonic()
        defer { a.timing.permissionWaitMS += (monotonic() - start) * 1000 }
        guard start < a.deadline else { return false }
        guard let preflight else { return CGPreflightPostEventAccess() }
        switch preflight.result(until: .now() + (a.deadline - start)) {
        case .allowed: return true
        case .denied, .timedOut: return false
        case .expired: return CGPreflightPostEventAccess()
        }
    }

    private func postDigit(at index: Int, for a: Attempt, preflight: PostAccessCheck?) {
        let keyCodes: [CGKeyCode] = [29,18,19,20,21,23,22,26,28,25]
        let digit = a.source.pin.utf8.dropFirst(index).first
        guard let digit, (48...57).contains(digit), a.target.fields.indices.contains(index) else {
            interrupt(a, reason: "unexpected_input_or_focus")
            return
        }
        let keyCode = keyCodes[Int(digit - 48)]
        guard let down = CGEvent(keyboardEventSource: keySource, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: keySource, virtualKey: keyCode, keyDown: false) else {
            interrupt(a, reason: "event_creation_failed")
            return
        }
        var unit = UInt16(digit)
        for event in [down, up] {
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
            event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
            event.setIntegerValueField(.eventSourceUserData, value: 0x50414952)
        }
        // Always read the exact destination again after the permission result.
        guard allowedToPost(a, preflight: preflight) else {
            interrupt(a, reason: monotonic() >= a.deadline ? "bounded_wait_expired" : "permission_or_process_changed")
            return
        }
        let focus = a.target.focus
        let value = AX.value(a.target.fields[index], kAXValueAttribute) as? String
        guard canContinue(a) else { return }
        guard a.progress.canPost(index: index, focus: focus, value: value, now: monotonic()) else {
            if index < a.progress.sent, focus != .elsewhere || a.progress.sent == 6 {
                // Focus or value can still catch up after a proposed replay.
                later(a, milliseconds: 5)
            } else { interrupt(a, reason: "unexpected_input_or_focus") }
            return
        }
        let modifiers = CGEventSource.flagsState(.combinedSessionState)
        guard modifiers.intersection([.maskCommand,.maskControl,.maskAlternate,.maskShift]).isEmpty else {
            interrupt(a, reason: "modifier_key_held")
            return
        }
        down.postToPid(a.target.process.app.processIdentifier)
        up.postToPid(a.target.process.app.processIdentifier)
        let now = monotonic()
        a.progress.didPost(at: now)
        a.timing.readyToLastPostMS = (now - a.readyAt) * 1000
        later(a, milliseconds: a.progress.postDelayMS, afterPost: true)
    }

    func focusChanged(_ a: Attempt) {
        guard active === a, a.readback.takeFocus() else { return }
        a.readbackTimer = nil
        a.timing.focusWakeups += 1
        tick(a)
    }

    private func later(_ a: Attempt, milliseconds: Int, afterPost: Bool = false) {
        let now = monotonic()
        let fastDelay = a.progress.reserveFastRead(at: now)
        let ticket = !afterPost && fastDelay != nil
            ? a.readback.rearm()
            : a.readback.arm(acceptFocus: afterPost && a.progress.sent < 6)
        if a.inputAt == nil, !a.progress.awaitingConnection { a.waitingSince = now }
        // The ordinary timer, precise timer and focus change compete for the
        // same read. A late callback must never cancel a newer digit's timer.
        let readOnce: @Sendable () -> Void = { [weak self, weak a] in
            guard let self, let a, self.active === a, a.readback.takeTimer(ticket) else { return }
            a.readbackTimer = nil
            self.tick(a)
        }
        work.asyncAfter(deadline: .now() + .milliseconds(milliseconds),
                        qos: .userInitiated, flags: .enforceQoS, execute: readOnce)
        if let fastDelay {
            a.readbackTimer = ReadTimer(queue: work, handler: readOnce)
            a.readbackTimer?.arm(afterMS: fastDelay)
        }
    }

    private func scheduleExtraCheck(_ a: Attempt) {
        guard a.confirmation.shouldSupplement(at: monotonic()) else {
            a.confirmationTimer = nil
            return
        }
        if a.confirmationTimer == nil {
            a.confirmationTimer = ReadTimer(queue: work) { [weak self, weak a] in
                guard let self, let a else { return }
                self.extraConfirmationCheck(a)
            }
        }
        a.confirmationTimer?.arm(afterMS: ConfirmationSchedule.pollMS)
    }

    /// No key events, no retry decisions, no change to the regular timer.
    private func extraConfirmationCheck(_ a: Attempt) {
        guard active === a, a.progress.awaitingConnection, a.progress.acknowledged == 6,
              a.confirmation.canReadNow(at: monotonic()), canContinue(a), a.target.isCurrent else { return }
        if !checkConnection(a, trigger: .precise) { scheduleExtraCheck(a) }
    }

    /// Regular and extra reads must pass the exact same positive evidence test.
    /// Returns true when the attempt is finished, including a late interruption.
    private func checkConnection(_ a: Attempt, trigger: ConfirmationSchedule.Trigger) -> Bool {
        let start = monotonic()
        let matched = pairedEvidence(a.target)
        let end = monotonic()
        if matched, !canContinue(a) { return true }
        a.confirmation.record(trigger, start: start, end: end, matched: matched)
        guard matched else { return false }
        if a.inputAt == nil { a.inputAt = monotonic() }
        finish(a, "confirmed", reason: nil)
        dismissSource(a)
        return true
    }

    // Only known official connected-state labels qualify. A missing form alone never does.
    private static let pairedLabels: Set<String> = [
        "你的密码已与 iCloud 钥匙串同步", "选取并使用已保存的密码：", "正在载入密码…",
        "Your passwords are synced with iCloud Keychain", "Choose a saved password to use:", "Loading passwords…"
    ]

    private func pairedEvidence(_ target: Popup) -> Bool {
        // Reject the entire result, even if a label preceded the first field.
        let labels = AX.walk(target.document, limit: 75, depth: 10,
                             rejectRole: { $0 == kAXTextFieldRole || $0.isEmpty }) { _, role in
            role == kAXStaticTextRole
        }
        return labels.contains { node in
            Self.pairedLabels.contains(AX.string(node, kAXValueAttribute))
                || Self.pairedLabels.contains(AX.string(node, kAXTitleAttribute))
        }
    }

    private func dismissSource(_ a: Attempt) {
        guard state.accessibilityAuthorized, state.inputAuthorized else { return }
        let done = AX.walk(a.source.window, limit: 30, depth: 5) { node, role in
            role == kAXButtonRole && ["完成", "Done"].contains(AX.string(node, kAXTitleAttribute))
        }
        guard done.count == 1, a.source.isCurrent, a.target.isCurrent, a.hardwareInput.change() == nil,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == a.target.process.app.processIdentifier,
              monotonic() < a.deadline else { return }
        AXUIElementPerformAction(done[0], kAXPressAction as CFString)
    }

    func interrupt(_ a: Attempt, reason: String, activity: AttemptRecord.Activity? = nil) {
        finish(a, a.progress.sent == 6 ? "submitted_unconfirmed" : "aborted", reason: reason, activity: activity)
    }

    private func finish(_ a: Attempt, _ outcome: String, reason: String?, activity: AttemptRecord.Activity? = nil) {
        guard active === a else { return }
        let now = monotonic()
        let record = AttemptRecord(id: a.id, outcome: outcome,
            readyToInputMS: a.inputAt.map { ($0-a.readyAt)*1000 },
            observedToInputMS: a.inputAt.map { ($0-a.observedAt)*1000 },
            observedToConfirmedMS: outcome == "confirmed" ? (now-a.observedAt)*1000 : nil,
            enteredDigits: a.progress.sent, reason: reason, acknowledgedDigits: a.progress.acknowledged,
            retryCount: a.progress.retries, inputActivity: activity, timing: a.timing,
            confirmation: a.confirmation.timing.checks > 0 ? a.confirmation.timing : nil)
        a.readbackTimer = nil
        a.confirmationTimer = nil
        handledWindows.append((a.source.process.app, a.source.window))
        active = nil
        state.accessibilityAuthorized = AXIsProcessTrusted()
        state.inputAuthorized = CGPreflightPostEventAccess()
        state.state = !state.accessibilityAuthorized ? "needs_accessibility_permission" : (state.inputAuthorized ? "ready" : "needs_input_permission")
        state.lastAttempt = record; state.attemptsCompleted += 1
        save()
        Config.logger.info("Pairing request ended: \(outcome, privacy:.public)")
        disk.async {
            do {
                let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
                var lines = (try? String(contentsOf:Config.attempts,encoding:.utf8))?.split(separator:"\n").map(String.init) ?? []
                lines.append(String(decoding:try encoder.encode(record),as:UTF8.self))
                let text = lines.suffix(200).joined(separator:"\n") + "\n"
                try Data(text.utf8).write(to:Config.attempts,options:.atomic)
                try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:Config.attempts.path)
            } catch { Config.logger.error("Attempt record write failed") }
        }
    }
}
