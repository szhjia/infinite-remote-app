import Foundation
import RemoteCore

extension RemoteModel {
    private func configuredApp(in context: ForegroundContext?) -> AppTarget? {
        guard let context, isChatGPTEnabled || context.bundleID != AppTarget.chatGPT.bundleID else { return nil }
        return apps.first { $0.bundleID == context.bundleID }
    }

    func usesConfiguredRouting(in context: ForegroundContext?) -> Bool {
        context?.pid == ProcessInfo.processInfo.processIdentifier || configuredApp(in: context) != nil
    }

    func runtimeAction(_ slot: String, context: ForegroundContext?) -> AgentAction? {
        if let global = globalAction(slot, definition: remoteDefinition) {
            return global
        }
        guard let app = configuredApp(in: context), let context else {
            return unconfiguredAction(slot)
        }
        let selected = profile(for: remoteDefinition, app: app)
        if slot == "voice", selected.usesModelDefaultVoice == true {
            return inheritedVoice(for: selected.actions)
        }
        if selected.overriddenSlots?.contains(slot) == true {
            return selected.actions[slot]
        }
        let mapping = BuiltinAppMapping.all.first { $0.target.bundleID == app.bundleID }
        if let mapping, adaptsNavigation(slot, profile: selected, app: app) {
            if context.textFocus.kind != .other {
                return GenericNavigation.action(slot)
            }
            if let page = context.videoPage, page.controls(slot) {
                return page.actions[slot]
            }
            if (!mapping.pages.isEmpty && context.videoPage?.playback != true)
                || (NativePlayer.bundleIDs.contains(app.bundleID) && !context.nativePlayback) {
                return GenericNavigation.action(slot)
            }
        }
        return mappedAction(slot, actions: selected.actions, for: app, mapping: mapping, context: context)
    }

    private func adaptsNavigation(_ slot: String, profile: AgentProfile, app: AppTarget) -> Bool {
        guard profile.id == AgentProfile.defaults.id || profile.overriddenSlots != nil,
              app.bundleID != AppTarget.finder.bundleID,
              app.bundleID != AppTarget.chatGPT.bundleID else { return false }
        let key = String(slot.prefix { $0 != "-" })
        return GenericNavigation.arrows.contains(key) || ["ok", "back", "menu"].contains(key)
    }

    private func mappedAction(
        _ slot: String,
        actions: [String: AgentAction],
        for app: AppTarget,
        mapping: BuiltinAppMapping?,
        context: ForegroundContext
    ) -> AgentAction? {
        let usesQQMenu = app.bundleID == QQMusicNavigation.bundleID && supportsMenuGestures(remoteDefinition)
            && actions["menu"] == .qqMusic(.menu)
        if usesQQMenu, qqMusic.area(in: context) != nil, let mapping {
            let key = String(slot.prefix { $0 != "-" })
            if mapping.browsing[key] != nil {
                return mapping.browsing[slot]
            }
        }
        if case .qqMusic = actions[slot], !usesQQMenu {
            return remoteDefinition.manifest.defaults[slot]
        }
        return actions[slot] ?? (slot == "voice" ? inheritedVoice(for: actions) : nil)
    }

    private func unconfiguredAction(_ slot: String) -> AgentAction? {
        if let action = GenericNavigation.action(slot) {
            return action
        }
        if slot == "menu" {
            return nil
        }
        if slot == "voice" {
            return defaultVoice
        }
        switch remoteDefinition.manifest.defaults[slot] {
        case .shortcut, .dictation, .openApp, .chatBar, .nextAgent: return nil
        default: return remoteDefinition.manifest.defaults[slot]
        }
    }
}
