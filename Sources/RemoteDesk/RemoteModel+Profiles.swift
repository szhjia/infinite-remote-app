import Foundation
import RemoteCore

extension RemoteModel {
    private static let codexPresetID = "builtin-codex-continuation"

    var defaultProfile: AgentProfile {
        defaultProfile(for: remoteDefinition, target: editingApp)
    }

    var apps: [AppTarget] {
        apps(for: remoteDefinition)
    }

    private func apps(for definition: RemoteDefinition) -> [AppTarget] {
        let modelID = definition.id
        let saved = config.addedAppsByModel?[modelID] ?? []
        let legacy = config.agents.filter { $0.modelID == modelID }.compactMap(\.target)
        let slots = definition.actionSlots
        let builtins = BuiltinAppMapping.all.compactMap { mapping in
            slots.isDisjoint(with: mapping.actions.keys) ? nil : mapping.target
        }
        var ids = config.removedAppIDsByModel?[modelID] ?? []
        ids.remove(AppTarget.finder.bundleID)
        return ([.finder, .chatGPT] + saved + [definition.manifest.target].compactMap(\.self) + legacy + builtins)
            .filter { ids.insert($0.bundleID).inserted }
    }

    /// Installation affects presentation only. Keep offline profiles and avoid
    /// querying Launch Services on the input routing path.
    func railApps(installed: Set<String>) -> [AppTarget] {
        apps.filter {
            installed.contains($0.bundleID) || $0.bundleID == editingBundleID
                || $0.bundleID == AppTarget.finder.bundleID || $0.bundleID == AppTarget.chatGPT.bundleID
        }
    }

    @discardableResult
    func removeApp(_ app: AppTarget) -> Bool {
        let id = app.bundleID
        let selected = editingApp.bundleID == id
        guard id != AppTarget.finder.bundleID, apps.contains(where: { $0.bundleID == id }),
              !selected || !hasConfigurationChanges else { return false }
        var updated = config
        let modelID = remoteDefinition.id
        updated.addedAppsByModel?[modelID]?.removeAll { $0.bundleID == id }
        var removed = updated.removedAppIDsByModel ?? [:]
        removed[modelID, default: []].insert(id)
        updated.removedAppIDsByModel = removed
        guard save(updated) else { return false }
        if selected {
            discardConfigurationChanges()
            editingBundleID = AppTarget.finder.bundleID
        }
        cancelGestures()
        cancelDictation()
        return true
    }

    var editingApp: AppTarget {
        apps.first { $0.bundleID == editingBundleID } ?? .finder
    }

    var unassignedProfiles: [AgentProfile] {
        config.agents.filter { $0.modelID == remoteDefinition.id && $0.target == nil }
    }

    func selectEditingApp(_ app: AppTarget, discardingDraft: Bool = false) {
        guard apps.contains(where: { $0.bundleID == app.bundleID }),
              app.bundleID != editingApp.bundleID, discardingDraft || !hasConfigurationChanges else { return }
        discardConfigurationChanges()
        editingBundleID = app.bundleID
    }

    @discardableResult
    func addApp(_ app: AppTarget, discardingDraft: Bool = false) -> Bool {
        guard discardingDraft || !hasConfigurationChanges else { return false }
        if !apps.contains(where: { $0.bundleID == app.bundleID }) {
            var updated = config
            updated.removedAppIDsByModel?[remoteDefinition.id]?.remove(app.bundleID)
            var saved = updated.addedAppsByModel ?? [:]
            saved[remoteDefinition.id, default: []].append(app)
            updated.addedAppsByModel = saved
            guard save(updated) else { return false }
        }
        selectEditingApp(app, discardingDraft: discardingDraft)
        return true
    }

    @discardableResult
    func assignProfile(_ id: String) -> Bool {
        guard !hasConfigurationChanges, unassignedProfiles.contains(where: { $0.id == id }),
              let index = config.agents.firstIndex(where: { $0.id == id }) else { return false }
        var updated = config
        updated.agents[index].target = editingApp
        selectProfileID(id, in: &updated)
        guard save(updated) else { return false }
        cancelGestures()
        cancelDictation()
        return true
    }

