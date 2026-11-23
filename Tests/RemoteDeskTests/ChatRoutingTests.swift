import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

@Test @MainActor
func codexPresetIsOptInAndUsesNativeF5AndOnlyTheDedicatedSendControl() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    let session = CodexConversationFixture()
    let access = CodexConversationControl.Access(session: { _ in session }, scroll: { _, _ in nil })
    let model = fixture.model(in: folder, codexAccess: access)
    model.selectEditingApp(.chatGPT)
    let preset = try #require(model.profiles.first(where: model.isCodexPreset))
    #expect(model.profile?.id == AgentProfile.defaults.id)
    #expect(preset.actions["ok"] == .codexConversation(.sendTranscript))
    try #require(model.selectProfile(preset.id))
    #expect(fixture.preservesNativeF5)
    model.setAction(.shortcut(AgentProfile.sendDraft), for: "ok")
    #expect(!model.hasConfigurationChanges)

    fixture.send(0x3E, down: true)
    let baselineReads = session.reads
    try #require(baselineReads == 1, "Voice down must observe the empty composer")
    session.observation = .recording
    await waitForRouting(timeout: .seconds(10)) { session.reads > baselineReads }
    try #require(session.reads > baselineReads, "The recording must be observed before release")
    session.observation = .transcribing
    fixture.send(0x3E, down: false)
    fixture.tap(0x28)
    #expect(session.sent.isEmpty)
    session.observation = .ready("Only this transcript")
    model.pressVirtualKey("ok")
    #expect(session.sent.isEmpty)
    fixture.tap(0x28)
    fixture.tap(0x28)
    #expect(session.sent == ["Only this transcript"])
    #expect(fixture.executed.isEmpty)
    #expect(fixture.voice.isEmpty)

    let reopened = fixture.model(in: folder, codexAccess: access)
    reopened.selectEditingApp(.chatGPT)
    #expect(reopened.profile?.id == preset.id)
    reopened.selectEditingApp(.finder)
    #expect(!reopened.profiles.contains(where: reopened.isCodexPreset))
}

@Test(arguments: ["return", "same-window conversation change", "approval", "pause", "capture lost",
                  "uncaptured center", "endpoint closed", "disconnect"])
@MainActor
func codexPresetCancelsDraftWithoutSynthesizingEnterOrEscape(_ interruption: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    let session = CodexConversationFixture()
    let model = fixture.model(in: folder, codexAccess: .init(session: { _ in session }, scroll: { _, _ in nil }))
    model.selectEditingApp(.chatGPT)
    let preset = try #require(model.profiles.first(where: model.isCodexPreset))
    try #require(model.selectProfile(preset.id))
    fixture.send(0x3E, down: true)
    let baselineReads = session.reads
    try #require(baselineReads == 1)
    session.observation = .recording
    await waitForRouting(timeout: .seconds(10)) { session.reads > baselineReads }
    try #require(session.reads > baselineReads)
    session.observation = .transcribing
    fixture.send(0x3E, down: false)
    session.observation = .ready("Draft")
    let releasedReads = session.reads
    await waitForRouting(timeout: .seconds(10)) { session.reads > releasedReads }
    try #require(session.reads > releasedReads)

    switch interruption {
    case "return": fixture.tap(0xF1)
    case "same-window conversation change", "approval":
        session.observation = nil // AX cannot confirm the same usable composer anymore.
        let armedReads = session.reads
        await waitForRouting(timeout: .seconds(10)) { session.reads > armedReads }
        try #require(session.reads > armedReads)
        session.observation = .ready("Draft")
    case "pause":
        model.isEnabled = false
        model.isEnabled = true
    case "capture lost": fixture.onKeyboardCapture(false)
    case "uncaptured center": fixture.captured = false
    case "endpoint closed": fixture.onEvent(fixture.device, .endpointClosed(fixture.origin.endpoint))
    case "disconnect":
        fixture.onDevices([])
        fixture.onDevices([fixture.device])
    default: Issue.record("Missing interruption")
    }

    fixture.tap(0x28)
    #expect(session.sent.isEmpty)
    #expect(fixture.executed.isEmpty)
    #expect(fixture.voice.isEmpty)
    if interruption == "uncaptured center" {
        #expect(model.feedback == L10n.tr("无法接管遥控器按键，macOS 仍可能收到原生按键。"))
    }
}

