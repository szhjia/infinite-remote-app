import Foundation
import Observation
import RemoteCore

extension RemoteModel {
    struct CalibrationConflict {
        let input: InputCode
        let previous: String
        let target: String
    }

    @MainActor @Observable
    final class EditingState {
        fileprivate var draftActions: [String: AgentAction]?
        fileprivate var draftOverrides: Set<String>?
        fileprivate var draftUsesModelDefaultVoice = false
        fileprivate var draftRemotes: [DeviceID: RemoteMap] = [:]
        fileprivate var conflict: CalibrationConflict?
        fileprivate var learning: String?
        fileprivate var task: Task<Void, Never>?
    }

    var calibrationConflict: CalibrationConflict? {
        edits.conflict
    }

    var learning: String? {
        edits.learning
    }

    func clearCalibrationConflict() {
        edits.conflict = nil
    }

    var needsProfileName: Bool {
        profile?.id == AgentProfile.defaults.id && edits.draftActions != nil
    }

    var editableActions: [String: AgentAction] {
        var actions = edits.draftActions ?? profile?.actions ?? [:]
        for slot in ["home", "tv"] {
            if let action = globalAction(slot, definition: remoteDefinition) {
                actions[slot] = action
            }
        }
        return actions
    }

    private var explicitlyUsesModelDefaultVoice: Bool {
        if edits.draftActions != nil {
            return edits.draftUsesModelDefaultVoice
        }
        return profile?.usesModelDefaultVoice == true
    }

    var editableVoiceDefaultSelected: Bool {
        guard let profile else { return false }
        if profile.id == AgentProfile.defaults.id || profile.overriddenSlots != nil {
            return explicitlyUsesModelDefaultVoice
        }
        // Legacy profiles store a complete action table. An empty voice slot inherits the model default.
        return editableActions["voice"] == nil
    }

    var editableVoiceAction: AgentAction? {
        let action = editableActions["voice"]
        let overrides = edits.draftActions != nil ? edits.draftOverrides : profile?.overriddenSlots
        if explicitlyUsesModelDefaultVoice || (action == nil && overrides?.contains("voice") != true) {
            return editableVoiceFallback
        }
        return action
    }

    var editableRemote: RemoteMap? {
        guard let saved = config.activeRemote,
              catalog.model(for: saved.device)?.id == remoteDefinition.id else { return nil }
        return edits.draftRemotes[saved.device] ?? saved
    }

    var hasConfigurationChanges: Bool {
        edits.draftActions != nil || !edits.draftRemotes.isEmpty || calibrationConflict != nil
    }

    func selectSlot(_ slot: String) {
        if self.slot != slot {
            cancelLearning()
        }
        self.slot = slot
    }

