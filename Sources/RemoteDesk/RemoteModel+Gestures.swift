import Foundation
import RemoteCore

extension RemoteModel {
    struct GesturePress {
        let input: InputCode
        let origin: RemoteInputOrigin?
        let started: ContinuousClock.Instant
        let secondTap: Bool
        let context: ForegroundContext?
        var firedHold = false
        var holdTask: Task<Void, Never>?
        var heldShortcut: KeyboardShortcut?
    }

    struct PendingTap {
        let input: InputCode
        let origin: RemoteInputOrigin?
        let deadline: ContinuousClock.Instant
        let context: ForegroundContext?
        let task: Task<Void, Never>
    }

    func gestureAction(_ slot: String, for key: RemoteKey, context: ForegroundContext?) -> AgentAction? {
        guard key.actionSlots.contains(slot), let action = runtimeAction(slot, context: context),
              !action.isVoiceTrigger else { return nil }
        return action
    }

    func sameFocus(_ context: ForegroundContext?) -> Bool {
        let current = foreground()
        return context.map { $0.sameRoute(as: current) } ?? (current == nil)
    }

    func startGesture(
        _ key: RemoteKey,
        input: InputCode,
        origin: RemoteInputOrigin?,
        context: ForegroundContext?
    ) {
        guard gestures[key.id] == nil else { return }
        let now = gestureNow()
        let pending = pendingTaps.removeValue(forKey: key.id)
        pending?.task.cancel()
        let secondTap = pending.map { now < $0.deadline && sameFocus($0.context) } ?? false
        if let pending, !secondTap {
            runGesture(key.id, for: key, input: pending.input, origin: pending.origin, context: pending.context)
        }

        var press = GesturePress(input: input, origin: origin, started: now, secondTap: secondTap, context: context)
        if let action = gestureAction(key.holdSlot, for: key, context: context) {
            press.holdTask = Task { [weak self, powerHoldDelay] in
                do { try await Task.sleep(until: now.advanced(by: powerHoldDelay), clock: .continuous) } catch { return
                }
                guard !Task.isCancelled else { return }
                self?.fireHold(key)
                if action
                    .repeatsWhileHeld ||
                    (GenericNavigation.arrows.contains(key.id) && action == GenericNavigation.action(key.holdSlot)) {
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(130)) } catch { return }
                        guard !Task.isCancelled, let self, gestures[key.id]?.firedHold == true,
                              sameFocus(context) else { return }
                        runGesture(key.holdSlot, for: key, input: input, origin: origin, context: context)
                    }
                }
            }
        }
        gestures[key.id] = press
    }

    private func fireHold(_ key: RemoteKey) {
        guard var press = gestures[key.id], !press.firedHold else { return }
        press.firedHold = true
        gestures[key.id] = press
        runGesture(
            key.holdSlot,
            for: key,
            input: press.input,
            origin: press.origin,
            context: press.context,
            held: true
        )
    }

    func finishGesture(_ input: InputCode, origin: RemoteInputOrigin?) {
        guard let id = gestures.first(where: { $0.value.input == input && $0.value.origin == origin })?.key,
              let press = gestures.removeValue(forKey: id) else { return }
        endGesture(press)
        guard !press.firedHold, sameFocus(press.context), let key = keys.first(where: { $0.id == id }) else { return }
        let now = gestureNow()
        let double = gestureAction(key.doubleSlot, for: key, context: press.context)
        let recognizesHold = gestureAction(key.holdSlot, for: key, context: press.context) != nil || double != nil
        if recognizesHold, press.started.duration(to: now) >= powerHoldDelay {
            let slot = if case .heldShortcut = gestureAction(key.holdSlot, for: key, context: press.context) {
                key.id
            } else {
                key.holdSlot
            }
            runGesture(slot, for: key, input: input, origin: origin, context: press.context)
        } else if press.secondTap {
            registerDoublePress(key.id)
            runGesture(key.doubleSlot, for: key, input: input, origin: origin, context: press.context)
        } else if double != nil {
            let deadline = now.advanced(by: doubleClickDelay)
            let task = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                guard !Task.isCancelled, let self, pendingTaps.removeValue(forKey: key.id) != nil else { return }
                runGesture(key.id, for: key, input: input, origin: origin, context: press.context)
            }
            pendingTaps[key.id] = PendingTap(
                input: input,
                origin: origin,
                deadline: deadline,
                context: press.context,
                task: task
            )
        } else {
            runGesture(key.id, for: key, input: input, origin: origin, context: press.context)
        }
    }

    private func runGesture(
        _ slot: String,
        for key: RemoteKey,
        input: InputCode,
        origin: RemoteInputOrigin?,
        context: ForegroundContext?,
        held: Bool = false
    ) {
        guard isEnabled, canReadKeys, !isDiagnosing, learning == nil, calibrationConflict == nil,
              !dictation.phase.active, sameFocus(context),
              let action = gestureAction(slot, for: key, context: context) else { return }
        let captured = hid.captures(input, from: origin)
        if !captured, input.hasNativeKeyboardEvent,
           remoteDefinition.slot(for: input) != key.id || action != remoteDefinition.manifest.defaults[slot] {
            return
        }
        if case let .heldShortcut(shortcut) = action {
            guard held, canPost, let context, gestures[key.id] != nil else { return }
            do {
                try postShortcutEdge(shortcut, true, context.pid)
                gestures[key.id]?.heldShortcut = shortcut
            } catch {
                messages.error = error.localizedDescription
            }
            return
        }
        if case let .codexConversation(command) = action, command.scrollsReply, let context {
            scrollCodexReply(
                command,
                button: ButtonInput(code: input, origin: origin),
                captured: captured,
                context: context,
                repeatAfter: held ? .milliseconds(130) : nil
            )
            return
        }
        dispatch(action, input: input, native: slot == key.id && !captured, context: context)
    }

    func dispatch(_ action: AgentAction, input: InputCode, native: Bool, context: ForegroundContext?) {
        if native {
            switch action {
            case let .foregroundKey(shortcut) where input.isNativeKeyboardShortcut(shortcut): return
            case .volumeUp where input.isNativeVolume(up: true): return
            case .volumeDown where input.isNativeVolume(up: false): return
            default: break
            }
        }
        perform(action, context: context)
    }

    func cancelGestures(preservingVideoBrowseIn context: ForegroundContext? = nil) {
        cancelNavigation()
        qqMusic.reset()
        VideoNavigation.resetBrowse(unlessIn: context)
        cancelCodexScroll()
        let presses = gestures.values
        for tap in pendingTaps.values {
            tap.task.cancel()
        }
        gestures.removeAll()
        pendingTaps.removeAll()
        for press in presses {
            endGesture(press)
        }
    }

    func endGesture(_ press: GesturePress) {
        press.holdTask?.cancel()
        guard let shortcut = press.heldShortcut, let context = press.context else { return }
        // Pair the release with the original receiver even after focus has moved.
        do { try postShortcutEdge(shortcut, false, context.pid) } catch { messages.error = error.localizedDescription }
    }
}