@Test(arguments: [false, true]) @MainActor
func chatGPTScrollsImmediatelyRepeatsWhileHeldAndDoesNotLeakIntoOtherApps(experimental: Bool) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    var scrolled: [CodexConversationCommand] = []
    let access = CodexConversationControl.Access(session: { _ in nil }, scroll: { _, command in
        {
            scrolled.append(command)
            return true
        }
    })
    let model = fixture.model(in: folder, codexAccess: access)
    model.selectEditingApp(.chatGPT)
    if experimental {
        let preset = try #require(model.profiles.first(where: model.isCodexPreset))
        try #require(model.selectProfile(preset.id))
    }
    fixture.send(0x52, down: true)
    #expect(scrolled == [.scrollUp])
    await waitForRouting { scrolled.count >= 2 }
    fixture.send(0x52, down: false)
    let afterRelease = scrolled.count
    try await Task.sleep(for: .milliseconds(170))
    #expect(scrolled.count == afterRelease)
    fixture.tap(0x51)
    #expect(scrolled.last == .scrollDown)

    fixture.focus = .init(bundleID: "com.tencent.xinWeChat", pid: 15)
    model.foregroundChanged()
    #expect(fixture.keyboardCapture == navigationWithVoice)
    fixture.tap(0x52)
    fixture.tap(0x28)
    #expect(!model.isRunning)
    #expect(fixture.executed.isEmpty)
    #expect(scrolled.count == afterRelease + 1)
}

@Test(arguments: [false, true]) @MainActor
func defaultChatGPTKeepsNativeF5AndDeliversPlainReturnOnce(captured: Bool) async {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    fixture.captured = captured
    let model = fixture.model(in: folder, codexAccess: .init(session: { _ in
        Issue.record("The default profile should leave dictation to ChatGPT")
        return nil
    }, scroll: { _, _ in nil }))
    model.selectEditingApp(.chatGPT)
    #expect(fixture.preservesNativeF5)
    fixture.tap(0x3E)
    fixture.tap(0x28)
    if captured {
        await waitForRouting { fixture.executed.count == 1 }
        #expect(fixture.executed.first?.0 == .foregroundKey(.init(keyCode: 36, modifiers: [], keyName: "Return")))
        #expect(fixture.executed.first?.1 == AppTarget.chatGPT.bundleID)
    } else {
        await Task.yield()
        #expect(fixture.executed.isEmpty)
    }
    #expect(fixture.voice.isEmpty)
}

@Test @MainActor
func chatGPTScrollingSurvivesSavingACustomProfileAndLeavesOtherGesturesAvailable() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    var scrolled: [CodexConversationCommand] = []
    let access = CodexConversationControl.Access(session: { _ in nil }, scroll: { _, command in
        {
            scrolled.append(command)
            return true
        }
    })
    let model = fixture.model(in: folder, codexAccess: access)
    model.selectEditingApp(.chatGPT)
    model.setAction(.shortcut(AgentProfile.newChat), for: "up-double")
    try #require(model.saveConfigurationChanges(as: "ChatGPT with double tap"))

    let reopened = fixture.model(in: folder, codexAccess: access)
    reopened.selectEditingApp(.chatGPT)
    #expect(reopened.profile?.name == "ChatGPT with double tap")
    fixture.tap(0x52)
    await waitForRouting(timeout: .seconds(10)) { !scrolled.isEmpty }
    try #require(scrolled == [.scrollUp])
    fixture.doubleTap(0x52)
    await waitForRouting(timeout: .seconds(10)) { fixture.executed.count == 1 }
    #expect(fixture.executed.first?.0 == .shortcut(AgentProfile.newChat))
    #expect(scrolled == [.scrollUp])
}