    private func defaultProfile(for definition: RemoteDefinition, target: AppTarget) -> AgentProfile {
        var actions = definition.manifest.defaults.filter { slot, action in
            if slot == "menu", action == .appSwitcher {
                return false
            }
            return switch action {
            case .shortcut, .openApp: target.bundleID == definition.manifest.target?.bundleID
            case .dictation, .chatBar, .nextAgent: false
            default: true
            }
        }
        let slots = definition.actionSlots
        let mapping = BuiltinAppMapping.all.first { $0.target.bundleID == target.bundleID }
        if let mapping {
            for (slot, action) in mapping.actions where slots.contains(slot) && supportsBuiltin(
                action,
                for: definition
            ) {
                actions[slot] = action
            }
        }
        if mapping == nil || NativePlayer.bundleIDs.contains(target.bundleID) {
            for slot in slots where actions[slot] == nil {
                actions[slot] = GenericNavigation.action(slot)
            }
        }
        for slot in slots {
            if let action = globalAction(slot, definition: definition) {
                actions[slot] = action
            }
        }
        return AgentProfile(
            id: AgentProfile.defaults.id,
            name: L10n.tr("默认配置"),
            target: target,
            actions: actions,
            modelID: definition.id
        )
    }

    private func supportsBuiltin(_ action: AgentAction, for definition: RemoteDefinition) -> Bool {
        switch action {
        case .chatGPTDraft: config.defaultVoiceByModel?[definition.id] == nil
        case .codexConversation: supportsCodexControls(definition)
        case .qqMusic: supportsMenuGestures(definition)
        default: true
        }
    }

    var profile: AgentProfile? {
        hasRemote ? profile(for: remoteDefinition.id) : nil
    }

    var profiles: [AgentProfile] {
        hasRemote ? profiles(for: remoteDefinition, app: editingApp) : []
    }

    func profile(for modelID: String) -> AgentProfile {
        let definition = installedModels.first { $0.id == modelID } ?? .empty
        let app = apps(for: definition).first { $0.bundleID == editingBundleID } ?? .finder
        return profile(for: definition, app: app)
    }

    func profile(for definition: RemoteDefinition, app: AppTarget) -> AgentProfile {
        let id = config.activeProfileID(modelID: definition.id, bundleID: app.bundleID)
        let candidates = profiles(for: definition, app: app)
        guard var selected = candidates.first(where: { $0.id == id }) else {
            return defaultProfile(for: definition, target: app)
        }
        if let overrides = selected.overriddenSlots {
            let saved = selected.actions
            selected.actions = defaultProfile(for: definition, target: app).actions
            for slot in overrides {
                selected.actions[slot] = saved[slot]
            }
        }
        if selected.usesModelDefaultVoice == true {
            selected.actions["voice"] = nil
        }
        return selected
    }

    func profiles(for definition: RemoteDefinition, app: AppTarget) -> [AgentProfile] {
        let defaults = defaultProfile(for: definition, target: app)
        let preset = codexPreset(for: definition, app: app, defaults: defaults)
        return [defaults] + [preset].compactMap(\.self) + config.agents.filter {
            $0.modelID == definition.id && $0.target?.bundleID == app.bundleID
                && $0.id != AgentProfile.defaults.id && $0.id != Self.codexPresetID
        }
    }

    private func supportsCodexControls(_ definition: RemoteDefinition) -> Bool {
        isChatGPTEnabled && definition.id == RemoteDefinition.xiaomiID
            && definition.manifest.behavior.nativeDictationKeys.contains("voice")
            && Set(Self.codexPhysicalKeys.values).isSubset(of: definition.actionSlots)
    }

