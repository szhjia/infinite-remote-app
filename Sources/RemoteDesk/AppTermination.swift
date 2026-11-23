import AppKit

@MainActor
final class AppTermination {
    enum DraftChoice {
        case save(String?), discard, cancel
    }

    private(set) var inProgress = false

    func begin(
        model: RemoteModel,
        displays: DisplayToggle = .shared,
        prepareRestart: (() -> Bool)? = nil,
        choose: @escaping @MainActor (Bool) -> DraftChoice = AppTermination.askAboutDraft,
        saveFailed: @escaping (String) -> Void,
        reply: @escaping (Bool) -> Void
    ) -> NSApplication.TerminateReply {
        guard !inProgress else { return .terminateLater }
        inProgress = true
        guard model.hasConfigurationChanges || prepareRestart != nil || displays.needsRestoreOnQuit else {
            return .terminateNow
        }
        Task { @MainActor in
            var approved = false
            defer {
                if !approved {
                    inProgress = false
                }
                reply(approved)
            }
            guard resolveDraft(model: model, choose: choose, saveFailed: saveFailed) else { return }
            if let prepareRestart, !prepareRestart() {
                return
            }
            if displays.needsRestoreOnQuit {
                await displays.restoreOnQuit()
            }
            approved = true
        }
        return .terminateLater
    }

    private func resolveDraft(model: RemoteModel, choose: (Bool) -> DraftChoice, saveFailed: (String) -> Void) -> Bool {
        guard model.hasConfigurationChanges else { return true }
        switch choose(model.needsProfileName) {
        case .cancel: return false
        case .discard: return true // Keep the draft until termination actually succeeds.
        case let .save(name):
            guard model.learning == nil, model.calibrationConflict == nil else {
                saveFailed(L10n.tr("请先完成或取消按键校准，再保存更改。"))
                return false
            }
            guard model.saveConfigurationChanges(as: name) else {
                saveFailed(model.storageError ?? model.error ?? L10n.tr("未能保存按键映射。"))
                return false
            }
            return true
        }
    }

    static func askAboutDraft(needsName: Bool) -> DraftChoice {
        let alert = NSAlert()
        alert.messageText = L10n.tr("退出前保存按键映射？")
        alert.informativeText = L10n.tr(needsName
            ? "为自定义配置命名以保存更改。"
            : "当前配置有未保存的更改。")
        alert.addButton(withTitle: L10n.tr("保存并退出"))
        alert.addButton(withTitle: L10n.tr("放弃更改并退出")).hasDestructiveAction = true
        alert.addButton(withTitle: L10n.tr("取消")).keyEquivalent = "\u{1B}"
        let nameField = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        if needsName {
            nameField.placeholderString = L10n.tr("配置名称")
            nameField.setAccessibilityLabel(L10n.tr("配置名称"))
            alert.accessoryView = nameField
            alert.window.initialFirstResponder = nameField
        }
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save(needsName ? nameField.stringValue : nil)
        case .alertSecondButtonReturn: return .discard
        default: return .cancel
        }
    }
}
