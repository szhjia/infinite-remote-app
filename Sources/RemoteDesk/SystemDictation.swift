import AppKit
import ApplicationServices
import Carbon

@MainActor
enum SystemDictation {
    static let setupInstructions = "在系统设置的「键盘」中开启听写。将光标放进输入框，再按一下遥控器语音键。"
    static let remoteMicrophoneInstructions = "在系统「键盘」设置中开启听写，并将麦克风来源设为 BlackHole 2ch。在输入框里按住遥控器语音键说话。"

    enum Failure: LocalizedError {
        case permission, textInputRequired, unavailable, focusChanged, requestUnconfirmed, inactiveService

        var errorDescription: String? {
            switch self {
            case .inactiveService: L10n.tr("当前应用显示正在听写，但系统听写服务尚未启动。请在输入框使用一次系统听写快捷键。")
            case .permission: L10n.tr("此动作需要「辅助功能」权限。")
            case .textInputRequired: L10n.tr("请将光标放进可编辑的文本框，再按语音键。")
            case .unavailable: L10n.tr("当前无法启动系统听写。请确认听写已开启。若此应用没有「开始听写」菜单，可使用快捷键兼容模式。")
            case .focusChanged: L10n.tr("输入焦点已变化，已取消听写。")
            case .requestUnconfirmed: L10n.tr("无法确认系统听写已开始。请检查当前应用的「编辑」菜单。")
            }
        }
    }

    enum Outcome {
        case requested, alreadyActive
    }

    enum MenuCommand {
        case start, stop

        init?(identifier: String?, localizedTitle: String?) {
            switch identifier {
            case "startDictation:": self = .start
            case "stopDictation:": self = .stop
            case nil, "":
                switch localizedTitle?.trimmingCharacters(in: .init(charactersIn: ".…⋯ ")) {
                case "Start Dictation", "开始听写", "開始聽寫": self = .start
                case "Stop Dictation", "停止听写", "停止聽寫": self = .stop
                default: return nil
                }
            default: return nil
            }
        }
    }

    static func start(in context: ForegroundContext) throws -> Outcome {
        guard AXIsProcessTrusted() else { throw Failure.permission }
        let app = AXUIElementCreateApplication(context.pid)
        limitTimeout(app)
        let initial = TextInputFocus.inspect(app)
        guard initial.kind == .editable, let focus = initial.element else {
            throw Failure.textInputRequired
        }
        guard let (command, item) = dictationItem(in: app),
              Accessibility.canPress(item) else { throw Failure.unavailable }
        let serviceRunning = !NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.inputmethod.ironwood").isEmpty
        let shortcut = serviceRunning ? nil : registeredDictationShortcut()
        let verified = TextInputFocus.inspect(app)
        guard context.matches(ForegroundContext.currentWindow()),
              verified.kind == .editable, let currentFocus = verified.element,
              CFEqual(focus, currentFocus),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == context.pid else {
            throw Failure.focusChanged
        }
        if let shortcut {
            // A closed Edit menu can keep stopDictation: even after the input method exits.
            // Use the registered system trigger once, before sending any menu action.
            guard CGPreflightPostEventAccess() else { throw Failure.permission }
            try AgentRunner.post(keyCode: shortcut.keyCode, flags: shortcut.flags, pid: nil)
            return .requested
        }
        if command == .stop {
            guard serviceRunning else { throw Failure.inactiveService }
            return .alreadyActive
        }
        // An AX timeout can mean the app is already handling the request. Do not retry or send a shortcut.
        guard Accessibility.press(item) else { throw Failure.requestUnconfirmed }
        return .requested
    }

    struct DictationShortcut {
        let keyCode: UInt16
        let flags: CGEventFlags

