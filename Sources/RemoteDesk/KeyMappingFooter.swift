import RemoteCore
import SwiftUI

extension KeyMappingEditor {
    var mappingFooter: some View {
        let key = model.keys.first { $0.id == model.slot } ?? model.keys[0]
        let learned = model.editableRemote?.input(for: key.id)
        let action = model.editableActions[key.id] ?? (key.id == "voice" ? model.editableVoiceFallback : nil)
        let detail = footerDetail(for: key, action: action, learned: learned)
        return VStack(alignment: .leading, spacing: 0) {
            if let shortcutPicker, key.actionSlots.contains(shortcutPicker.slot) {
                systemShortcuts(for: key, picker: shortcutPicker)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 6)
            }
            if let detail {
                VStack(alignment: .leading, spacing: 5) {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(model.error != nil || model.storageError != nil ? .red : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if action == .systemDictation, model.learning == nil {
                        Button(L10n.tr("打开键盘设置…"), action: SystemDictation.openKeyboardSettings)
                            .buttonStyle(.link)
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 6)
            }
            Divider()
            HStack(spacing: 6) {
                if model.hasConfigurationChanges {
                    Label(L10n.tr("未保存的更改"), systemImage: "circle.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Menu(L10n.tr("配置操作")) { configurationActions }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.visible)
                    .fixedSize(horizontal: true, vertical: false)
                Button(L10n.tr(model.needsProfileName ? "另存为自定义配置…" : "保存更改"), action: { onCommand(.saveProfile) })
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .accessibilityIdentifier("workspace.mapping.save")
                    .disabled(!model.hasConfigurationChanges || model.learning != nil || model
                        .calibrationConflict != nil)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var configurationActions: some View {
        Button(L10n.tr("恢复默认")) { model.restoreDefaultActions() }
            .disabled(model.editingCodexPreset)
        Button(L10n.tr("导出配置…")) { onCommand(.exportProfile) }
            .disabled(model.editingCodexPreset)
        Button(L10n.tr("导入配置…")) { onCommand(.importProfile) }
        if !model.unassignedProfiles.isEmpty {
            Menu(L10n.tr("将旧配置分配给此应用")) {
                ForEach(model.unassignedProfiles) { profile in
                    Button(profile.name) { model.assignProfile(profile.id) }
                }
            }
            .disabled(model.hasConfigurationChanges)
        }
        if model.hasConfigurationChanges {
            Divider()
            Button(L10n.tr("撤销未保存的更改")) { model.discardConfigurationChanges() }
        }
    }

    private func footerDetail(for key: RemoteKey, action: AgentAction?, learned: InputCode?) -> String? {
        if let error = model.storageError ?? model.error {
            return error
        }
        if model.learning == key.id {
            return L10n.format("请按一下遥控器上的「%@」。", String(describing: key.name))
        }
        if model.hasConfigurationChanges {
            return model.feedback ?? L10n.tr("有未保存的更改。")
        }
        if unavailableChatGPTVoice(action) {
            return nil
        }
        switch action {
        case .chatGPTDraft:
            return L10n.tr("将 ChatGPT 的按住听写快捷键设为 F5，然后在草稿中确认转写。")
        case .systemDictation:
            return systemDictationDetail(for: key, learned: learned)
        case let .voiceShortcut(provider, shortcut):
            return captureUnavailable ? L10n.tr("当前设备无法可靠改绑，已保留原生按键。")
                : L10n.format("%@ · %@ · 转写待验证", provider.title, shortcut.label)
        case .finder:
            return captureUnavailable ? L10n.tr("当前设备无法可靠改绑，已保留原生按键。")
                : model.feedback ?? L10n.tr("访达导航适用于列表和图标视图。")
        case .dictation:
            return codexDictationDetail(for: key, learned: learned)
        default:
            return model.dictation.phase.message ?? model.feedback
        }
    }

    private func systemDictationDetail(for key: RemoteKey, learned: InputCode?) -> String {
        let nativeKey = model.remoteDefinition.manifest.behavior.nativeDictationKeys.contains(key.id)
        if captureUnavailable, learned?.hasNativeKeyboardEvent == true || nativeKey {
            return L10n.tr("当前设备无法可靠改绑，已保留原生按键。")
        }
        let usesRemoteMicrophone = model.usesRemoteMicrophone && model.supportsRemoteMicrophone
        return L10n
            .tr(usesRemoteMicrophone ? SystemDictation.remoteMicrophoneInstructions : SystemDictation.setupInstructions)
    }

    private func codexDictationDetail(for key: RemoteKey, learned: InputCode?) -> String {
        if learned?.isKeyboardF5 ?? (key.id == "voice") {
            return L10n.tr("在 ChatGPT 中将「听写快捷键」设为 F5，并解除「点按一次听写」的回车绑定。按住麦克风键说话，松开后转写，按「确定」发送。")
        }
        if let message = model.dictation.phase.message {
            return message
        }
        if !model.canUseAccessibility {
            return L10n.tr("开启辅助功能后才能使用 Codex 听写。")
        }
        let button = key.id == "voice" ? L10n.tr("麦克风键") : L10n.format("「%@」键", key.name)
        return L10n.format("在 Codex 对话中，按住遥控器的%@说话，松开后发送。", button)
    }

    private var captureUnavailable: Bool {
        model.canReadKeys && model.isEnabled && !model.isDiagnosing && !model.capturesKeyboard
    }

    private func systemShortcuts(for key: RemoteKey, picker: SystemShortcutPicker) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !picker.hotKeys.isEmpty {
                Menu(L10n.tr("选择已启用的快捷键")) {
                    ForEach(picker.hotKeys, id: \.self) { shortcut in
                        Button { choose(.systemShortcut(shortcut), for: key, slot: picker.slot) } label: {
                            Label(shortcut.label, systemImage: "command")
                        }
                    }
                }
            } else {
                Text(picker.error ?? L10n.tr("没有可选择的系统快捷键。")).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button(L10n.tr("打开键盘快捷键设置"), action: SystemActions.openKeyboardSettings)
                Button(L10n.tr("刷新")) { refreshHotKeys(for: picker.slot) }
            }
            .buttonStyle(.link)
        }
    }

    func refreshHotKeys(for slot: String) {
        do {
            shortcutPicker = try .init(slot: slot, hotKeys: SystemActions.enabledHotKeys(), error: nil)
        } catch {
            shortcutPicker = .init(slot: slot, hotKeys: [], error: error.localizedDescription)
        }
    }
}
