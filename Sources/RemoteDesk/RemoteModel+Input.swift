import Foundation
import RemoteCore

extension RemoteModel {
    struct ButtonInput: Equatable {
        let code: InputCode
        let origin: RemoteInputOrigin?
    }

    struct AliasedPress {
        let input: InputCode
        let primary: RemoteInputOrigin
        var origins: Set<RemoteInputOrigin>
    }

    func pressVirtualKey(_ id: String) {
        guard !isDiagnosing, learning == nil, calibrationConflict == nil, !isRunning,
              keys.contains(where: { $0.id == id }) else { return }
        registerKeyRelease(id)
        messages.feedback = nil
        messages.error = nil
        guard canReadKeys else {
            if !canListen {
                requestedPermission = .inputMonitoring
            }
            return
        }
        guard isEnabled else {
            messages.feedback = L10n.tr("遥控触发已暂停")
            return
        }
        let context = foreground()
        if id == "home" {
            onDismissMedia?()
        } else if onMediaKey?(id, false) == true {
            return
        }
        guard let action = runtimeAction(id, context: context) else {
            messages.feedback = L10n.tr("此键尚未分配动作")
            return
        }
        if case .codexConversation = action {
            messages.feedback = L10n.tr("请使用实体遥控器按键。")
            return
        }
        if action.isVoiceTrigger {
            messages.feedback = L10n
                .tr(action == .systemDictation && !usesRemoteMicrophone ? "请按一下遥控器语音键开始系统听写。" : "请按住实体语音键开始听写。")
        } else {
            perform(action, context: isGlobalSlot(id) ? nil : context)
        }
    }

    func receive(_ device: DeviceID, _ event: RemoteInputEvent) {
        guard config.selectedDevice == device, canReadKeys else { return }
        switch event {
        case let .pressed(input, origin):
            receivePress(
                input,
                slot: learnedSlot(for: input, in: config.activeRemote) ?? remoteDefinition.slot(for: input),
                origin: origin
            )
        case let .released(input, origin):
            let slot = learnedSlot(for: input, in: config.activeRemote) ?? remoteDefinition.slot(for: input)
            let name = slot.flatMap { id in keys.first { $0.id == id }?.name }
            record(L10n.format(
                "松开 · %@%@",
                String(describing: name.map { $0 + " · " } ?? ""),
                String(describing: input.label)
            ))
            if let key = aliasedKey(for: input), let origin, var press = aliasedPresses[key] {
                guard press.origins.remove(origin) != nil else { return }
                if press.origins.isEmpty {
                    aliasedPresses[key] = nil
                    releaseInput(press.input, origin: press.primary)
                } else {
                    aliasedPresses[key] = press
                }
            } else {
                releaseInput(input, origin: origin)
            }
        case let .replaced(input, origin):
            let key = aliasedKey(for: input)
            let interruptedKey = key.flatMap { key in
                aliasedPresses[key]?.origins.contains(origin) == true ? key : nil
            }
            if let interruptedKey {
                aliasedPresses[interruptedKey] = nil
            }
            interruptInput { code, source in
                (code == input && source == origin)
                    || interruptedKey.map { self.aliasedKey(for: code) == $0 } == true
            }
        case let .endpointClosed(endpoint):
            let interruptedKeys = Set(aliasedPresses.filter {
                $0.value.origins.contains { $0.endpoint == endpoint }
            }.keys)
            for key in interruptedKeys {
                aliasedPresses[key] = nil
            }
            interruptInput { code, source in
                source?.endpoint == endpoint
                    || self.aliasedKey(for: code).map(interruptedKeys.contains) == true
            }
        }
    }

    private func releaseInput(_ input: InputCode, origin: RemoteInputOrigin?) {
        let button = ButtonInput(code: input, origin: origin)
        finishHardwarePress(input, origin: origin)
        finishGesture(input, origin: origin)
        if let scroll = codexScroll, scroll.button == button {
            cancelCodexScroll()
        }
        if let voice = codexVoice, voice.input == input, voice.origin == origin {
            if codexCaptureIsCurrent(voice) {
                codexDraft.release()
            } else {
                cancelCodexDraft()
            }
        }
        if let press = microphonePress, press.button == button {
            microphonePress = nil
            remoteMicrophone.voicePressDidEnd()
        }
        if dictationInput == button {
            dictation.release()
            if !dictation.phase.active {
                dictationInput = nil
            }
        }
        if let held = heldVoice, held.button == button {
            endHeldVoice()
        }
    }

    private func interruptInput(_ matches: (InputCode, RemoteInputOrigin?) -> Bool) {
        if let scroll = codexScroll, matches(scroll.button.code, scroll.button.origin) {
            cancelCodexScroll()
        }
        if let voice = codexVoice, matches(voice.input, voice.origin) {
            cancelCodexDraft()
        }
        for (id, press) in gestures.filter({ matches($0.value.input, $0.value.origin) }) {
            gestures[id] = nil
            endGesture(press)
        }
        for (id, tap) in pendingTaps.filter({ matches($0.value.input, $0.value.origin) }) {
            tap.task.cancel()
            pendingTaps[id] = nil
        }
        interruptHardwarePress(matching: matches)
        if let press = microphonePress, matches(press.button.code, press.button.origin) {
            cancelMicrophonePress()
        }
        if let held = dictationInput, matches(held.code, held.origin) {
            cancelDictation()
        }
        if let held = heldVoice, matches(held.button.code, held.button.origin) {
            endHeldVoice()
        }
    }

    func aliasedKey(for input: InputCode) -> String? {
        remoteDefinition.coalescedSlot(for: input)
    }