        init?(preference: [String: Any]?, registrations: [[String: Any]]) {
            guard let key = preference?["virtualKey"] as? Int, (0 ..< 128).contains(key),
                  let flags = preference?["modifiers"] as? UInt64 else { return nil }
            let modifiers = CGEventFlags(rawValue: flags)
            let supported: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
            guard !modifiers.isDisjoint(with: [.maskCommand, .maskAlternate, .maskControl]),
                  supported.isSuperset(of: modifiers) else { return nil }
            var carbon = 0
            if modifiers.contains(.maskCommand) {
                carbon |= cmdKey
            }
            if modifiers.contains(.maskAlternate) {
                carbon |= optionKey
            }
            if modifiers.contains(.maskControl) {
                carbon |= controlKey
            }
            if modifiers.contains(.maskShift) {
                carbon |= shiftKey
            }
            guard registrations.contains(where: {
                $0[kHISymbolicHotKeyEnabled as String] as? Bool == true
                    && $0[kHISymbolicHotKeyCode as String] as? Int == key
                    && $0[kHISymbolicHotKeyModifiers as String] as? Int == carbon
            }) else { return nil }
            keyCode = UInt16(key)
            self.flags = modifiers
        }
    }

    private static func registeredDictationShortcut() -> DictationShortcut? {
        guard CFPreferencesCopyAppValue(
                  "Dictation Enabled" as CFString,
                  "com.apple.assistant.support" as CFString
              ) as? Bool == true,
              let preference = CFPreferencesCopyAppValue(
                  "CustomizedDictationHotKey" as CFString,
                  "com.apple.speech.recognition.AppleSpeechRecognition.prefs" as CFString
              ) as? [String: Any] else { return nil }
        var items: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&items) == noErr,
              let list = items?.takeRetainedValue() as? [[String: Any]] else { return nil }
        return DictationShortcut(preference: preference, registrations: list)
    }

    static func openKeyboardSettings() {
        let workspace = NSWorkspace.shared
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"),
           workspace.open(url) {
            return
        }
        if let settings = workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            workspace.open(settings)
        }
    }

    static func dictationItem(in app: AXUIElement) -> (MenuCommand, AXUIElement)? {
        guard let bar = Accessibility.element(app, kAXMenuBarAttribute) else { return nil }
        limitTimeout(bar)
        let deadline = ContinuousClock.now + .milliseconds(300)
        let menus = Accessibility.children(bar)
        var editMenu: AXUIElement?
        for menu in menus {
            guard ContinuousClock.now < deadline else { return nil }
            limitTimeout(menu)
            if ["Edit", "编辑", "編輯"].contains(Accessibility.string(menu, kAXTitleAttribute) ?? "") {
                editMenu = menu
                break
            }
        }

        // Prefer the AppKit identifier observed in TextEdit and Chromium. Older apps can
        // expose only the localized title, so allow an exact, unique match inside Edit.
        return dictationItem(in: editMenu.map { [$0] } ?? menus, allowLocalizedTitles: editMenu != nil, until: deadline)
    }

    private static func dictationItem(
        in roots: [AXUIElement],
        allowLocalizedTitles: Bool,
        until deadline: ContinuousClock.Instant
    ) -> (MenuCommand, AXUIElement)? {
        var titleMatches: [(MenuCommand, AXUIElement)] = []
        for root in roots {
            guard ContinuousClock.now < deadline else { return nil }
            for menu in Accessibility.children(root) {
                limitTimeout(menu)
                for item in Accessibility.children(menu).reversed() {
                    guard ContinuousClock.now < deadline else { return nil }
                    limitTimeout(item)
                    let identifier = Accessibility.string(item, kAXIdentifierAttribute)
                    if let command = MenuCommand(identifier: identifier, localizedTitle: nil),
                       Accessibility.string(item, kAXRoleAttribute) == kAXMenuItemRole {
                        return (command, item)
                    }
                    guard allowLocalizedTitles, identifier?.isEmpty != false,
                          let command = MenuCommand(
                              identifier: identifier,
                              localizedTitle: Accessibility.string(item, kAXTitleAttribute)
                          ),
                          Accessibility.string(item, kAXRoleAttribute) == kAXMenuItemRole else { continue }
                    titleMatches.append((command, item))
                }
            }
        }
        return titleMatches.count == 1 ? titleMatches[0] : nil
    }

    private static func limitTimeout(_ element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, 0.1)
    }
}