    func startLearning() {
        guard canReadKeys, isEnabled, !isDiagnosing, keys.contains(where: { $0.id == slot }) else { return }
        cancelPendingAction()
        cancelLearning()
        cancelDictation()
        cancelGestures()
        onDismissMedia?()
        edits.conflict = nil
        edits.learning = slot
        messages.feedback = nil
        messages.error = nil
        edits.task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.cancelLearning()
            self?.messages.error = L10n.tr("未收到按键。检查遥控器是否已连接，然后重试。")
        }
    }

    func cancelLearning() {
        edits.task?.cancel()
        edits.task = nil
        edits.learning = nil
    }

    private func updateRemoteDraft(_ edit: (inout RemoteMap) -> Void) {
        guard let saved = config.activeRemote, var draft = editableRemote else { return }
        edit(&draft)
        edits.draftRemotes[saved.device] = draft == saved ? nil : draft
    }

    func setAction(_ action: AgentAction?, for slot: String) {
        setAction(action, for: slot, usingModelDefaultVoice: false)
    }

    func useDefaultVoice() {
        guard editableVoiceFallback != nil, !editableVoiceDefaultSelected else { return }
        setAction(nil, for: "voice", usingModelDefaultVoice: true)
    }

    private func setAction(_ action: AgentAction?, for slot: String, usingModelDefaultVoice: Bool) {
        guard let profile, !editingCodexPreset, !isGlobalSlot(slot),
              remoteDefinition.actionSlots.contains(slot) else { return }
        cancelLearning()
        var actions = editableActions
        actions[slot] = action
        guard remoteDefinition.accepts(actions: actions) else { return }
        var saved = profile.actions
        for key in ["home", "tv"] where isGlobalSlot(key) {
            saved[key] = editableActions[key]
        }
        let canTrackOverrides = profile.id == AgentProfile.defaults.id || profile.overriddenSlots != nil
        let usesModelDefaultVoice = slot == "voice"
            ? usingModelDefaultVoice && canTrackOverrides : explicitlyUsesModelDefaultVoice
        if canTrackOverrides {
            var overrides = edits.draftOverrides ?? profile.overriddenSlots ?? []
            if usingModelDefaultVoice || (action != nil && action == defaultProfile.actions[slot]) {
                overrides.remove(slot)
            } else {
                overrides.insert(slot)
            }
            edits.draftOverrides = overrides
        }
        let changedOverrides = (edits.draftOverrides ?? []) != (profile.overriddenSlots ?? [])
        let changedVoiceChoice = usesModelDefaultVoice != (profile.usesModelDefaultVoice == true)
        edits.draftUsesModelDefaultVoice = usesModelDefaultVoice
        edits.draftActions = actions != saved || changedOverrides || changedVoiceChoice ? actions : nil
        messages.feedback = nil
        messages.error = nil
    }

    func restoreDefaultActions() {
        guard !editingCodexPreset else { return }
        cancelLearning()
        let defaults = defaultProfile.actions
        edits.draftOverrides = profile?.overriddenSlots == nil ? nil : []
        edits.draftUsesModelDefaultVoice = false
        edits.draftActions = profile?
            .actions == defaults && (profile?.overriddenSlots?.isEmpty != false)
            && profile?.usesModelDefaultVoice != true ? nil : defaults
        messages.feedback = edits.draftActions == nil ? L10n.tr("当前已使用默认按键。") : L10n.tr("已载入默认按键，保存后生效。")
        messages.error = nil
    }

    @discardableResult
    func saveConfigurationChanges(as name: String? = nil) -> Bool {
        guard hasConfigurationChanges, learning == nil, calibrationConflict == nil,
              editingCodexPreset || remoteDefinition.accepts(actions: editableActions) else { return false }
        var updated = config
        if let draftActions = edits.draftActions {
            if needsProfileName {
                guard let name = availableProfileName(name) else { return false }
                var copy = AgentProfile(
                    name: name,
                    target: defaultProfile.target,
                    actions: draftActions,
                    modelID: remoteDefinition.id
                )
                copy.overriddenSlots = edits.draftOverrides ?? []
                copy.usesModelDefaultVoice = edits.draftUsesModelDefaultVoice ? true : nil
                updated.agents.append(copy)
                selectProfileID(copy.id, in: &updated)
            } else if let index = updated.agents.firstIndex(where: { $0.id == profile?.id }) {
                var saved = draftActions
                for slot in ["home", "tv"] where isGlobalSlot(slot) {
                    saved[slot] = updated.agents[index].actions[slot]
                }
                updated.agents[index].actions = saved
                updated.agents[index].overriddenSlots = edits.draftOverrides
                updated.agents[index].usesModelDefaultVoice = edits.draftUsesModelDefaultVoice ? true : nil
            }
        }
        updated.remotes = updated.remotes.map { edits.draftRemotes[$0.device] ?? $0 }
        guard save(updated) else { return false }
        cancelGestures()
        cancelDictation()
        onDismissMedia?()
        edits.draftActions = nil
        edits.draftOverrides = nil
        edits.draftUsesModelDefaultVoice = false
        edits.draftRemotes = [:]
        messages.error = nil
        messages.feedback = L10n.tr("配置已保存")
        return true
    }

    @discardableResult
    func selectProfile(_ id: String, discardingDraft: Bool = false) -> Bool {
        guard profiles.contains(where: { $0.id == id }), profile?.id != id,
              discardingDraft || !hasConfigurationChanges else { return false }
        var updated = config
        selectProfileID(id, in: &updated)
        guard save(updated) else { return false }
        discardConfigurationChanges()
        cancelGestures()
        cancelDictation()
        onDismissMedia?()
        return true
    }

    @discardableResult
    func importProfile(_ archive: ProfileArchive, as name: String, discardingDraft: Bool) -> Bool {
        let target = importTarget(for: archive)
        guard discardingDraft || !hasConfigurationChanges,
              let name = availableProfileName(name, for: target) else { return false }
        guard archive.associatedModelID == remoteDefinition.id,
              archive.overriddenSlots?.isSubset(of: remoteDefinition.actionSlots) != false,
              archive.usesModelDefaultVoice != true || (remoteDefinition.actionSlots.contains("voice")
                  && archive.actions["voice"] == nil && archive.overriddenSlots?.contains("voice") != true),
              remoteDefinition.accepts(actions: archive.actions) else {
            messages.error = L10n.tr("此配置与当前遥控器型号不匹配。")
            return false
        }
        var copy = AgentProfile(
            name: name,
            target: target,
            actions: archive.actions,
            modelID: remoteDefinition.id
        )
        copy.overriddenSlots = archive.overriddenSlots
        copy.usesModelDefaultVoice = archive.usesModelDefaultVoice
        var updated = config
        updated.removedAppIDsByModel?[remoteDefinition.id]?.remove(target.bundleID)
        updated.agents.append(copy)
        selectProfileID(copy.id, in: &updated, target: target)
        guard save(updated) else { return false }
        discardConfigurationChanges()
        editingBundleID = target.bundleID
        cancelGestures()
        cancelDictation()
        onDismissMedia?()
        messages.feedback = L10n.tr("配置已导入")
        return true
    }

    func importTarget(for archive: ProfileArchive) -> AppTarget {
        archive.target ?? remoteDefinition.manifest.target ?? editingApp
    }

    private func availableProfileName(_ proposed: String?, for target: AppTarget? = nil) -> String? {
        let name = proposed?.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping ?? ""
        guard !name.isEmpty else {
            messages.error = L10n.tr("请输入配置名称。")
            return nil
        }
        guard !profiles(for: remoteDefinition, app: target ?? editingApp)
            .contains(where: {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    .precomposedStringWithCanonicalMapping.lowercased() == name.lowercased()
            }) else {
            messages.error = L10n.tr("此配置名称已存在。")
            return nil
        }
        return name
    }

    func discardConfigurationChanges() {
        cancelLearning()
        edits.conflict = nil
        edits.draftActions = nil
        edits.draftOverrides = nil
        edits.draftUsesModelDefaultVoice = false
        edits.draftRemotes = [:]
        messages.feedback = nil
        messages.error = nil
    }

    func learn(_ input: InputCode, as key: String) {
        cancelLearning()
        let previous = learnedSlot(for: input, in: editableRemote) ?? remoteDefinition.slot(for: input)
        if let previous, previous != key {
            edits.conflict = CalibrationConflict(input: input, previous: previous, target: key)
        } else {
            applyCalibration(input, to: key)
        }
    }

    func resolveCalibrationConflict(transfer: Bool) {
        guard let conflict = calibrationConflict else { return }
        edits.conflict = nil
        if transfer {
            applyCalibration(conflict.input, to: conflict.target)
        }
    }

    private func applyCalibration(_ input: InputCode, to key: String) {
        updateRemoteDraft {
            if let alias = aliasedKey(for: input) {
                $0.keys.removeAll { aliasedKey(for: $0.input) == alias }
            }
            $0.learn(input, as: key)
        }
        let name = keys.first { $0.id == key }?.name ?? key
        messages.feedback = L10n.format("已收到「%@」的按键信号，保存后生效。", String(describing: name))
    }
}