    private func codexPreset(
        for definition: RemoteDefinition,
        app: AppTarget,
        defaults: AgentProfile
    ) -> AgentProfile? {
        guard app.bundleID == AppTarget.chatGPT.bundleID, supportsCodexControls(definition) else { return nil }
        var actions = defaults.actions
        actions["voice"] = .chatGPTDraft
        actions["ok"] = .codexConversation(.sendTranscript)
        actions["back"] = .codexConversation(.discardConfirmation)
        return AgentProfile(
            id: Self.codexPresetID,
            name: L10n.tr("Codex 续聊（实验）"),
            target: app,
            actions: actions,
            modelID: definition.id
        )
    }

    func isCodexPreset(_ profile: AgentProfile) -> Bool {
        profile.id == Self.codexPresetID
    }

    var editingCodexPreset: Bool {
        profile.map(isCodexPreset) == true
    }

    func usesCodexPreset(in context: ForegroundContext?) -> Bool {
        context?.bundleID == AppTarget.chatGPT.bundleID && supportsCodexControls(remoteDefinition)
            && config.activeProfileID(modelID: remoteDefinition.id, bundleID: AppTarget.chatGPT.bundleID) == Self
            .codexPresetID
    }

    func selectProfileID(_ id: String, in updated: inout Configuration, target: AppTarget? = nil) {
        updated.selectProfile(id, modelID: remoteDefinition.id, bundleID: (target ?? editingApp).bundleID)
    }

    func isGlobalSlot(_ slot: String) -> Bool {
        let key: String = if slot.hasSuffix("-double") {
            String(slot.dropLast("-double".count))
        } else if slot.hasSuffix("-long") {
            String(slot.dropLast("-long".count))
        } else {
            slot
        }
        return globalAction(key, definition: remoteDefinition) != nil
    }

    func globalAction(_ slot: String, definition: RemoteDefinition) -> AgentAction? {
        guard definition.actionSlots.contains(slot) else { return nil }
        switch slot {
        case "home": return .openFinder
        case "tv" where definition.manifest.defaults[slot] == .mediaChooser: return .mediaChooser
        default: return nil
        }
    }

    func supportsMenuGestures(_ definition: RemoteDefinition) -> Bool {
        definition.actionSlots.contains("menu-long")
    }

    var defaultVoice: AgentAction? {
        guard hasVoiceKey else { return nil }
        let modelID = remoteDefinition.id
        if let action = config.defaultVoiceByModel?[modelID] {
            return action
        }
        if config.disabledDefaultVoiceModelIDs?.contains(modelID) == true {
            return nil
        }
        return .systemDictation
    }

    var editableVoiceFallback: AgentAction? {
        inheritedVoice(for: editableActions)
    }

    func inheritedVoice(for actions: [String: AgentAction]) -> AgentAction? {
        let action = defaultVoice
        // A new built-in default must not shadow existing app-specific voice gestures.
        if action == .systemDictation, actions["voice-double"] != nil || actions["voice-long"] != nil {
            return nil
        }
        return action
    }

    @discardableResult
    func setDefaultVoice(_ action: AgentAction?) -> Bool {
        guard hasVoiceKey else { return false }
        if let action, action != .systemDictation {
            guard case let .voiceShortcut(.macOS, shortcut) = action, shortcut.isVoiceCombination else { return false }
        }
        let modelID = remoteDefinition.id
        var updated = config
        var voices = updated.defaultVoiceByModel ?? [:]
        voices[modelID] = action == .systemDictation ? nil : action
        updated.defaultVoiceByModel = voices.isEmpty ? nil : voices
        var disabled = Set(updated.disabledDefaultVoiceModelIDs ?? [])
        if action == nil {
            disabled.insert(modelID)
        } else {
            disabled.remove(modelID)
        }
        updated.disabledDefaultVoiceModelIDs = disabled.isEmpty ? nil : disabled.sorted()
        guard save(updated) else { return false }
        cancelDictation()
        messages.feedback = nil
        messages.error = nil
        updateCapture()
        return true
    }
}
