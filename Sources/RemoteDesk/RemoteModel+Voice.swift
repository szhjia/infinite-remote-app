import Foundation
import RemoteCore

extension RemoteModel {
    enum MicrophoneBlock: String {
        case off = "遥控器麦克风未开启。"
        case disconnected = "遥控器麦克风未连接。"
        case paused = "遥控器麦克风已暂停。"
        case inputUnavailable = "遥控器按键不可用，暂时无法收音。"
        case missingLoopback = "未检测到 BlackHole 2ch，遥控器麦克风尚未连接。"
        case needsBluetooth = "遥控器麦克风需要蓝牙权限。"
    }

    var supportsRemoteMicrophone: Bool {
        connectedDevice?.vendor == 0x2717 && connectedDevice?.product == 0x32B8
    }

    var showsRemoteMicrophoneStatus: Bool {
        remoteDefinition.id == RemoteDefinition.xiaomiID || supportsRemoteMicrophone
    }

    var usesRemoteMicrophone: Bool {
        showsRemoteMicrophoneStatus && (config.remoteMicrophoneEnabledByModel?[remoteDefinition.id] ?? canSave)
    }

    var needsRemoteMicrophoneBluetooth: Bool {
        microphoneBlock == .needsBluetooth
    }

    var remoteMicrophoneStatus: String {
        if let microphoneBlock {
            return L10n.tr(microphoneBlock.rawValue)
        }
        return remoteMicrophone.status ?? L10n.tr("遥控器麦克风未连接。")
    }

    func updateMicrophoneConnection() {
        let block: MicrophoneBlock? = if !usesRemoteMicrophone {
            .off
        } else if !supportsRemoteMicrophone {
            .disconnected
        } else if !isEnabled || isDiagnosing {
            .paused
        } else if !canReadKeys {
            .inputUnavailable
        } else if !microphoneRequirements.loopbackAvailable() {
            .missingLoopback
        } else if !microphoneRequirements.bluetoothAuthorized() {
            .needsBluetooth
        } else {
            nil
        }
        if microphoneBlock != block {
            microphoneBlock = block
        }
        let enabled = block == nil
        if !enabled {
            microphonePress = nil
        }
        remoteMicrophone.connect(enabled ? hid.selectedBluetoothIdentifier : nil, enabled: enabled)
    }

    func cancelDictation(preserveMicrophone: Bool = false) {
        cancelCodexDraft()
        if !preserveMicrophone {
            cancelMicrophonePress()
        }
        endHeldVoice()
        dictationInput = nil
        dictation.cancel(L10n.tr("听写已取消，未发送。"))
    }

    func cancelMicrophonePress() {
        microphonePress = nil
        remoteMicrophone.cancelRecording()
    }

    func armMicrophone(input: InputCode, origin: RemoteInputOrigin?, context: ForegroundContext) {
        // An alternate key can trigger dictation, but it cannot authorize the physical microphone button.
        guard microphoneBlock == nil, microphonePress == nil,
              remoteDefinition.slot(for: input) == "voice" else { return }
        microphonePress = (ButtonInput(code: input, origin: origin), context)
        remoteMicrophone.voicePressDidBegin()
    }

    func startVoice(
        _ action: AgentAction,
        key: String,
        button: ButtonInput,
        context: ForegroundContext?
    ) {
        guard let context, context.sameRoute(as: foreground()) else { return }
        let nativeF5 = remoteDefinition.manifest.behavior.nativeDictationKeys.contains(key) && button.code.isKeyboardF5
        let captured = hid.captures(button.code, from: button.origin)
        if action == .dictation || action == .chatGPTDraft {
            guard context.bundleID == AppTarget.chatGPT.bundleID else { return }
            if nativeF5, !captured {
                armMicrophone(input: button.code, origin: button.origin, context: context)
                messages.feedback = L10n.tr("已保留原生 F5，请在 ChatGPT 确认听写。")
                return
            }
            if action == .dictation, !nativeF5 {
                guard canUseAccessibility else {
                    requestedPermission = .accessibility
                    return
                }
                dictationInput = button
                dictation.press()
                armMicrophone(input: button.code, origin: button.origin, context: context)
                return
            }
        }
        if button.code.hasNativeKeyboardEvent, !captured {
            messages.feedback = L10n.tr("当前设备无法可靠改绑，已保留原生按键。")
            return
        }
        if action == .systemDictation {
            triggerSystemDictation(button: button, context: context)
        } else {
            triggerVoiceShortcut(action, button: button, context: context)
        }
    }

    private func triggerSystemDictation(button: ButtonInput, context: ForegroundContext) {
        guard canUseAccessibility else {
            requestedPermission = .accessibility
            return
        }
        messages.feedback = nil
        do {
            let outcome = try startSystemDictation(context)
            let session = L10n.tr(outcome == .alreadyActive ? "macOS 正在听写。" : "已请求 macOS 听写。")
            let showMicrophoneStatus = usesRemoteMicrophone && microphoneBlock != nil
            messages.feedback = showMicrophoneStatus ? session + " " + remoteMicrophoneStatus : session
            armMicrophone(input: button.code, origin: button.origin, context: context)
            messages.error = nil
        } catch {
            messages.error = error.localizedDescription
        }
    }

    private func triggerVoiceShortcut(_ action: AgentAction, button: ButtonInput, context: ForegroundContext) {
        if case .voiceShortcut(.macOS, _) = action, context.textFocus.kind != .editable {
            messages.error = SystemDictation.Failure.textInputRequired.localizedDescription
            return
        }
        guard canPost else {
            requestedPermission = .accessibility
            return
        }
        let shortcut: KeyboardShortcut
        let hold: Bool
        if case let .voiceShortcut(.macOS, keys) = action {
            shortcut = keys
            hold = false
        } else {
            shortcut = .init(keyCode: 96, modifiers: [], keyName: "F5")
            hold = true
        }
        do {
            // Dictation listeners can watch the session event stream. Posting
            // directly to the destination PID bypasses those listeners.
            try postVoice(shortcut, true)
            if hold {
                heldVoice = (button, shortcut)
            } else {
                try postVoice(shortcut, false)
            }
            armMicrophone(input: button.code, origin: button.origin, context: context)
            messages.error = nil
            messages.feedback = L10n.tr("已触发语音快捷键，请确认识别结果。")
        } catch { messages.error = error.localizedDescription }
    }

    func endHeldVoice() {
        guard let held = heldVoice else { return }
        heldVoice = nil
        do { try postVoice(held.shortcut, false) } catch { messages.error = error.localizedDescription }
    }
}
