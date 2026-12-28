import AppKit
import ApplicationServices
import Security
import PairingCore

enum AX {
    /// The default applies only to this client process. Setting it on an app
    /// element alone does not bound calls to its windows, fields or documents.
    static func configureTimeout() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.15)
    }

    static func value(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
        return v
    }
    static func string(_ e: AXUIElement, _ name: String) -> String {
        guard let v = value(e, name) else { return "" }
        if let s = v as? String { return s }
        if CFGetTypeID(v) == CFURLGetTypeID() { return (v as! URL).absoluteString }
        return ""
    }
    static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = value(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func elements(_ e: AXUIElement, _ name: String) -> [AXUIElement]? {
        guard let a = value(e, name) as? [AnyObject],
              a.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { return nil }
        return a.map { $0 as! AXUIElement }
    }
    static func children(_ e: AXUIElement, _ name: String = kAXChildrenAttribute) -> [AXUIElement] {
        elements(e, name) ?? []
    }
    static func role(_ e: AXUIElement) -> String { string(e, kAXRoleAttribute) }
    static func same(_ a: AXUIElement?, _ b: AXUIElement?) -> Bool {
        guard let a, let b else { return false }; return CFEqual(a, b)
    }
    /// Bounded traversal, scoped to a known window/document. Never traverses unrelated HTML documents.
    static func walk(_ root: AXUIElement, limit: Int = 100, depth: Int = 12, skipWeb: Bool = false,
                     rejectRole: ((String) -> Bool)? = nil,
                     _ visit: (AXUIElement, String) -> Bool) -> [AXUIElement] {
        var stack: [(AXUIElement, Int)] = [(root, 0)], result: [AXUIElement] = []; var seen = 0
        while let (e,d) = stack.popLast(), seen < limit {
            seen += 1
            let nodeRole = role(e)
            if rejectRole?(nodeRole) == true { return [] }
            if visit(e, nodeRole) { result.append(e); continue }
            if d >= depth || (skipWeb && (nodeRole.isEmpty || nodeRole == "AXWebArea")) { continue }
            for c in children(e).reversed() { stack.append((c,d+1)) }
        }
        return result
    }
}

struct TrustedProcess {
    let app: NSRunningApplication
    let ax: AXUIElement
    let kind: String
    static func create(_ app: NSRunningApplication) -> TrustedProcess? {
        let kind: String, requirement: String
        switch app.bundleIdentifier {
        case "com.google.Chrome":
            kind = "chrome"
            requirement = "anchor apple generic and identifier \"com.google.Chrome\" and certificate leaf[subject.OU] = \"EQHXZ8M8AV\""
        case "com.apple.PasswordManagerBrowserExtensionHelper":
            kind = "helper"
            requirement = "anchor apple and identifier \"com.apple.PasswordManagerBrowserExtensionHelper\""
        default: return nil
        }
        var code: SecCode?, req: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: app.processIdentifier] as CFDictionary, [], &code) == errSecSuccess,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess,
              let code, let req, SecCodeCheckValidity(code, [], req) == errSecSuccess else { return nil }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        // Chrome enables native accessibility when an assistive client reads its
        // application role. Registering notifications alone does not do this.
        // Repeat for every new process; never depend on an inspector/VoiceOver.
        guard AX.role(ax) == kAXApplicationRole else { return nil }
        return TrustedProcess(app: app, ax: ax, kind: kind)
    }
}

struct PinWindow {
    let process: TrustedProcess
    let window: AXUIElement
    let text: AXUIElement
    let attribute: String
    let pin: String

    var isCurrent: Bool {
        guard AX.children(process.ax, kAXWindowsAttribute).contains(where: { AX.same($0, window) }) else { return false }
        return PairingRules.pin(from: AX.string(text, attribute)) == pin
    }
}
struct Popup {
    let process: TrustedProcess
    let window: AXUIElement
    let document: AXUIElement
    let fields: [AXUIElement]

    var hasSixDistinctFields: Bool {
        fields.count == 6 && fields.indices.allSatisfy { index in
            !fields[..<index].contains { AX.same($0, fields[index]) }
        }
    }

    func values(for progress: InputProgress = InputProgress()) -> [String]? {
        guard fields.count == 6 else { return nil }
        return progress.readFields { AX.value(fields[$0], kAXValueAttribute) as? String }
    }

    var focus: InputProgress.Focus {
        guard let element = Discovery.focused(process) else { return .unavailable }
        guard let index = fields.firstIndex(where: { AX.same($0, element) }) else { return .elsewhere }
        return .field(index)
    }

    var isCurrent: Bool {
        PairingRules.isPopupURL(AX.string(document, kAXURLAttribute))
            && AX.children(process.ax, kAXWindowsAttribute).contains { AX.same($0, window) }
    }

    func matches(_ other: Popup) -> Bool {
        process.app == other.process.app && AX.same(window, other.window) && AX.same(document, other.document)
            && fields.count == 6 && fields.elementsEqual(other.fields, by: AX.same)
    }
}

enum Discovery {
    static func pinWindows(_ helper: TrustedProcess, windows: [AXUIElement]) -> [PinWindow] {
        windows.compactMap { window in
            let nodes = AX.walk(window, limit: 60, depth: 7) { _, role in role == kAXStaticTextRole }
            var text = ""
            var candidate: PinWindow?
            for node in nodes {
                let value = AX.string(node, kAXValueAttribute)
                let title = AX.string(node, kAXTitleAttribute)
                text += value + " " + title + " "
                let first = PairingRules.pin(from: value), second = PairingRules.pin(from: title)
                guard let pin = first ?? second else { continue }
                guard candidate == nil, second == nil || second == pin else { return nil }
                candidate = PinWindow(process: helper, window: window, text: node,
                                      attribute: first != nil ? kAXValueAttribute : kAXTitleAttribute, pin: pin)
            }
            // Chrome-specific source text: do not accept an Edge/Firefox pairing request.
            guard text.contains("Chrome"), text.contains("验证码") || text.lowercased().contains("code") else { return nil }
            return candidate
        }
    }
    static func popups(_ chrome: TrustedProcess, windows: [AXUIElement]) -> [Popup] {
        var result: [Popup] = []
        for window in windows {
            let docs = AX.walk(window, limit: 160, skipWeb: true) { node, role in
                role == "AXWebArea" && PairingRules.isPopupURL(AX.string(node,kAXURLAttribute))
            }
            for doc in docs {
                // Chrome exposes the same popup below both its owner window and a floating window.
                // Dedupe by AX identity, never by URL alone (different requests can share the URL).
                if result.contains(where: { AX.same($0.document,doc) }) { continue }
                let fields = AX.walk(doc, limit: 70, depth: 10) { _, role in role == kAXTextFieldRole }
                let owner = AX.element(doc,kAXWindowAttribute) ?? window
                result.append(Popup(process: chrome, window: owner, document: doc, fields: fields))
            }
        }
        return result
    }
    static func focused(_ chrome: TrustedProcess) -> AXUIElement? { AX.element(chrome.ax,kAXFocusedUIElementAttribute) }
}
