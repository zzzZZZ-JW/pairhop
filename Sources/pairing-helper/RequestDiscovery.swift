import AppKit
import ApplicationServices
import PairingCore

extension PairingService {
    func readPopups() -> [Popup]? {
        var result: [Popup] = []
        for chrome in processes("chrome") {
            guard let windows = AX.elements(chrome.ax, kAXWindowsAttribute) else { return nil }
            result += Discovery.popups(chrome, windows: windows)
        }
        return result
    }

    func readSources() -> [PinWindow]? {
        // A temporarily unreadable code does not mean a handled window closed.
        handledWindows.removeAll { $0.app.isTerminated }
        var result: [PinWindow] = []
        for helper in processes("helper") {
            guard let windows = AX.elements(helper.ax, kAXWindowsAttribute) else { return nil }
            handledWindows.removeAll { handled in
                handled.app == helper.app && !windows.contains { AX.same($0, handled.window) }
            }
            result += Discovery.pinWindows(helper, windows: windows)
        }
        return result
    }

    /// Re-discover on a topology change or a proposed replay. A different window
    /// showing identical text, or a rebuilt form at the same URL, is not ours.
    func originalRequestIsUnique(_ a: Attempt) -> Bool {
        let start = monotonic()
        defer { a.timing.revalidationMS += (monotonic() - start) * 1000 }
        guard refreshProcesses(),
              let sources = readSources(), sources.count == 1, let source = sources.first,
              source.process.app == a.source.process.app, AX.same(source.window, a.source.window),
              AX.same(source.text, a.source.text), source.attribute == a.source.attribute, source.pin == a.source.pin,
              let targets = readPopups(), targets.count == 1, let target = targets.first else { return false }
        return a.target.matches(target)
    }

    private func skip(_ source: PinWindow, reason: String) {
        handledWindows.append((source.process.app, source.window))
        pendingSince = nil
        state.lastSkipReason = reason
        save()
    }

    func inspect() {
        guard automatic, active == nil, !stopped, !suspended,
              state.accessibilityAuthorized, state.inputAuthorized else { return }
        let now = monotonic()
        guard let targets = readPopups() else {
            if pendingSince != nil { waitForForm(since: now) }
            return
        }
        let hasForm = targets.contains { $0.fields.count == 6 }
        // Native messaging can replace Apple's helper without a Chrome PID change.
        // Keep the v0.1.2 reconciliation on every official-form discovery retry.
        if hasForm && !refreshProcesses() {
            waitForForm(since: now)
            return
        }
        guard let sources = readSources() else {
            if hasForm || pendingSince != nil { waitForForm(since: now) }
            return
        }
        state.sourceWindows = sources.count
        state.targetWindows = targets.count
        state.targetFieldCounts = targets.map { $0.fields.count }
        state.lastInspection = "sources=\(sources.count) targets=\(targets.count) helperProcesses=\(state.helperProcesses)"
        guard sources.count == 1, let source = sources.first else {
            if sources.isEmpty && ((targets.count == 1 && hasForm) || pendingSince != nil) {
                waitForForm(since: now)
            } else { pendingSince = nil }
            return
        }
        guard !handledWindows.contains(where: { $0.app == source.process.app && AX.same($0.window, source.window) }) else {
            pendingSince = nil
            return
        }
        guard targets.count <= 1 else { skip(source, reason: "ambiguous_target"); return }
        guard let target = targets.first, target.hasSixDistinctFields else {
            waitForForm(since: now, source: source, reason: "target_not_ready")
            return
        }
        let input = pendingInput ?? HardwareInput()
        pendingInput = input
        guard let values = target.values() else {
            waitForForm(since: now, source: source, reason: "target_unreadable")
            return
        }
        guard values.allSatisfy(\.isEmpty), !target.process.app.isTerminated, !source.process.app.isTerminated else {
            skip(source, reason: "nonempty_or_terminated")
            return
        }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard front == target.process.app.processIdentifier || front == source.process.app.processIdentifier else {
            skip(source, reason: "user_focus_changed")
            return
        }
        guard input.change() == nil else { skip(source, reason: "user_input_detected"); return }
        guard front == target.process.app.processIdentifier, target.focus == .field(0) else {
            // Wait for Chrome to settle on field one. Never force focus or start in the middle.
            waitForForm(since: now, source: source, reason: "focus_not_ready")
            return
        }
        let attempt = Attempt(source: source, target: target, observedAt: pendingSince ?? now, hardwareInput: input)
        pendingSince = nil
        active = attempt
        state.lastSkipReason = nil
        state.state = "pairing"
        Config.logger.info("Pairing request started")
        tick(attempt)
    }

    private func waitForForm(since now: Double, source: PinWindow? = nil, reason: String = "form_not_ready") {
        if pendingSince == nil { pendingSince = now }
        guard monotonic() - (pendingSince ?? now) < 1.5 else {
            if let source { skip(source, reason: reason) }
            else { pendingSince = nil }
            return
        }
        guard !queued else { return }
        queued = true
        work.asyncAfter(deadline: .now() + .milliseconds(20), qos: .userInitiated, flags: .enforceQoS) {
            self.queued = false
            self.inspect()
        }
    }
}
