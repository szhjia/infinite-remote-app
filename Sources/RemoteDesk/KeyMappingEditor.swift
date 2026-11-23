import AppKit
import RemoteCore
import SwiftUI

struct KeyMappingEditor: View {
    enum Focus: Hashable {
        case key(String), action(String)
    }

    enum Command {
        case showProfiles, saveProfile, exportProfile, importProfile
        case recordShortcut(slot: String?, provider: VoiceProvider?)
    }

    struct SystemShortcutPicker {
        let slot: String
        let hotKeys: [SystemHotKey]
        let error: String?
    }

    let model: RemoteModel
    let chatGPTIsMissing: Bool
    @Binding var guideSelection: DeviceGuideTarget?
    @Binding var shortcutPicker: SystemShortcutPicker?
    @Binding var firstKeyToConfigure: String?
    let onLocateKey: (String) -> Void
    let onShowKeyOnDevice: (String) -> Void
    let onCommand: (Command) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @FocusState var mappingFocus: Focus?
    @State private var showsCalibrationConflict = false

    private let accent = Color.accentColor
    let mappingFont = Font.system(size: 13)
    private static let mappingIcons = NSCache<NSString, NSImage>()
    private let iconWidth: CGFloat = 18
    let iconSpacing: CGFloat = 5
    // The borderless macOS menu adds a small inset to its label.
    let actionLeadingInset: CGFloat = 2
    private var textOffset: CGFloat {
        iconWidth + iconSpacing
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Group {
                            if !chatGPTIsMissing, let url = AgentRunner.appURL(model.editingApp) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit()
                            } else {
                                Image(systemName: "app.dashed").foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 18, height: 18)
                        .accessibilityHidden(true)
                        Text(model.editingApp.displayName).font(.callout.weight(.semibold)).lineLimit(1)
                            .accessibilityIdentifier("workspace.editingApp")
                    }
                    if let profile = model.profile {
                        Text(profile.id == AgentProfile.defaults.id ? L10n.format("%@ · 编辑后另存", profile.name) : profile
                            .name)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Button(L10n.tr("配置列表")) { onCommand(.showProfiles) }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 9)
            Divider()
            HStack(spacing: 8) {
                Text(L10n.tr("按键名"))
                    .padding(.leading, textOffset)
                    .frame(width: 89, alignment: .leading)
                ForEach([L10n.tr("单击"), L10n.tr("双击"), L10n.tr("长按")], id: \.self) { title in
                    Text(title)
                        .padding(.leading, actionLeadingInset + textOffset)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 15)
            .frame(height: 27)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.keys) { key in
                            row(key).id(key.id)
                            if key.id != model.keys.last?.id {
                                Divider()
                                    .padding(.horizontal, 2)
                            }
                        }
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 3)
                }
                .onChange(of: model.slot) { _, slot in
                    if let key = model.keys.first(where: { $0.id == slot }),
                       let shortcutPicker, !key.actionSlots.contains(shortcutPicker.slot) {
                        self.shortcutPicker = nil
                    }
                    if guideSelection != .key(slot) {
                        if case .key = guideSelection {
                            guideSelection = nil
                        }
                        proxy.scrollTo(slot)
                    }
                }
                .onChange(of: guideSelection) { _, selection in
                    if case let .key(key) = selection {
                        proxy.scrollTo(key)
                    }
                }
                .onChange(of: firstKeyToConfigure, initial: true) { _, key in
                    guard let key else { return }
                    onLocateKey(key)
                    proxy.scrollTo(key)
                    mappingFocus = model.isGlobalSlot(key) || model.editingCodexPreset ? .key(key) : .action(key)
                    firstKeyToConfigure = nil
                }
            }
            mappingFooter
        }
        .frame(maxHeight: .infinity)
    }

    private func row(_ key: RemoteKey) -> some View {
        let selected = model.slot == key.id
        let phase = model.hardwarePress.flatMap { $0.key == key.id ? $0.phase : nil }
        let voiceAction = key.id == "voice" ? model.editableActions[key.id] ?? model.editableVoiceFallback : nil
        return HStack(spacing: 8) {
            HStack(spacing: 4) {
                Button { onShowKeyOnDevice(key.id) } label: {
                    HStack(spacing: iconSpacing) {
                        mappingIcon(key.symbol)
                        Text(key.name)
                    }
                    .font(mappingFont.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                    .foregroundStyle(selected ? accent : .primary)
                }
                .buttonStyle(.plain)
                .focused($mappingFocus, equals: .key(key.id))
                .accessibilityLabel(L10n.format("%@ · 定位", key.name))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityIdentifier("workspace.key.\(key.id)")
                Spacer(minLength: 0)
                if let conflict = model.calibrationConflict, conflict.target == key.id {
                    conflictBadge(conflict)
                } else if let phase {
                    Image(systemName: phase.indicatorSymbol)
                        .font(.caption2)
                        .foregroundStyle(phase.indicatorColor)
                        .help(phase.indicatorTitle)
                        .accessibilityLabel(phase.indicatorTitle)
                        .frame(width: 16)
                } else {
                    Color.clear.frame(width: 16).accessibilityHidden(true)
                }
            }
            .frame(width: 89)
            if key.id == "voice", key.actionSlots.count == 1 || voiceAction?.isVoiceTrigger == true {
                editableMappingControl(key, slot: key.id, gesture: nil)
            } else {
                mappingControl(key, slot: key.id, gesture: L10n.tr("单击"))
            }
            gestureCell(
                key,
                slot: key.doubleSlot,
                gesture: L10n.tr("双击"),
                supported: key.doublePress == true && voiceAction?.isVoiceTrigger != true
            )
            if let voiceAction, showsHoldToRecord(voiceAction) {
                holdToRecordCell(voiceAction, key: key)
            } else {
                gestureCell(
                    key,
                    slot: key.holdSlot,
                    gesture: L10n.tr("长按"),
                    supported: key.longPress == true && voiceAction?.isVoiceTrigger != true
                )
            }
        }
        .padding(.horizontal, 2)
        .frame(height: 31)
        .background(selected ? accent.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: phase)
    }

    private func conflictBadge(_ conflict: RemoteModel.CalibrationConflict) -> some View {
        let previous = model.keys.first { $0.id == conflict.previous }?.name ?? conflict.previous
        let target = model.keys.first { $0.id == conflict.target }?.name ?? conflict.target
        return Button { showsCalibrationConflict.toggle() } label: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(warningColor)
                .font(.caption)
                .frame(width: 16, height: 24)
        }
        .buttonStyle(.plain)
        .help(L10n.format("按键信号已绑定到「%@」", String(describing: previous)))
        .accessibilityLabel(L10n.tr("处理按键信号冲突"))
        .popover(isPresented: $showsCalibrationConflict) {
            VStack(alignment: .leading, spacing: 10) {
                Label(L10n.tr("按键信号冲突"), systemImage: "exclamationmark.triangle").font(.headline)
                Text(L10n.format("这个信号已绑定到「%@」。", String(describing: previous)))
                HStack {
                    Button(L10n.tr("保留原绑定")) { resolveConflict(transfer: false) }
                    Button(L10n.format("转移到「%@」", String(describing: target))) { resolveConflict(transfer: true) }
                }
            }
            .padding(14)
        }
    }

    private func resolveConflict(transfer: Bool) {
        showsCalibrationConflict = false
        model.resolveCalibrationConflict(transfer: transfer)
    }

    @ViewBuilder
    private func gestureCell(_ key: RemoteKey, slot: String, gesture: String, supported: Bool) -> some View {
        if supported, model.editableActions[key.id]?.isVoiceTrigger != true {
            mappingControl(key, slot: slot, gesture: gesture)
        } else {
            unavailableGestureCell(L10n.format("%@ · %@ · 不支持", key.name, gesture))
        }
    }

    func unavailableGestureCell(_ accessibilityLabel: String) -> some View {
        Text("—")
            .font(mappingFont)
            .foregroundStyle(.secondary)
            .padding(.leading, actionLeadingInset + textOffset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(accessibilityLabel)
    }

    func mappingIcon(_ symbol: String) -> Image {
        let key = symbol as NSString
        if let cached = Self.mappingIcons.object(forKey: key) {
            return Image(nsImage: cached)
        }
        guard let source = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) else {
            return Image(systemName: symbol)
        }
        let size = NSSize(width: iconWidth, height: iconWidth)
        let scale = min(1, size.width / source.size.width, size.height / source.size.height)
        let width = source.size.width * scale
        let height = source.size.height * scale
        let icon = NSImage(size: size, flipped: false) { bounds in
            source.draw(in: NSRect(
                x: bounds.midX - width / 2,
                y: bounds.midY - height / 2,
                width: width,
                height: height
            ))
            return true
        }
        icon.isTemplate = true
        Self.mappingIcons.setObject(icon, forKey: key)
        return Image(nsImage: icon)
    }

    private func showsHoldToRecord(_ action: AgentAction) -> Bool {
        switch action {
        case .systemDictation: model.supportsRemoteMicrophone && model.usesRemoteMicrophone
        case .voiceShortcut(.macOS, _): model.supportsRemoteMicrophone
        case .chatGPTDraft, .dictation: !unavailableChatGPTVoice(action)
        default: false
        }
    }

    private func holdToRecordCell(_ action: AgentAction, key: RemoteKey) -> some View {
        let title = L10n.tr("长按录音")
        let hint = if case .voiceShortcut(.macOS, _) = action, !model.usesRemoteMicrophone {
            L10n.tr("启用遥控器麦克风后可长按录音。")
        } else {
            ""
        }
        return Text(title)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.leading, actionLeadingInset + textOffset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(hint.isEmpty ? title : hint)
            .accessibilityLabel(L10n.format("%@%@的功能", key.name, L10n.tr("长按")))
            .accessibilityValue(title)
            .accessibilityHint(hint)
    }

    func unavailableChatGPTVoice(_ action: AgentAction?) -> Bool {
        chatGPTIsMissing && (action == .chatGPTDraft || action == .dictation)
    }

    private var warningColor: Color {
        if colorScheme == .dark {
            Color(red: 1, green: 0.62, blue: 0.26)
        } else {
            Color(red: 0.73, green: 0.29, blue: 0)
        }
    }
}

private struct WorkspacePopoverAction: View {
    let title: String
    let symbol: String?
    let action: () -> Void
    @State private var hovered = false

    init(_ title: String, symbol: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let symbol {
                    Image(systemName: symbol).frame(width: 14)
                }
                Text(title)
            }
            .foregroundStyle(hovered ? Color.white : Color.primary)
            .padding(.horizontal, 9)
            .frame(minWidth: 86, maxWidth: .infinity, minHeight: 25, alignment: .leading)
            .background(
                hovered ? Color(nsColor: .selectedContentBackgroundColor) : .clear,
                in: RoundedRectangle(cornerRadius: 5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovered = $0 }
    }
}