    func learnedSlot(for input: InputCode, in remote: RemoteMap?) -> String? {
        if let key = aliasedKey(for: input) {
            // Existing calibrations may have captured either report.
            return remote?.keys.last { aliasedKey(for: $0.input) == key }?.slot
        }
        return remote?.slot(for: input)
    }

    private func receivePress(_ input: InputCode, slot knownSlot: String?, origin: RemoteInputOrigin?) {
        let visibleSlot = knownSlot.flatMap { candidate in keys.first { $0.id == candidate } }
        record(L10n.format(
            "按下 · %@%@",
            String(describing: visibleSlot.map { $0.name + " · " } ?? ""),
            String(describing: input.label)
        ))

        // Multiple HID elements can describe the same physical press.
        if let key = aliasedKey(for: input), let origin {
            if aliasedPresses[key] != nil {
                aliasedPresses[key]?.origins.insert(origin)
                return
            }
            aliasedPresses[key] = AliasedPress(input: input, primary: origin, origins: [origin])
        }

        if let key = learning {
            learn(input, as: key)
            showHardwarePress(key, code: input, origin: origin)
            return
        }
        // Diagnostic verification observes the saved mapping while a calibration is pending.
        guard let visibleSlot, isDiagnosing || calibrationConflict == nil else { return }
        showHardwarePress(visibleSlot.id, code: input, origin: origin)
        guard isEnabled, !isDiagnosing else { return }
        routePress(on: visibleSlot, button: ButtonInput(code: input, origin: origin))
    }

    private struct InputRoute {
        let context: ForegroundContext?
        let configured: Bool
        let captured: Bool
    }

    private func routePress(on visibleSlot: RemoteKey, button: ButtonInput) {
        let input = button.code
        let context = foreground()
        let configured = usesConfiguredRouting(in: context)
        // Outside configured apps, use physical model slots so an app-specific
        // calibration cannot take over an unrelated native key.
        let physicalSlot = configured ? nil : remoteDefinition.slot(for: input)
        let routedKey = configured ? visibleSlot : keys.first { $0.id == physicalSlot }
        let captured = hid.captures(input, from: button.origin)
        if routedKey?.id == "home", isGlobalSlot("home") {
            cancelGestures()
            cancelDictation()
            onDismissMedia?()
            perform(.openFinder, context: nil)
            return
        }
        let nativePanelKey: Bool = if case let .foregroundKey(shortcut) = AgentProfile.defaults
            .actions[visibleSlot.id] {
            !captured && input.isNativeKeyboardShortcut(shortcut)
        } else {
            false
        }
        if onMediaKey?(visibleSlot.id, nativePanelKey) == true {
            cancelGestures()
            cancelCodexDraft()
            return
        }
        // The physical voice key keeps its app-level route in unconfigured apps so the
        // default voice (macOS dictation plus the remote microphone) can serve any text field.
        let unconfiguredVoice = !configured && routedKey?.id == "voice"
            && runtimeAction("voice", context: context)?.isVoiceTrigger == true
        guard let routedKey, configured || routedKey.id == "power" || isGlobalSlot(routedKey.id)
            || GenericNavigation.arrows.contains(routedKey.id) || unconfiguredVoice else { return }
        let route = InputRoute(context: context, configured: configured, captured: captured)
        routeAction(for: routedKey, button: button, route: route)
    }

    private func routeAction(for routedKey: RemoteKey, button: ButtonInput, route: InputRoute) {
        let context = route.context
        let key = routedKey.id
        if key == "back" {
            VideoNavigation.resetBrowse()
        }
        let action = runtimeAction(key, context: context)
        if isGlobalSlot(key), let action {
            cancelDictation()
            perform(action, context: nil)
            return
        }
        guard canDispatchAction, !dictation.phase.active, heldVoice == nil else { return }
        if let context, usesCodexPreset(in: context),
           Self.codexPhysicalKeys[button.code.keyboardUsage ?? -1] != nil || Self.codexPhysicalKeys.values
               .contains(key) {
            handleCodexKey(key, input: button.code, origin: button.origin, captured: route.captured, context: context)
            return
        }
        if let action, action.isVoiceTrigger {
            startVoice(action, key: key, button: button, context: context)
            return
        }
        routeGesture(for: routedKey, action: action, button: button, route: route)
    }

    private func routeGesture(for routedKey: RemoteKey, action: AgentAction?, button: ButtonInput, route: InputRoute) {
        let key = routedKey.id
        let input = button.code
        let context = route.context
        let captured = route.captured
        let hold = gestureAction(routedKey.holdSlot, for: routedKey, context: context)
        let double = gestureAction(routedKey.doubleSlot, for: routedKey, context: context)
        let baseline = remoteDefinition.manifest.defaults
        if !captured, input.hasNativeKeyboardEvent,
           (!route.configured && GenericNavigation.arrows.contains(key)) || remoteDefinition
               .slot(for: input) != key || action != baseline[key]
               || hold != baseline[routedKey.holdSlot] || double != baseline[routedKey.doubleSlot] {
            messages.feedback = L10n.tr("当前设备无法可靠改绑，已保留原生按键。")
            return
        }
        if case let .finder(command) = action, command != .escape, let context, !finderSupportsNavigation(context) {
            if let native = command.nativeKey, captured {
                perform(.foregroundKey(native), context: context)
            }
            return
        }
        if case let .codexConversation(command) = action, command.scrollsReply, let context,
           double == nil, hold == nil || hold == action {
            scrollCodexReply(
                command,
                button: button,
                captured: captured,
                context: context,
                repeatAfter: hold == nil ? nil : powerHoldDelay
            )
            return
        }
        if remoteDefinition.manifest.behavior.deferredKeys.contains(key) || hold != nil || double != nil {
            startGesture(routedKey, input: input, origin: button.origin, context: context)
        } else if let action {
            dispatch(action, input: input, native: !captured, context: context)
        }
    }
}
