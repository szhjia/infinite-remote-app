import RemoteCore
import SwiftUI

extension KeyMappingEditor {
    @ViewBuilder
    func mappingControl(_ key: RemoteKey, slot: String, gesture: String) -> some View {
        if model.isGlobalSlot(slot) {
            if slot == key.id, let action = model.editableActions[slot] {
                HStack(spacing: iconSpacing) {
                    mappingIcon(action.mappingSymbol)
                    Text(compactActionLabel(action)).lineLimit(1)
                    Text(L10n.tr("全局")).font(.caption2).foregroundStyle(.secondary)
                }
                .font(mappingFont)
                .padding(.leading, actionLeadingInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.format("%@%@的功能", key.name, gesture))
                .accessibilityValue(L10n.format("%@ · 全局动作不可编辑", actionLabel(action)))
            } else {
                unavailableGestureCell(L10n.format("%@ · %@ · 全局动作不可编辑", key.name, gesture))
            }
        } else {
            editableMappingControl(key, slot: slot, gesture: gesture)
        }
    }

    @ViewBuilder
    func editableMappingControl(_ key: RemoteKey, slot: String, gesture: String?) -> some View {
        let isVoiceSlot = slot == "voice"
        let voiceFallback = isVoiceSlot ? model.editableVoiceFallback : nil
        let effectiveAction = isVoiceSlot ? model.editableVoiceAction : model.editableActions[slot]
        let missing = unavailableChatGPTVoice(effectiveAction)
        let label = missing ? L10n.tr("未安装") : effectiveAction.map(compactActionLabel) ?? L10n.tr("无操作")
        let fullLabel = effectiveAction.map(actionLabel) ?? L10n.tr("无操作")
        let accessibilityLabel = gesture.map { L10n.format("%@%@的功能", key.name, $0) }
            ?? L10n.format("%@键功能", key.name)
        let nativeNote = slot == key.id || model.capturesKeyboard ? "" : L10n.tr("。macOS 仍可能响应实体键的原生操作。")
        Menu {
            if let voiceFallback {
                Toggle(isOn: Binding(
                    get: { model.editableVoiceDefaultSelected },
                    set: { _ in
                        onLocateKey(key.id)
                        model.useDefaultVoice()
                        shortcutPicker = nil
                    }
                )) {
                    Label(L10n.tr("使用默认语音"), systemImage: voiceFallback.mappingSymbol)
                }
            } else {
                actionItem(nil, for: key, slot: slot)
            }
            if isVoiceSlot {
                let hasGestureBindings = model.editableActions[key.doubleSlot] != nil || model
                    .editableActions[key.holdSlot] != nil
                Section(L10n.tr("语音入口")) {
                    if model.editingApp.bundleID == AppTarget.chatGPT.bundleID, !chatGPTIsMissing {
                        actionItem(.chatGPTDraft, for: key, slot: slot)
                    }
                    actionItem(.systemDictation, for: key, slot: slot).disabled(hasGestureBindings)
                    if hasGestureBindings {
                        Text(L10n.tr("清除语音键的双击和长按动作后可使用系统听写。"))
                    }
                }
                Section(L10n.tr("默认语音")) {
                    Toggle(L10n.tr("默认使用 macOS 听写"), isOn: Binding(
                        get: { model.defaultVoice == .systemDictation },
                        set: { model.setDefaultVoice($0 ? .systemDictation : nil) }
                    ))
                    Button(L10n.tr("关闭默认语音")) { model.setDefaultVoice(nil) }
                        .disabled(model.defaultVoice == nil)
                }
                Menu(L10n.tr(MacDictationSetup.compatibilityTitle)) {
                    Button(L10n.tr("此应用的听写快捷键…")) { onCommand(.recordShortcut(slot: slot, provider: .macOS)) }
                        .disabled(hasGestureBindings)
                    Button(L10n.tr("默认听写快捷键…")) {
                        onCommand(.recordShortcut(slot: nil, provider: .macOS))
                    }
                }
            } else {
                standardMappingOptions(for: key, slot: slot)
            }
        } label: {
            Label {
                Text(label)
            } icon: {
                mappingIcon(effectiveAction?.mappingSymbol ?? "minus.circle")
            }
            .lineLimit(1)
            .font(mappingFont)
            .foregroundStyle(effectiveAction == nil || missing ? .secondary : .primary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuStyle(.borderlessButton)
        .disabled(model.editingCodexPreset)
        .focused($mappingFocus, equals: .action(slot))
        .menuIndicator(.visible)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(missing ? "\(fullLabel) · \(label)" : fullLabel)
        .accessibilityIdentifier("workspace.mapping.\(slot)")
        .help((missing ? label : effectiveAction?.detail ?? label) + nativeNote)
    }

    @ViewBuilder
    private func standardMappingOptions(for key: RemoteKey, slot: String) -> some View {
        Section(L10n.tr("应用快捷键")) {
            Button(L10n.tr("录入应用快捷键…")) { onCommand(.recordShortcut(slot: slot, provider: nil)) }
            if model.editingApp.bundleID == AppTarget.chatGPT.bundleID {
                actionItem(.shortcut(AgentProfile.newChat), for: key, slot: slot)
                actionItem(.shortcut(AgentProfile.sendDraft), for: key, slot: slot)
                actionItem(.shortcut(AgentProfile.stop), for: key, slot: slot)
            }
        }
        if model.editingApp.bundleID == AppTarget.finder.bundleID {
            Section(L10n.tr("访达导航")) {
                ForEach(FinderCommand.allCases, id: \.self) { command in
                    actionItem(.finder(command), for: key, slot: slot)
                }
            }
        }
        Section("macOS") {
            ForEach(
                [
                    AgentAction.toggleDisplays,
                    .displaySleep,
                    .lockScreen,
                    .appSwitcher,
                    .showDesktop,
                    .volumeUp,
                    .volumeDown,
                    .mediaPlayPause,
                    .appleMenu,
                    .mediaChooser
                ],
                id: \.title
            ) { option in
                actionItem(option, for: key, slot: slot)
            }
            Button {
                onLocateKey(key.id)
                refreshHotKeys(for: slot)
            } label: {
                Label(L10n.tr("选择系统快捷键…"), systemImage: "command")
            }
        }
        Section(L10n.tr("键盘按键")) {
            ForEach(["up", "down", "left", "right", "ok", "back"], id: \.self) { id in
                if let action = AgentProfile.defaults.actions[id] {
                    actionItem(action, for: key, slot: slot)
                }
            }
        }
    }

    private func actionItem(
        _ action: AgentAction?,
        for key: RemoteKey,
        slot: String
    ) -> some View {
        Toggle(isOn: Binding(
            get: { action == model.editableActions[slot] },
            set: { _ in choose(action, for: key, slot: slot) }
        )) {
            Label(
                action.map(actionLabel) ?? L10n.tr("无操作"),
                systemImage: action?.mappingSymbol ?? "minus.circle"
            )
        }
    }

    func choose(_ action: AgentAction?, for key: RemoteKey, slot: String) {
        onLocateKey(key.id)
        model.setAction(action, for: slot)
        shortcutPicker = nil
    }

    private func compactActionLabel(_ action: AgentAction) -> String {
        switch action {
        case .toggleDisplays: L10n.tr("切换显示器")
        case .mediaChooser: L10n.tr("媒体选择器")
        default: actionLabel(action)
        }
    }

    private func actionLabel(_ action: AgentAction) -> String {
        switch action {
        case let .shortcut(keys), let .heldShortcut(keys): keys.label
        case let .systemShortcut(keys): keys.label
        default: action.title
        }
    }
}

private extension AgentAction {
    var mappingSymbol: String {
        switch self {
        case .openApp: "app"
        case .openFinder: "folder"
        case .openLink: "link"
        case .shortcut, .heldShortcut, .systemShortcut: "command"
        case .foregroundKey: "keyboard"
        case .chatBar: "text.bubble"
        case .nextAgent, .appSwitcher: "rectangle.on.rectangle"
        case .dictation, .chatGPTDraft, .systemDictation, .voiceShortcut: "mic"
        case .finder: "arrow.up.and.down.and.arrow.left.and.right"
        case .qqMusic: "music.note.list"
        case .videoNavigation: "play.rectangle"
        case .codexConversation(.scrollUp): "arrow.up"
        case .codexConversation(.scrollDown): "arrow.down"
        case .codexConversation(.sendTranscript): "paperplane"
        case .codexConversation(.discardConfirmation): "xmark.circle"
        case .displaySleep, .toggleDisplays: "display"
        case .appleMenu: "apple.logo"
        case .lockScreen: "lock"
        case .showDesktop: "macwindow"
        case .volumeUp: "speaker.plus"
        case .volumeDown: "speaker.minus"
        case .mediaPlayPause: "playpause"
        case .mediaChooser: "play.rectangle"
        }
    }
}
