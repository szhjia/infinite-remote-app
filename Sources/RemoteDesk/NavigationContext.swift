import AppKit
import ApplicationServices
import RemoteCore

enum GenericNavigation {
    static let arrows = ["up", "down", "left", "right"]
    static let pageKeys: [String: KeyboardShortcut] = [
        "up": .init(keyCode: 116, modifiers: [], keyName: "Page Up"),
        "down": .init(keyCode: 121, modifiers: [], keyName: "Page Down"),
        "left": .init(keyCode: 115, modifiers: [], keyName: "Home"),
        "right": .init(keyCode: 119, modifiers: [], keyName: "End")
    ]

    static func action(_ slot: String) -> AgentAction? {
        let parts = slot.split(separator: "-", maxSplits: 1)
        guard let key = parts.first.map(String.init), let page = pageKeys[key] else {
            return slot == "ok" || slot == "back" ? AgentProfile.defaults.actions[slot] : nil
        }
        if parts.last == "double" {
            return .foregroundKey(page)
        }
        return AgentProfile.defaults.actions[key]
    }
}

@MainActor
enum TextInputFocus {
    enum Kind { case other, editable, protectedText }

    struct Result {
        var kind: Kind = .other
        var element: AXUIElement?
    }

    /// Web renderers can publish their focused leaf only after an assistive
    /// client reads the application role and requests the web accessibility tree.
    static func prepare(in app: AXUIElement) {
        AXUIElementSetMessagingTimeout(app, 0.1)
        var pid: pid_t = 0
        if AXUIElementGetPid(app, &pid) == .success,
           let running = NSRunningApplication(processIdentifier: pid),
           running.bundleIdentifier != BuiltinAppMapping.youkuBundleID,
           let frameworks = running.bundleURL?
               .appendingPathComponent("Contents/Frameworks/Electron Framework.framework"),
           FileManager.default.fileExists(atPath: frameworks.path) {
            // Electron's documented opt-in for third-party macOS assistive clients.
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        _ = Accessibility.string(app, kAXRoleAttribute)
        guard let window = Accessibility.element(app, kAXFocusedWindowAttribute) else { return }
        let deadline = ContinuousClock.now + .milliseconds(150)
        var nodes = [window]
        var index = 0
        while index < min(nodes.count, 80), ContinuousClock.now < deadline {
            let node = nodes[index]
            index += 1
            AXUIElementSetMessagingTimeout(node, 0.05)
            let children = Accessibility.children(node)
            if Accessibility.string(node, kAXRoleAttribute) == "AXWebArea" {
                return
            }
            nodes.append(contentsOf: children.prefix(12))
        }
    }

    static func inspect(_ app: AXUIElement) -> Result {
        guard var node = Accessibility.element(app, kAXFocusedUIElementAttribute) else { return Result() }
        // Only examine the focused leaf and its own ancestors. An unrelated search
        // box elsewhere in the window must never authorize dictation.
        for _ in 0 ..< 6 {
            AXUIElementSetMessagingTimeout(node, 0.1)
            let role = Accessibility.string(node, kAXRoleAttribute)
            if role == kAXSecureTextFieldSubrole || Accessibility
                .string(node, kAXSubroleAttribute) == kAXSecureTextFieldSubrole {
                return Result(kind: .protectedText, element: node)
            }
            if role == kAXWindowRole || role == kAXApplicationRole {
                break
            }
            let editable = Accessibility.value(node, "AXEditable") as? Bool
            let isField = [kAXTextFieldRole, kAXTextAreaRole, "AXSearchField", "AXComboBox"].contains(role)
            if editable == true || isField || isSettable(node, kAXSelectedTextAttribute) {
                let writable = editable ?? (isSettable(node, kAXValueAttribute) || isSettable(
                    node,
                    kAXSelectedTextAttribute
                ))
                let enabled = Accessibility.value(node, kAXEnabledAttribute) as? Bool != false
                return Result(kind: enabled && writable ? .editable : .protectedText, element: node)
            }
            guard let parent = Accessibility.element(node, kAXParentAttribute) else { break }
            node = parent
        }
        return Result()
    }

    private static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable
            .boolValue
    }
}

@MainActor
enum NativePlayer {
    static let bundleIDs: Set<String> = ["com.colliderli.iina", "com.apple.QuickTimePlayerX", "com.apple.TV"]

    static func hasPlaybackSurface(in window: AXUIElement, bundleID: String) -> Bool {
        guard Accessibility.string(window, kAXSubroleAttribute) != kAXDialogSubrole,
              !Accessibility.children(window).contains(where: { child in
                  Accessibility.string(child, kAXRoleAttribute) == kAXSheetRole
              }) else { return false }
        if bundleID != "com.apple.TV", let document = Accessibility.string(window, kAXDocumentAttribute),
           URL(string: document)?.isFileURL == true {
            return true
        }
        // Prefer a movie view or a transport control over titles of shows and
        // "Play" buttons on individual recommendations in a library.
        var nodes = [window]
        var index = 0
        while index < min(64, nodes.count) {
            let node = nodes[index]
            index += 1
            let role = Accessibility.string(node, kAXRoleAttribute)
            if role == "AXVideo" {
                return true
            }
            if role == kAXButtonRole, let id = Accessibility.string(node, kAXIdentifierAttribute),
               ["playPauseButton", "PlayPauseButton", "playbackPlayPauseButton"].contains(id) {
                return true
            }
            if ["AXWebArea", "AXList", "AXTable", "AXGrid", "AXCollection", "AXScrollArea"].contains(role) {
                continue
            }
            nodes.append(contentsOf: Accessibility.children(node).prefix(12))
        }
        return false
    }
}