@Test @MainActor
func chatGPTUsesNativeF5UntilAnAppVoiceBindingIsSaved() {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus.textFocus.kind = .editable
    let model = fixture.model(in: folder)
    let shortcut = KeyboardShortcut(keyCode: 8, modifiers: [.control, .option], keyName: "C")
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    fixture.focus.textFocus.kind = .editable
    model.foregroundChanged()
    #expect(fixture.preservesNativeF5)
    fixture.tap(0x3E)
    #expect(fixture.voice.isEmpty)
    #expect(fixture.systemDictationTargets.isEmpty)
    #expect(model.feedback == L10n.tr("已保留原生 F5，请在 ChatGPT 确认听写。"))

    model.selectEditingApp(.chatGPT)
    model.setAction(.voiceShortcut(.macOS, shortcut), for: "voice")
    #expect(fixture.preservesNativeF5)
    #expect(model.saveConfigurationChanges(as: "ChatGPT System Dictation"))
    #expect(!fixture.preservesNativeF5)
    fixture.tap(0x3E)
    #expect(fixture.voice.map(\.1) == [true, false])
    #expect(fixture.voice.allSatisfy { $0.0 == shortcut })
}

@Test @MainActor
func generalVoiceWorksInChatGPTUntilAnExplicitChatGPTBindingTakesPrecedence() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus.textFocus.kind = .editable
    let model = fixture.model(in: folder)
    let shortcut = KeyboardShortcut(keyCode: 8, modifiers: [.control, .option], keyName: "C")
    #expect(!model.setDefaultVoice(.voiceShortcut(.weType, shortcut)))
    try #require(model.setDefaultVoice(.voiceShortcut(.macOS, shortcut)))
    fixture.tap(0x3E)
    #expect(fixture.voice.map(\.1) == [true, false])
    #expect(fixture.voice.allSatisfy { $0.0 == shortcut })

    fixture.captured = false
    fixture.tap(0x3E)
    #expect(fixture.voice.count == 2)
    fixture.captured = true
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    fixture.focus.textFocus.kind = .editable
    model.foregroundChanged()
    #expect(!fixture.preservesNativeF5)
    fixture.tap(0x3E)
    #expect(fixture.voice.map(\.1) == [true, false, true, false])

    model.selectEditingApp(.chatGPT)
    model.setAction(.chatGPTDraft, for: "voice")
    try #require(model.saveConfigurationChanges(as: "ChatGPT Dictation"))
    #expect(fixture.preservesNativeF5)
    fixture.tap(0x3E)
    #expect(fixture.voice.count == 4)

    let disabled = fixture.model(in: folder, isChatGPTEnabled: false)
    disabled.selectEditingApp(.chatGPT)
    #expect(disabled.editableActions["voice"] == .chatGPTDraft)
    #expect(!fixture.preservesNativeF5)
    #expect(fixture.keyboardCapture == navigationWithVoice)
    fixture.tap(0x3E)
    // With the ChatGPT integration disabled, the app behaves like any unconfigured
    // app: the default voice shortcut still serves the focused text field.
    #expect(fixture.voice.map(\.1) == [true, false, true, false, true, false])
    #expect(fixture.voice.allSatisfy { $0.0 == shortcut })
}

@Test(arguments: [1, 2]) @MainActor
func legacyChatGPTArchiveKeepsItsOriginalTarget(version: Int) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    let url = folder.appending(path: "legacy.json")
    let shortcut = AgentAction.shortcut(AgentProfile.newChat)
    let actions = try JSONEncoder().encode(["ok": shortcut])
    let actionsJSON = try #require(String(bytes: actions, encoding: .utf8))
    let modelField = version == 2 ? "\"modelID\":\"xiaomi-2-pro\"," : ""
    let oldArchive = """
    {"version":\(version),\(modelField)"name":"My ChatGPT","actions":\(actionsJSON)}
    """
    try Data(oldArchive.utf8).write(to: url)
    try #require(model.editingApp == .finder)
    try #require(try model.importProfile(ProfileArchive.read(from: url), as: "My ChatGPT", discardingDraft: false))
    #expect(model.profile?.target?.bundleID == AppTarget.chatGPT.bundleID)
}
