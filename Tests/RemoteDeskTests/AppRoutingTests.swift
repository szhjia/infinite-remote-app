import AppKit
import Foundation
import RemoteCore
import Testing
@testable import RemoteDesk

private let navigationWithoutVoice = RemoteKeyboardCapture.navigation([0x35, 0x4A, 0x4F, 0x50, 0x51, 0x52, 0x66])
private let navigationWithVoice = RemoteKeyboardCapture.navigation([0x35, 0x3E, 0x4A, 0x4F, 0x50, 0x51, 0x52, 0x66])

@MainActor
private final class RoutingFixture: RemoteInputSource {
    var onDevices: ([DeviceID]) -> Void = { _ in }
    var onMonitorState: (InputMonitorState) -> Void = { _ in }
    var onEvent: (DeviceID, RemoteInputEvent) -> Void = { _, _ in }
    var onAmbiguousDevices: (Set<DeviceID>) -> Void = { _ in }
    var onKeyboardCapture: (Bool) -> Void = { _ in }
    var selectedDevice: DeviceID?
    var additionalCapturedOrigins: Set<RemoteInputOrigin> = []
    var captured = true
    var keyboardCapture: RemoteKeyboardCapture = .off
    var accessibilityAllowed = true
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Test 2 Pro")
    let origin = RemoteInputOrigin(endpoint: 3, cookie: 4)
    var focus = ForegroundContext(bundleID: AppTarget.finder.bundleID, pid: 11)
    var executed: [(AgentAction, String?)] = []
    private var gestureTime: ContinuousClock.Instant?
    var voice: [(KeyboardShortcut, Bool)] = []
    var shortcutEdges: [(shortcut: KeyboardShortcut, down: Bool, pid: pid_t)] = []
    var systemDictationTargets: [Int32] = []
    var dictationHandler: ((ForegroundContext) throws -> SystemDictation.Outcome)?
    var systemDictationOutcome = SystemDictation.Outcome.requested
    var systemDictationFailure: SystemDictation.Failure?
    var microphoneBluetoothAuthorized = true
    var microphoneLoopbackAvailable = true

    func refresh() -> InputMonitorState {
        onDevices([device])
        return .listening
    }

    func captures(_ input: InputCode, from source: RemoteInputOrigin?) -> Bool {
        captured && (source == origin || source.map(additionalCapturedOrigins.contains) == true) && !(preservesNativeF5 && input.isKeyboardF5)
            && (keyboardCapture.takesOverKeyboard || keyboardCapture.maps(input))
    }

    func send(_ usage: Int, down: Bool) {
        let code = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: usage, report: 1, value: 1)
        onEvent(device, down ? .pressed(code, origin: origin) : .released(code, origin: origin))
    }

    func tap(_ usage: Int) {
        let previous = gestureTime
        gestureTime = previous ?? .now
        defer { gestureTime = previous }
        send(usage, down: true)
        send(usage, down: false)
    }

    func doubleTap(_ usage: Int) {
        gestureTime = .now
        defer { gestureTime = nil }
        tap(usage)
        tap(usage)
    }

    func model(in folder: URL, finderViewSupported: Bool = true, isChatGPTEnabled: Bool = true,
               powerHoldDelay: Duration = .milliseconds(45), doubleClickDelay: Duration = .milliseconds(60),
               codexAccess: CodexConversationControl.Access = .system,
               qqMusic: QQMusicNavigation = QQMusicNavigation()) -> RemoteModel {
        seedInstalledLegacyModel(in: folder.appending(path: "RemoteModels"))
        let model = RemoteModel(hid: self, storeURL: folder.appending(path: "configuration.json"),
                                permissions: .init(postEvents: { true }, accessibility: { self.accessibilityAllowed }),
                                powerHoldDelay: powerHoldDelay, doubleClickDelay: doubleClickDelay,
                                gestureNow: { self.gestureTime ?? .now },
                                foreground: { self.focus },
                                isChatGPTEnabled: isChatGPTEnabled,
                                finderSupportsNavigation: { _ in finderViewSupported },
                                startSystemDictation: { context in
                                    self.systemDictationTargets.append(context.pid)
                                    if let failure = self.systemDictationFailure { throw failure }
                                    return try self.dictationHandler?(context) ?? self.systemDictationOutcome
                                },
                                postVoice: { self.voice.append(($0, $1)) },
                                postShortcutEdge: { self.shortcutEdges.append(($0, $1, $2)) },
                                qqMusic: qqMusic,
                                microphoneRequirements: .init(bluetoothAuthorized: { self.microphoneBluetoothAuthorized },
                                                              loopbackAvailable: { self.microphoneLoopbackAvailable }),
                                codexAccess: codexAccess,
                                runVideo: { command, context, current in
                                    try await Task.sleep(for: .milliseconds(10))
                                    guard context.sameRoute(as: current()) else { throw AgentRunner.Failure.focusChanged }
                                    self.executed.append((.videoNavigation(command), context.bundleID))
                                },
                                runAction: { self.executed.append(($0, $1?.bundleID)) })
        model.refreshPermissions()
        return model
    }
}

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
        { scrolled.append(command); return true }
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
func defaultChatGPTKeepsNativeF5AndDeliversPlainReturnOnce(captured: Bool) async throws {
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
        { scrolled.append(command); return true }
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
func finderBackSendsEscapeEvenWhenAMenuObscuresTheBrowserView() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder, finderViewSupported: false)

    #expect(model.editableActions["back"] == .finder(.escape))
    fixture.tap(0xF1)
    await waitForRouting { fixture.executed.count == 1 }
    #expect(fixture.executed.map(\.0) == [.finder(.escape)])
    #expect(fixture.executed.first?.1 == AppTarget.finder.bundleID)
}

@Test @MainActor
func foregroundRoutingIsIndependentFromEditingAndIgnoresUnverifiedNativeGestures() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    // This scenario exercises routing across real model lookups and saves. Use the
    // production gesture window so machine speed does not turn a tap into a hold.
    let doubleClickDelay: Duration = .milliseconds(300)
    let model = fixture.model(in: folder, powerHoldDelay: .milliseconds(600), doubleClickDelay: doubleClickDelay)
    let other = AppTarget(bundleID: "example.editor")
    let shortcut = KeyboardShortcut(keyCode: 15, modifiers: [.command], keyName: "R")
    #expect(model.apps.prefix(2).map(\.bundleID) == [AppTarget.finder.bundleID, AppTarget.chatGPT.bundleID])
    #expect(model.addApp(other))
    model.setAction(.shortcut(shortcut), for: "ok")
    #expect(model.saveConfigurationChanges(as: "Editor"))

    fixture.doubleTap(0x28)
    await waitForRouting { fixture.executed.count == 1 }
    #expect(fixture.executed.map(\.0) == [.finder(.contextMenu)])
    #expect(fixture.executed.first?.1 == AppTarget.finder.bundleID)

    fixture.captured = false
    fixture.doubleTap(0x28)
    #expect(model.feedback == L10n.tr("当前设备无法可靠改绑，已保留原生按键。"))
    try await Task.sleep(for: doubleClickDelay + .milliseconds(50))
    #expect(fixture.executed.count == 1)

    fixture.captured = true
    fixture.tap(0x28) // pending Finder single
    fixture.focus = .init(bundleID: other.bundleID, pid: 12)
    model.foregroundChanged()
    fixture.tap(0x28)
    await waitForRouting { fixture.executed.count == 2 }
    try await Task.sleep(for: doubleClickDelay + .milliseconds(50))
    #expect(fixture.executed.map(\.0) == [.finder(.contextMenu), .shortcut(shortcut)])
    #expect(fixture.executed.last?.1 == other.bundleID)

    fixture.focus = .init(bundleID: "example.unconfigured", pid: 13)
    fixture.tap(0x4A)
    await waitForRouting { fixture.executed.count == 3 }
    #expect(fixture.executed.last?.0 == .openFinder)
    #expect(fixture.executed.last?.1 == nil)
    let reopened = fixture.model(in: folder)
    #expect(reopened.addApp(other))
    #expect(reopened.profile?.actions["ok"] == .shortcut(shortcut))
    #expect(reopened.apps.filter { $0.bundleID == other.bundleID }.count == 1)
}

@Test @MainActor
func unconfiguredForegroundKeepsNativeKeysAndReservesHomeAndPower() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    let qq = AppTarget(bundleID: "com.tencent.qq")
    #expect(fixture.keyboardCapture == .full)
    fixture.focus = .init(bundleID: qq.bundleID, pid: 12)
    model.foregroundChanged()
    #expect(fixture.keyboardCapture == navigationWithVoice)
    model.onSwitchApps = { Issue.record("Menu should follow native delivery") }
    var chooser = 0
    model.onShowMedia = { chooser += 1 }
    for usage in [0x28, 0xF1, 0x80, 0x81, 0x65, 0x35] {
        fixture.tap(usage)
        #expect(!model.isRunning)
    }
    #expect(fixture.executed.isEmpty)
    #expect(fixture.voice.isEmpty)
    #expect(chooser == 1)
    // The physical voice key keeps its app-level route so the default macOS dictation
    // can serve any text field; its native F5 is held back from macOS.
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets == [12])
    #expect(fixture.voice.isEmpty)

    fixture.tap(0x4A)
    await waitForRouting { fixture.executed.count == 1 && !model.isRunning }
    #expect(fixture.executed.map(\.0) == [.openFinder])
    fixture.tap(0x66)
    await waitForRouting { fixture.executed.count == 2 && !model.isRunning }
    #expect(fixture.executed.last?.0 == .toggleDisplays)
    fixture.send(0x66, down: true)
    await waitForRouting { fixture.executed.count == 3 && !model.isRunning }
    fixture.send(0x66, down: false)
    #expect(fixture.executed.map(\.0) == [.openFinder, .toggleDisplays, .lockScreen])

    try #require(model.addApp(qq))
    #expect(fixture.keyboardCapture == .full)
    fixture.tap(0x28)
    await waitForRouting { fixture.executed.count == 4 && !model.isRunning }
    #expect(fixture.executed.last?.0 == AgentProfile.defaults.actions["ok"])
    #expect(fixture.executed.last?.1 == qq.bundleID)
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets == [12, 12])

    fixture.focus = .init(bundleID: "example.unconfigured", pid: 13)
    model.foregroundChanged()
    #expect(fixture.keyboardCapture == navigationWithVoice)
    model.setDiagnosing(true)
    #expect(fixture.keyboardCapture == .off)
    model.setDiagnosing(false)
    #expect(fixture.keyboardCapture == navigationWithVoice)
}

@Test @MainActor
func unconfiguredVoiceFollowsDefaultVoiceStateCaptureAndFailures() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    fixture.focus = .init(bundleID: "com.tencent.xinWeChat", pid: 15)
    model.foregroundChanged()
    #expect(fixture.keyboardCapture == navigationWithVoice)

    // Capture loss keeps the native F5 press instead of the menu-bar trigger.
    fixture.captured = false
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets.isEmpty)
    #expect(model.feedback == L10n.tr("当前设备无法可靠改绑，已保留原生按键。"))
    fixture.captured = true

    // A missing text field surfaces the system-dictation guidance instead of silence.
    fixture.systemDictationFailure = .textInputRequired
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets == [15])
    #expect(model.error == SystemDictation.Failure.textInputRequired.localizedDescription)
    fixture.systemDictationFailure = nil

    // A blocked remote microphone must not block the dictation trigger itself.
    fixture.microphoneBluetoothAuthorized = false
    fixture.systemDictationOutcome = .alreadyActive
    model.refreshPermissions()
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets == [15, 15])
    #expect(model.error == nil)
    #expect(model.feedback?.contains(L10n.tr("macOS 正在听写。")) == true)
    #expect(model.feedback?.contains(L10n.tr("遥控器麦克风需要蓝牙权限。")) == true)
    fixture.systemDictationOutcome = .requested
    fixture.microphoneBluetoothAuthorized = true
    model.refreshPermissions()

    // Disabling default voice releases F5 while keeping navigation capture.
    try #require(model.setDefaultVoice(nil))
    #expect(fixture.keyboardCapture == navigationWithoutVoice)
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets == [15, 15])
    #expect(fixture.voice.isEmpty)

    // Re-enabling routes the voice key through the app again.
    try #require(model.setDefaultVoice(.systemDictation))
    #expect(fixture.keyboardCapture == navigationWithVoice)
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets == [15, 15, 15])
    #expect(fixture.voice.isEmpty)
}

@Test @MainActor
func xiaomiMenuUsesTheForegroundAppsSavedAction() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let iqiyi = AppTarget(bundleID: "com.iqiyi.player")
    fixture.focus = .init(bundleID: iqiyi.bundleID, pid: 12)
    let model = fixture.model(in: folder)
    model.selectEditingApp(iqiyi)
    var chooserOpens = 0
    model.onSwitchApps = { chooserOpens += 1 }
    #expect(!model.isGlobalSlot("menu"))
    #expect(!model.isGlobalSlot("menu-long"))
    fixture.tap(0x65)
    #expect(chooserOpens == 0)
    #expect(fixture.executed.isEmpty)

    let shortcut = AgentAction.shortcut(.init(keyCode: 49, modifiers: [], keyName: "Space"))
    model.setAction(shortcut, for: "menu")
    try #require(model.saveConfigurationChanges(as: "爱奇艺遥控"))
    fixture.tap(0x65)
    await waitForRouting { fixture.executed.count == 1 && !model.isRunning }
    #expect(fixture.executed.first?.0 == shortcut)
    #expect(fixture.executed.first?.1 == iqiyi.bundleID)
    #expect(chooserOpens == 0)

    fixture.focus = .init(bundleID: AppTarget.finder.bundleID, pid: 11)
    model.foregroundChanged()
    fixture.tap(0x65)
    #expect(chooserOpens == 1)
}

@Test func inheritedXiaomiMenuDoesNotBecomeAnAppBindingDuringUpgrade() throws {
    var old = Configuration()
    old.version = 12
    old.agents = [
        .init(name: "爱奇艺", target: .init(bundleID: "com.iqiyi.player"),
              actions: ["menu": .appSwitcher, "ok": .openApp], modelID: "xiaomi-2-pro"),
        .init(name: "QQ 音乐", target: .init(bundleID: "com.tencent.QQMusicMac"),
              actions: ["menu": .qqMusic(.menu), "menu-long": .appSwitcher], modelID: "xiaomi-2-pro")
    ]
    old.upgradeLegacy()
    #expect(old.version == Configuration.currentVersion)
    #expect(old.agents[0].actions == ["ok": .openApp])
    #expect(old.agents[1].actions == ["menu": .qqMusic(.menu), "menu-long": .appSwitcher])
}

@Test(arguments: ["com.apple.Music", "com.netease.163music", "com.tencent.QQMusicMac"]) @MainActor
func musicAppsUseBundledShortcutsAndKeepSavedOverrides(bundleID: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let music = AppTarget(bundleID: bundleID)
    fixture.focus = .init(bundleID: music.bundleID, pid: 12)
    let model = fixture.model(in: folder)
    let playPause = KeyboardShortcut(keyCode: 49, modifiers: [], keyName: "Space")
    let previous = KeyboardShortcut(keyCode: 123, modifiers: [.command], keyName: "←")
    let next = KeyboardShortcut(keyCode: 124, modifiers: [.command], keyName: "→")
    let seekModifiers: Set<KeyboardShortcut.Modifier> = switch bundleID {
    case "com.apple.Music": [.option, .command]
    case "com.tencent.QQMusicMac": [.shift, .command]
    default: [.command]
    }
    let rewind = KeyboardShortcut(keyCode: 123, modifiers: seekModifiers, keyName: "←")
    let advance = KeyboardShortcut(keyCode: 124, modifiers: seekModifiers, keyName: "→")
    let louder = KeyboardShortcut(keyCode: 126, modifiers: [.command], keyName: "↑")
    let quieter = KeyboardShortcut(keyCode: 125, modifiers: [.command], keyName: "↓")
    #expect(model.apps.contains(music))
    #expect(model.config.addedAppsByModel == nil)
    #expect(fixture.keyboardCapture == .full)

    var taps: [(Int, AgentAction)] = [(0x28, .shortcut(playPause)), (0x50, .shortcut(rewind)), (0x4F, .shortcut(advance))]
    if bundleID == "com.netease.163music" {
        let up = try #require(AgentProfile.defaults.actions["up"])
        let down = try #require(AgentProfile.defaults.actions["down"])
        taps += [(0x52, up), (0x51, down)]
    } else if bundleID == "com.apple.Music" {
        taps += [(0x52, .shortcut(louder)), (0x51, .shortcut(quieter))]
    }
    for (index, (usage, _)) in taps.enumerated() {
        fixture.tap(usage)
        await waitForRouting { fixture.executed.count == index + 1 && !model.isRunning }
    }
    #expect(fixture.executed.map(\.0) == taps.map(\.1))
    if bundleID != "com.netease.163music" {
        fixture.doubleTap(0x50)
        await waitForRouting { fixture.executed.count == taps.count + 1 && !model.isRunning }
        fixture.doubleTap(0x4F)
        await waitForRouting { fixture.executed.count == taps.count + 2 && !model.isRunning }
        #expect(fixture.executed.dropFirst(taps.count).map(\.0) == [.shortcut(previous), .shortcut(next)])
    }
    if bundleID == "com.apple.Music" {
        let album = KeyboardShortcut(keyCode: 124, modifiers: [.option], keyName: "→")
        fixture.doubleTap(0x52)
        await waitForRouting { fixture.executed.count == 8 && !model.isRunning }
        #expect(fixture.executed.last?.0 == .shortcut(album))
        let chapter = KeyboardShortcut(keyCode: 124, modifiers: [.shift, .command], keyName: "→")
        fixture.send(0x4F, down: true)
        await waitForRouting { fixture.executed.count == 9 && !model.isRunning }
        fixture.send(0x4F, down: false)
        #expect(fixture.executed.last?.0 == .shortcut(chapter))
        let minimum = KeyboardShortcut(keyCode: 125, modifiers: [.shift, .command], keyName: "↓")
        fixture.send(0x51, down: true)
        await waitForRouting { fixture.executed.count == 10 && !model.isRunning }
        fixture.send(0x51, down: false)
        #expect(fixture.executed.last?.0 == .shortcut(minimum))
        let locateTrack = KeyboardShortcut(keyCode: 37, modifiers: [.command], keyName: "L")
        fixture.send(0x28, down: true)
        await waitForRouting { fixture.executed.count == 11 && !model.isRunning }
        fixture.send(0x28, down: false)
        #expect(fixture.executed.dropFirst(10).map(\.0) == [.shortcut(locateTrack)])
        #expect(fixture.shortcutEdges.isEmpty)
    }
    #expect(fixture.executed.allSatisfy { $0.1 == music.bundleID })

    let expectedCount = fixture.executed.count
    fixture.captured = false
    fixture.tap(0x28)
    #expect(!model.isRunning)
    #expect(fixture.executed.count == expectedCount)
    fixture.captured = true

    let custom = KeyboardShortcut(keyCode: 15, modifiers: [.command], keyName: "R")
    model.selectEditingApp(music)
    #expect(model.editableActions["ok"] == .shortcut(playPause))
    model.setAction(.shortcut(custom), for: "ok")
    try #require(model.saveConfigurationChanges(as: "My Player"))
    let reopened = fixture.model(in: folder)
    fixture.tap(0x28)
    await waitForRouting { fixture.executed.count == expectedCount + 1 && !reopened.isRunning }
    #expect(fixture.executed.last?.0 == .shortcut(custom))

    fixture.focus = .init(bundleID: "com.tencent.qq", pid: 13)
    reopened.foregroundChanged()
    #expect(fixture.keyboardCapture == navigationWithVoice)
    fixture.tap(0x28)
    #expect(!reopened.isRunning)
    #expect(fixture.executed.count == expectedCount + 1)
}

@Test @MainActor
func qqMusicMenuBrowsesPlaylistsAndBackReturnsToTheTrackBeforeLeaving() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: QQMusicNavigation.bundleID, pid: 12)
    var steps: [String] = []
    var highlightedAreas: [QQMusicNavigation.Area] = []
    var chooser = 0
    let navigation = QQMusicNavigation(access: .init(focus: { area, _ in
        steps.append(area == .sidebar ? "sidebar" : "tracks")
        return true
    }, move: { up, _ in
        steps.append(up ? "up" : "down")
    }, playSelection: { _ in
        steps.append("play")
    }, escape: { _ in
        steps.append("escape")
    }, selectionFrame: { area, _ in
        highlightedAreas.append(area)
        return nil
    }), monitorsUserInput: false)
    let model = fixture.model(in: folder, qqMusic: navigation)
    model.onSwitchApps = { chooser += 1 }
    model.selectEditingApp(.init(bundleID: QQMusicNavigation.bundleID))
    #expect(model.editableActions["menu"] == .qqMusic(.menu))
    #expect(model.editableActions["menu-long"] == .appSwitcher)

    fixture.tap(0x4F) // A pending playback seek must be dropped on entering the sidebar.
    fixture.tap(0x65)
    #expect(navigation.area(in: fixture.focus) == .sidebar)
    #expect(chooser == 0)
    fixture.tap(0x51)
    fixture.tap(0x28)
    #expect(navigation.area(in: fixture.focus) == .tracks)
    fixture.doubleTap(0x4F)
    fixture.send(0x51, down: true)
    await waitForRouting(timeout: .seconds(10)) { steps.filter { $0 == "down" }.count >= 3 }
    fixture.send(0x51, down: false)
    let releasedSteps = steps
    try await Task.sleep(for: .milliseconds(180))
    await waitForRouting { highlightedAreas.last == .tracks }
    #expect(steps == releasedSteps)
    #expect(steps.prefix(3) == ["sidebar", "down", "tracks"])
    #expect(steps.filter { $0 == "down" }.count >= 3)
    #expect(highlightedAreas.last == .tracks)
    #expect(fixture.executed.isEmpty)

    fixture.tap(0x28)
    #expect(steps.last == "play")
    #expect(navigation.area(in: fixture.focus) == nil)
    fixture.tap(0xF1)
    fixture.tap(0xF1)
    fixture.tap(0xF1)
    #expect(steps.suffix(3) == ["play", "tracks", "sidebar"])
    #expect(!navigation.hasSession)
    fixture.tap(0x28)
    await waitForRouting { fixture.executed.count == 1 && !model.isRunning }
    #expect(fixture.executed.last?.0 == .shortcut(.init(keyCode: 49, modifiers: [], keyName: "Space")))

    fixture.send(0x65, down: true)
    await waitForRouting(timeout: .seconds(10)) { chooser == 1 }
    fixture.send(0x65, down: false)
    #expect(chooser == 1)
    #expect(!navigation.hasSession)

    fixture.tap(0x65)
    fixture.tap(0x4A)
    await waitForRouting { fixture.executed.count == 2 && !model.isRunning }
    #expect(fixture.executed.last?.0 == .openFinder)
    #expect(!navigation.hasSession)

    fixture.tap(0x65)
    fixture.focus = .init(bundleID: AppTarget.finder.bundleID, pid: 11)
    model.foregroundChanged()
    #expect(!navigation.hasSession)
    fixture.tap(0x65)
    #expect(chooser == 2)
}

@Test @MainActor
func qqMusicNavigationHandlesEmptyPlaylistAndCaptureLoss() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: QQMusicNavigation.bundleID, pid: 12)
    var sidebarAvailable = false
    let navigation = QQMusicNavigation(access: .init(focus: { area, _ in area == .sidebar && sidebarAvailable },
                                                      move: { _, _ in }, playSelection: { _ in
        Issue.record("An empty playlist must not play a different selection")
    }, escape: { _ in }), monitorsUserInput: false)
    let model = fixture.model(in: folder, qqMusic: navigation)
    fixture.tap(0x65)
    #expect(model.error == QQMusicNavigation.Failure.unavailable.localizedDescription)
    #expect(!navigation.hasSession)
    #expect(fixture.executed.isEmpty)
    sidebarAvailable = true
    fixture.tap(0x52)
    #expect(navigation.area(in: fixture.focus) == .sidebar)
    fixture.tap(0x4F)
    #expect(model.error == QQMusicNavigation.Failure.noTracks.localizedDescription)
    #expect(navigation.area(in: fixture.focus) == .sidebar)
    fixture.captured = false
    fixture.onKeyboardCapture(false)
    fixture.tap(0x65)
    #expect(!navigation.hasSession)
    #expect(fixture.executed.isEmpty)
}

@Test(arguments: [
    ("com.bilibili.bilibiliPC", "https://bilipc.bilibili.com/index.html#/page/home/recommends", "https://www.bilibili.com/video/BV123"),
    ("com.youku.mac", "client://iku.youku.com/ku/webhome", "client://v.youku.com/video?vid=123")
].filter { BuiltinAppMapping.isEnabled(for: $0.0) })
func videoBrowseOnlyOpensKnownTitleLinksAndDisablesPlaybackGestures(bundleID: String, home: String, video: String) throws {
    let url = try #require(URL(string: home))
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target.bundleID == bundleID })
    let page = try #require(mapping.pages.first { $0.matches(url) })
    #expect(page.actions["menu"] == .videoNavigation(.nextTitle))
    #expect(page.actions["menu-long"] == .appSwitcher)
    #expect(page.actions["ok"] == .videoNavigation(.openTitle))
    #expect(page.isVideoLink(try #require(URL(string: video))))
    #expect(!page.isVideoLink(try #require(URL(string: "https://example.com/video/BV123"))))
    #expect(!page.isVideoLink(try #require(URL(string: "https://www.bilibili.com/account"))))
    let altered = home.replacingOccurrences(of: "/page/home", with: "/page/settings")
        .replacingOccurrences(of: "/ku/webhome", with: "/video")
    if bundleID == BuiltinAppMapping.youkuBundleID {
        // The Youku browse rule is intentionally a host-wide fallback, so a rule-level
        // "does not match" check no longer holds. The player page must win by order
        // so video URLs never resolve to the browse page.
        let playerURL = try #require(URL(string: altered))
        #expect(mapping.pages.first { $0.matches(playerURL) }?.episodeLinkNamePattern != nil)
    } else {
        #expect(!page.matches(try #require(URL(string: altered))))
    }
    for slot in ["ok-long", "right-double", "up-long"] {
        #expect(page.controls(slot))
        #expect(page.actions[slot] == nil)
    }
    #expect(!page.controls("home"))
}

#if DEBUG
@Test func youkuHomeWindowCanRouteBrowseKeysBeforeItsWebViewAppears() throws {
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target.bundleID == "com.youku.mac" })
    let home = try #require(mapping.pages.first {
        $0.matchesWindowTitle("优酷-热门独播剧集综艺电影在线观看-为好内容全力以赴")
    })
    #expect(home.actions["menu"] == .videoNavigation(.nextTitle))
    #expect(home.actions["ok"] == .videoNavigation(.openTitle))
    #expect(!mapping.pages.contains {
        $0.matchesWindowTitle("谷雨 第1集 01-电视剧-高清完整正版视频在线观看-优酷")
    })
}
#endif

@Test @MainActor func youkuPresetIsOnlyOfferedInDebugBuilds() {
    let bundleID = "com.youku.mac"
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: bundleID, pid: 12)
    let model = fixture.model(in: folder)
    #if DEBUG
    #expect(model.apps.contains(AppTarget(bundleID: bundleID)))
    #expect(MediaSettings.builtIn.contains { $0.id == bundleID })
    #expect(fixture.keyboardCapture == .full)
    #else
    #expect(!model.apps.contains(AppTarget(bundleID: bundleID)))
    #expect(!MediaSettings.builtIn.contains { $0.id == bundleID })
    #expect(fixture.keyboardCapture == navigationWithVoice)
    #endif
}

@Test(arguments: [
    ("com.iqiyi.player", "https://localwebapp.iqiyi.com/player_mac.html", "https://localwebapp.iqiyi.com/mac.html"),
    ("com.youku.mac", "client://iku.youku.com/video", "client://iku.youku.com/ku/webhome"),
    ("com.bytedance.douyin.desktop", "https://www.douyin.com/?recommend=1", "https://www.douyin.com/jingxuan")
].filter { BuiltinAppMapping.isEnabled(for: $0.0) })
func videoFullScreenIsScopedToThePlayer(bundleID: String, player: String, other: String) throws {
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target.bundleID == bundleID })
    let playerURL = try #require(URL(string: player))
    let otherURL = try #require(URL(string: other))
    let page = try #require(mapping.pages.first { $0.matches(playerURL) })
    #expect(page.actions["ok-long"] == .videoNavigation(.fullScreen))
    #expect(mapping.pages.first { $0.matches(otherURL) }?.actions["ok-long"] == nil)
}

@Test func tencentCloseGestureOnlyAppliesToTheLocalPlayer() throws {
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target.bundleID == "com.tencent.tenvideo" })
    let local = try #require(URL(string: "https://cache.tv.qq.com/mac/localplay.html?ts=1"))
    let online = try #require(URL(string: "https://v.qq.com/x/cover/123.html"))
    let page = try #require(mapping.pages.first { $0.matches(local) })
    #expect(page.actions["back-long"] == .shortcut(.init(keyCode: 13, modifiers: [.command], keyName: "W")))
    #expect(!mapping.pages.contains { $0.matches(online) })
}

@Test(arguments: ["com.iqiyi.player", "com.youku.mac", "com.tencent.tenvideo",
                  "com.bytedance.douyin.desktop", "com.bilibili.bilibiliPC"]
    .filter { BuiltinAppMapping.isEnabled(for: $0) }) @MainActor
func videoAppsRouteShortDoubleAndLongPressesToTheirOwnShortcuts(bundleID: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let app = AppTarget(bundleID: bundleID)
    fixture.focus = .init(bundleID: bundleID, pid: 12)
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target.bundleID == fixture.focus.bundleID })
    let player = try #require(mapping.pages.first { $0.playback == true })
    fixture.focus.videoPage = player
    fixture.focus.pageAddress = fixture.focus.videoPage?.path
    let model = fixture.model(in: folder)
    let playPause = KeyboardShortcut(keyCode: 49, modifiers: [], keyName: "Space")
    let rateUp = KeyboardShortcut(keyCode: 19, modifiers: [.shift], keyName: "2")
    let rateDown = KeyboardShortcut(keyCode: 18, modifiers: [.shift], keyName: "1")
    let isBilibili = bundleID == "com.bilibili.bilibiliPC"
    let defaults = AgentProfile.defaults.actions
    let up = try #require(defaults["up"])
    let down = try #require(defaults["down"])
    let left = try #require(defaults["left"])
    let right = try #require(defaults["right"])
    let singles: [(Int, AgentAction)] = [
        (0x28, .shortcut(playPause)), (0x50, left), (0x4F, right),
        (0x52, isBilibili ? .shortcut(rateUp) : up), (0x51, isBilibili ? .shortcut(rateDown) : down)
    ]
    #expect(model.apps.contains(app))
    #expect(fixture.keyboardCapture == .full)
    for (index, (usage, _)) in singles.enumerated() {
        fixture.tap(usage)
        await waitForRouting { fixture.executed.count == index + 1 && !model.isRunning }
    }
    #expect(fixture.executed.map(\.0) == singles.map(\.1))

    let previousEpisode = KeyboardShortcut(keyCode: 123, modifiers: [.option], keyName: "←")
    let nextEpisode = KeyboardShortcut(keyCode: 124, modifiers: [.option], keyName: "→")
    let previousPart = KeyboardShortcut(keyCode: 33, modifiers: [], keyName: "[")
    let nextPart = KeyboardShortcut(keyCode: 30, modifiers: [], keyName: "]")
    let doubles: [(Int, AgentAction)] = switch bundleID {
    case "com.iqiyi.player": [(0x50, .videoNavigation(.previousEpisode)), (0x4F, .videoNavigation(.nextEpisode))]
    case "com.youku.mac": [(0x50, .shortcut(previousEpisode)), (0x4F, .shortcut(nextEpisode))]
    case "com.bilibili.bilibiliPC": [(0x50, .shortcut(previousPart)), (0x4F, .shortcut(nextPart)), (0x52, up), (0x51, down)]
    default: []
    }
    for (index, (usage, _)) in doubles.enumerated() {
        fixture.doubleTap(usage)
        await waitForRouting { fixture.executed.count == singles.count + index + 1 && !model.isRunning }
    }
    #expect(fixture.executed.dropFirst(singles.count).map(\.0) == doubles.map(\.1))
    let holds: [(Int, KeyboardShortcut)] = switch bundleID {
    case "com.bilibili.bilibiliPC": [(0x28, .init(keyCode: 3, modifiers: [], keyName: "F")),
                                  (0xF1, .init(keyCode: 0, modifiers: [], keyName: "A"))]
    case "com.tencent.tenvideo": [(0x28, .init(keyCode: 36, modifiers: [], keyName: "Return"))]
    default: []
    }
    let holdStart = singles.count + doubles.count
    for (index, (usage, _)) in holds.enumerated() {
        fixture.send(usage, down: true)
        await waitForRouting { fixture.executed.count == holdStart + index + 1 && !model.isRunning }
        fixture.send(usage, down: false)
    }
    #expect(fixture.executed.dropFirst(holdStart).map(\.0) == holds.map { .shortcut($0.1) })
    #expect(fixture.executed.allSatisfy { $0.1 == bundleID })
    #expect(fixture.shortcutEdges.isEmpty)
    model.selectEditingApp(app)
    let boundDoubleSlots = model.editableActions.keys.filter { ["left-double", "right-double", "up-double", "down-double"].contains($0) }
    #expect(boundDoubleSlots.count == (bundleID == "com.iqiyi.player" ? 1 : doubles.count))
}

@Test(arguments: ["release", "focus", "replacement", "endpoint closed", "pause", "capture lost",
                  "disconnect", "uncaptured"]) @MainActor
func bilibiliRightHoldEndsAtTheOriginalReceiver(_ interruption: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: "com.bilibili.bilibiliPC", pid: 12)
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target.bundleID == fixture.focus.bundleID })
    let player = try #require(mapping.pages.first { $0.playback == true })
    fixture.focus.videoPage = player
    fixture.focus.pageAddress = fixture.focus.videoPage?.path
    let model = fixture.model(in: folder)
    let right = KeyboardShortcut(keyCode: 124, modifiers: [], keyName: "→")
    if interruption == "uncaptured" { fixture.captured = false }
    fixture.send(0x4F, down: true)
    if interruption == "uncaptured" {
        // The native right arrow owns the entire press when capture is unavailable.
        #expect(model.feedback == L10n.tr("当前设备无法可靠改绑，已保留原生按键。"))
        try await Task.sleep(for: .milliseconds(80))
        fixture.send(0x4F, down: false)
        #expect(fixture.shortcutEdges.isEmpty)
        #expect(fixture.executed.isEmpty)
        return
    }
    await waitForRouting(timeout: .seconds(10)) { fixture.shortcutEdges.count == 1 }
    try #require(fixture.shortcutEdges.map(\.down) == [true])
    #expect(fixture.shortcutEdges.first?.shortcut == right)
    #expect(fixture.executed.isEmpty)

    switch interruption {
    case "release": fixture.send(0x4F, down: false)
    case "focus":
        fixture.focus = .init(bundleID: "com.bilibili.bilibiliPC", pid: 23)
        model.foregroundChanged()
    case "replacement":
        let input = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: 0x4F, report: 1, value: 1)
        fixture.onEvent(fixture.device, .replaced(input, origin: fixture.origin))
    case "endpoint closed": fixture.onEvent(fixture.device, .endpointClosed(fixture.origin.endpoint))
    case "pause": model.isEnabled = false
    case "capture lost": fixture.onKeyboardCapture(false)
    case "disconnect": fixture.onDevices([])
    default: Issue.record("Missing interruption")
    }
    fixture.send(0x4F, down: false)
    #expect(fixture.shortcutEdges.map(\.down) == [true, false])
    #expect(fixture.shortcutEdges.map(\.shortcut) == [right, right])
    #expect(fixture.shortcutEdges.map(\.pid) == [12, 12])
    #expect(fixture.executed.isEmpty)
}

@Test @MainActor
func systemDictationHonorsCaptureAndPermissionAndDoesNotFallBackToKeyEvents() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    fixture.captured = false
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets.isEmpty)
    fixture.captured = true
    fixture.accessibilityAllowed = false
    model.refreshPermissions()
    // Losing accessibility also collapses key capture, so the physical voice key
    // keeps its native F5 delivery instead of dictation or key events. The
    // permission prompt itself is covered by permissionsAreRequestedOnUse.
    #expect(fixture.keyboardCapture == .off)
    fixture.tap(0x3E)
    #expect(model.feedback == L10n.tr("当前设备无法可靠改绑，已保留原生按键。"))
    #expect(fixture.systemDictationTargets.isEmpty)
    fixture.accessibilityAllowed = true
    model.refreshPermissions()
    fixture.systemDictationFailure = .unavailable
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets == [11])
    #expect(model.error == SystemDictation.Failure.unavailable.localizedDescription)
    #expect(fixture.voice.isEmpty)
}

@Test @MainActor
func explicitSystemDictationBindingSurvivesDisabledDefaultAndReopen() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    try #require(model.setDefaultVoice(nil))
    model.selectEditingApp(.chatGPT)
    model.setAction(.systemDictation, for: "voice")
    try #require(model.saveConfigurationChanges(as: "System Dictation"))

    let reopened = fixture.model(in: folder)
    #expect(reopened.defaultVoice == nil)
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets.isEmpty)
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    reopened.foregroundChanged()
    #expect(!fixture.preservesNativeF5)
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets == [14])
    #expect(fixture.voice.isEmpty)
}

@Test @MainActor
func legacyClearedDefaultRemainsOffUntilSystemDictationIsSelected() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: "configuration.json")
    var legacy = Configuration()
    legacy.version = 11
    legacy.defaultVoiceByModel = [:]
    let original = try JSONEncoder().encode(legacy)
    try original.write(to: url)

    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    #expect(model.defaultVoice == nil)
    #expect(try Data(contentsOf: url.appendingPathExtension("v11.backup")) == original)
    try #require(model.setDefaultVoice(.systemDictation))
    let reopened = fixture.model(in: folder)
    #expect(reopened.defaultVoice == .systemDictation)
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets == [11])
    #expect(fixture.voice.isEmpty)
}

@Test @MainActor
func chatGPTUsesNativeF5UntilAnAppVoiceBindingIsSaved() throws {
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

@Test @MainActor
func replacingDictationShortcutsKeepsDefaultAndAppBindingsIndependent() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus.textFocus.kind = .editable
    let model = fixture.model(in: folder)
    let original = KeyboardShortcut(keyCode: 8, modifiers: [.control, .option], keyName: "C")
    let revisedDefault = KeyboardShortcut(keyCode: 40, modifiers: [.control, .option], keyName: "K")
    let revisedFinder = KeyboardShortcut(keyCode: 37, modifiers: [.control, .option], keyName: "L")
    try #require(model.setDefaultVoice(.voiceShortcut(.macOS, original)))
    model.setAction(.voiceShortcut(.macOS, original), for: "voice")
    try #require(model.saveConfigurationChanges(as: "Finder Dictation"))

    try #require(model.setDefaultVoice(.voiceShortcut(.macOS, revisedDefault)))
    #expect(model.editableActions["voice"] == .voiceShortcut(.macOS, original))
    model.setAction(.voiceShortcut(.macOS, revisedFinder), for: "voice")
    try #require(model.saveConfigurationChanges())

    let reopened = fixture.model(in: folder)
    #expect(reopened.defaultVoice == .voiceShortcut(.macOS, revisedDefault))
    #expect(reopened.editableActions["voice"] == .voiceShortcut(.macOS, revisedFinder))
    fixture.tap(0x3E)
    let editor = AppTarget(bundleID: "example.editor")
    try #require(reopened.addApp(editor))
    fixture.focus = .init(bundleID: editor.bundleID, pid: 12)
    fixture.focus.textFocus.kind = .editable
    reopened.foregroundChanged()
    fixture.tap(0x3E)
    #expect(fixture.voice.map(\.0) == [revisedFinder, revisedFinder, revisedDefault, revisedDefault])
}

@Test @MainActor
func upgradeRemovesOnlyWeTypeBindingsAndKeepsOriginalConfigAsBackup() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let shortcut = KeyboardShortcut(keyCode: 40, modifiers: [.control, .option], keyName: "K")
    let modelID = "xiaomi-2-pro"
    let profile = AgentProfile(name: "Finder", target: .finder,
                               actions: ["voice": .voiceShortcut(.weType, shortcut), "ok": .finder(.open)],
                               modelID: modelID)
    var legacy = Configuration()
    legacy.version = 10
    legacy.selectedModelID = modelID
    legacy.agents = [profile]
    legacy.defaultVoiceByModel = [modelID: .voiceShortcut(.weType, shortcut),
                                  "other-model": .voiceShortcut(.macOS, shortcut)]
    legacy.selectProfile(profile.id, modelID: modelID, bundleID: AppTarget.finder.bundleID)
    let original = try JSONEncoder().encode(legacy)
    let url = folder.appending(path: "configuration.json")
    try original.write(to: url)
    let model = RoutingFixture().model(in: folder)
    #expect(model.config.version == Configuration.currentVersion)
    #expect(model.config.agents.first?.actions == ["ok": .finder(.open)])
    #expect(model.config.activeProfileID(modelID: modelID, bundleID: AppTarget.finder.bundleID) == profile.id)
    #expect(model.config.defaultVoiceByModel == ["other-model": .voiceShortcut(.macOS, shortcut)])
    #expect(try Data(contentsOf: url.appendingPathExtension("v10.backup")) == original)
    let persisted = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: url))
    #expect(persisted == model.config)
}

@Test @MainActor
func finderHoldRepeatsWithoutEmittingTapAndStopsOnRelease() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    fixture.send(0x52, down: true)
    await waitForRouting(timeout: .seconds(10)) { fixture.executed.count >= 2 && !model.isRunning }
    try #require(fixture.executed.count >= 2 && !model.isRunning)
    fixture.send(0x52, down: false)
    let before = fixture.executed.count
    try await Task.sleep(for: .milliseconds(180))
    #expect(fixture.executed.count == before)
    #expect(fixture.executed.allSatisfy { $0.0 == .finder(.up) })
    #expect(model.hardwarePress?.phase == .longPress)
}

@Test @MainActor
func globalHomeClosesTheChooserAndDeduplicatesAliasReports() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    var chooserClosed = 0
    model.onDismissMedia = { chooserClosed += 1 }
    model.onMediaKey = { _, _ in
        Issue.record("The chooser must not consume Home")
        return true
    }
    let array = InputCode(collectionPage: 1, collectionUsage: 6, page: 7,
                          usage: Int(UInt32.max), report: 1, value: 0x4A)
    fixture.send(0x4A, down: true)
    fixture.onEvent(fixture.device, .pressed(array, origin: .init(endpoint: 3, cookie: 5)))
    await waitForRouting { fixture.executed.count == 1 }
    #expect(chooserClosed == 1)
    #expect(fixture.executed.map(\.0) == [.openFinder])
}

@Test @MainActor
func deviceMapCoversOnlyKnownRemoteKeyboardUsages() {
    func input(_ page: Int, _ usage: Int, _ value: Int) -> InputCode {
        InputCode(collectionPage: 1, collectionUsage: 6, page: page, usage: usage, report: 1, value: value)
    }
    #expect(RemoteKeyboardCapture.full.maps(input(7, 0x3E, 1)))
    #expect(!RemoteKeyboardCapture.exceptF5.maps(input(7, 0x3E, 1)))
    #expect(!RemoteKeyboardCapture.exceptF5.maps(input(7, Int(UInt32.max), 0x3E)))
    #expect(RemoteKeyboardCapture.exceptF5.maps(input(7, 0x51, 1)))
    #expect(RemoteKeyboardCapture.full.maps(input(7, Int(UInt32.max), 0x28)))
    #expect(!RemoteKeyboardCapture.full.maps(input(7, 0x04, 1)))
    #expect(!RemoteKeyboardCapture.full.maps(input(12, 0xE9, 1)))
    #expect(navigationWithoutVoice.maps(input(7, Int(UInt32.max), 0x4A)))
    #expect(navigationWithoutVoice.maps(input(7, 0x66, 1)))
    #expect(navigationWithVoice.maps(input(7, 0x3E, 1)))
    #expect(navigationWithVoice.maps(input(7, 0x51, 1)))
    #expect(navigationWithVoice.maps(input(7, Int(UInt32.max), 0x3E)))
    #expect(!navigationWithVoice.takesOverKeyboard)
    #expect(RemoteKeyboardCapture.exceptF5.takesOverKeyboard)
}

@MainActor
private func waitForRouting(timeout: Duration = .seconds(2), _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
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
    let modelField = version == 2 ? "\"modelID\":\"xiaomi-2-pro\"," : ""
    let oldArchive = """
    {"version":\(version),\(modelField)"name":"My ChatGPT","actions":\(String(decoding: actions, as: UTF8.self))}
    """
    try Data(oldArchive.utf8).write(to: url)
    try #require(model.editingApp == .finder)
    try #require(model.importProfile(try ProfileArchive.read(from: url), as: "My ChatGPT", discardingDraft: false))
    #expect(model.profile?.target?.bundleID == AppTarget.chatGPT.bundleID)
}

@Test @MainActor
func uncapturedCalibratedArrowDoesNotEmitSecondKey() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let editor = AppTarget(bundleID: "example.editor")
    fixture.focus = .init(bundleID: editor.bundleID, pid: 13)
    let model = fixture.model(in: folder)
    try #require(model.addApp(editor))
    fixture.captured = false
    model.selectSlot("right")
    model.startLearning()
    fixture.tap(0x50)
    try #require(model.calibrationConflict != nil)
    model.resolveCalibrationConflict(transfer: true)
    try #require(model.saveConfigurationChanges())
    fixture.tap(0x50)
    try await Task.sleep(for: .milliseconds(120))
    #expect(fixture.executed.isEmpty)

    fixture.captured = true
    fixture.tap(0x50)
    await waitForRouting { !fixture.executed.isEmpty }
    #expect(fixture.executed.map(\.0) == [AgentProfile.defaults.actions["right"]])
}

@Test @MainActor
func remappedVoiceButtonDoesNotAuthorizeMicrophoneStream() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    let model = fixture.model(in: folder)
    model.selectSlot("right")
    model.startLearning()
    fixture.tap(0x3E)
    try #require(model.calibrationConflict != nil)
    model.resolveCalibrationConflict(transfer: true)
    try #require(model.saveConfigurationChanges())
    try #require(!fixture.preservesNativeF5)
    fixture.send(0x3E, down: true)
    defer { fixture.send(0x3E, down: false) }
    await waitForRouting { !fixture.executed.isEmpty }
    try #require(fixture.executed.first?.0 == AgentProfile.defaults.actions["right"])
    try #require(fixture.voice.isEmpty)
    #expect(!model.remoteMicrophone.canStream())
}

@Test(arguments: [0, 11, Configuration.currentVersion])
@MainActor
func xiaomiMicrophoneDefaultsOnAndRemembersExplicitChoicesAcrossLaunches(_ version: Int) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    if version != 0 {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{\"version\":\(version),\"activeAgentID\":\"defaults\",\"remotes\":[],\"agents\":[]}".utf8)
            .write(to: folder.appending(path: "configuration.json"))
    }

    let first = RoutingFixture().model(in: folder)
    try #require(first.supportsRemoteMicrophone)
    #expect(first.usesRemoteMicrophone)
    #expect(first.config.remoteMicrophoneEnabledByModel == nil)
    #expect(!first.remoteMicrophone.canStream())

    first.setRemoteMicrophoneEnabled(false)
    #expect(!first.usesRemoteMicrophone)
    let reopened = RoutingFixture().model(in: folder)
    #expect(!reopened.usesRemoteMicrophone)
    #expect(reopened.remoteMicrophoneStatus == L10n.tr("遥控器麦克风未开启。"))
    reopened.setRemoteMicrophoneEnabled(true)
    #expect(RoutingFixture().model(in: folder).usesRemoteMicrophone)
}

@Test @MainActor
func microphoneRecoversAfterReconnectionWithoutReusingTheOldVoicePress() {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    let model = fixture.model(in: folder)
    fixture.send(0x3E, down: true)
    #expect(model.remoteMicrophone.canStream())

    fixture.onDevices([])
    #expect(model.usesRemoteMicrophone)
    #expect(model.remoteMicrophoneStatus == L10n.tr("遥控器麦克风未连接。"))
    #expect(!model.remoteMicrophone.canStream())

    fixture.onDevices([fixture.device])
    #expect(model.remoteMicrophoneStatus == L10n.tr("无法确认所选遥控器的蓝牙身份。"))
    #expect(!model.remoteMicrophone.canStream())
    fixture.send(0x3E, down: false)
    fixture.send(0x3E, down: true)
    #expect(model.remoteMicrophone.canStream())
    model.setRemoteMicrophoneEnabled(false)
    #expect(!model.remoteMicrophone.canStream())
}

@Test @MainActor
func enabledMicrophoneReportsMissingPrerequisitesAndRecoversAfterAuthorization() {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    fixture.microphoneLoopbackAvailable = false
    fixture.microphoneBluetoothAuthorized = false
    let model = fixture.model(in: folder)
    #expect(model.usesRemoteMicrophone)
    #expect(model.remoteMicrophoneStatus == L10n.tr("未检测到 BlackHole 2ch，遥控器麦克风尚未连接。"))
    #expect(model.remoteMicrophone.status == nil)
    #expect(!model.needsRemoteMicrophoneBluetooth)
    fixture.send(0x3E, down: true)
    #expect(!model.remoteMicrophone.canStream())

    fixture.microphoneLoopbackAvailable = true
    model.refreshPermissions()
    #expect(model.remoteMicrophoneStatus == L10n.tr("遥控器麦克风需要蓝牙权限。"))
    #expect(model.needsRemoteMicrophoneBluetooth)
    #expect(model.remoteMicrophone.status == nil)

    fixture.microphoneBluetoothAuthorized = true
    model.remoteMicrophone.onBluetoothAuthorizationChanged()
    #expect(model.remoteMicrophoneStatus == L10n.tr("无法确认所选遥控器的蓝牙身份。"))
    #expect(!model.needsRemoteMicrophoneBluetooth)
    #expect(!model.remoteMicrophone.canStream())
    fixture.send(0x3E, down: false)
    fixture.send(0x3E, down: true)
    #expect(model.remoteMicrophone.canStream())
}

@Test @MainActor
func onlyAnAcceptedPhysicalVoicePressAuthorizesAudioUntilReleaseOrInterruption() {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    let model = fixture.model(in: folder)
    let microphone = model.remoteMicrophone
    #expect(microphone.status == L10n.tr("无法确认所选遥控器的蓝牙身份。"))
    #expect(!microphone.isConnected)
    #expect(!microphone.canStream())

    fixture.send(0x3E, down: true)
    #expect(microphone.canStream())
    #expect(fixture.voice.isEmpty)
    model.foregroundChanged() // The focus observer can notify without changing the target.
    #expect(microphone.canStream())
    fixture.send(0x50, down: false)
    #expect(microphone.canStream())
    fixture.send(0x3E, down: false)
    #expect(!microphone.canStream())

    fixture.send(0x3E, down: true)
    fixture.onEvent(fixture.device, .endpointClosed(fixture.origin.endpoint))
    #expect(!microphone.canStream())

    fixture.send(0x3E, down: true)
    fixture.focus = .init(bundleID: "example.editor", pid: 15)
    #expect(!microphone.canStream())
    model.foregroundChanged()
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    #expect(!microphone.canStream())
}

@Test @MainActor
func codexNativeVoiceCanAuthorizeAudioWhenReturnCaptureFailsWithoutAuthorizingSend() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    let session = CodexConversationFixture()
    let model = fixture.model(in: folder, codexAccess: .init(session: { _ in session }, scroll: { _, _ in nil }))
    model.selectEditingApp(.chatGPT)
    let preset = try #require(model.profiles.first(where: model.isCodexPreset))
    try #require(model.selectProfile(preset.id))
    fixture.captured = false

    fixture.send(0x3E, down: true)
    #expect(model.remoteMicrophone.canStream())
    #expect(session.reads == 0)
    #expect(fixture.voice.isEmpty)
    fixture.tap(0x28)
    #expect(session.sent.isEmpty)
    fixture.send(0x3E, down: false)
    #expect(!model.remoteMicrophone.canStream())
}

@Test
func rc003NegotiatesOnlyAfterControlThenAudioNotificationsAreConfirmed() {
    var setup = ATVVNotificationSetup()
    let callbacks: [ATVVNotificationSetup.Channel] = [.audio, .control, .control, .audio, .audio, .control]
    let accepted = callbacks.map { setup.confirm($0) }
    #expect(accepted == [false, true, false, true, false, false])
}

@Test(arguments: [(0x52, "up", 116), (0x51, "down", 121), (0x50, "left", 115), (0x4F, "right", 119)])
@MainActor func genericDirectionsDeliverExactlyOneGesture(usage: Int, key: String, code: UInt16) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: "example.editor", pid: 32)
    let model = fixture.model(in: folder)
    fixture.tap(usage)
    await waitForRouting(timeout: .seconds(10)) { fixture.executed.count == 1 }
    #expect(fixture.executed.first?.0 == AgentProfile.defaults.actions[key])
    fixture.doubleTap(usage)
    await waitForRouting(timeout: .seconds(10)) { fixture.executed.count == 2 }
    guard case let .foregroundKey(sent) = fixture.executed.last?.0 else {
        Issue.record("Expected one navigation key"); return
    }
    #expect(sent.keyCode == code && sent.modifiers.isEmpty)
    fixture.tap(usage)
    fixture.focus = .init(bundleID: "example.editor", pid: 33)
    model.foregroundChanged()
    fixture.captured = false
    fixture.doubleTap(usage)
    try await Task.sleep(for: .milliseconds(85))
    #expect(fixture.executed.count == 2)
    fixture.captured = true
    fixture.send(usage, down: true)
    await waitForRouting(timeout: .seconds(10)) { fixture.executed.count >= 4 }
    fixture.send(usage, down: false)
    let released = fixture.executed.count
    try await Task.sleep(for: .milliseconds(160))
    #expect(fixture.executed.count == released)
    #expect(fixture.executed.dropFirst(2).allSatisfy { $0.0 == AgentProfile.defaults.actions[key] })
}

@Test @MainActor func editedProfileKeepsHomeNavigationAndSerializesOpen() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let app = AppTarget(bundleID: "com.bilibili.bilibiliPC")
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target == app })
    fixture.focus = .init(bundleID: app.bundleID, pid: 27)
    let home = try #require(mapping.pages.first { $0.browsesContent })
    fixture.focus.videoPage = home
    fixture.focus.pageAddress = "home"
    let model = fixture.model(in: folder)
    model.selectEditingApp(app)
    model.setAction(.volumeDown, for: "plus")
    try #require(model.saveConfigurationChanges(as: "Quiet"))
    #expect(model.profile?.overriddenSlots == ["plus"])
    let url = folder.appending(path: "export.json")
    try ProfileArchive(try #require(model.profile)).write(to: url)
    try #require(model.importProfile(try ProfileArchive.read(from: url), as: "Imported", discardingDraft: false))
    fixture.tap(0x4F)
    fixture.tap(0x4F)
    fixture.tap(0x28)
    await waitForRouting(timeout: .seconds(10)) { fixture.executed.count == 3 }
    #expect(fixture.executed.map(\.0) == [.videoNavigation(.nextTitle), .videoNavigation(.nextTitle), .videoNavigation(.openTitle)])
    fixture.tap(0x4F)
    fixture.tap(0x28)
    fixture.focus.textFocus.kind = .editable
    try await Task.sleep(for: .milliseconds(30))
    #expect(fixture.executed.count == 3)
    fixture.tap(0x28)
    await waitForRouting(timeout: .seconds(10)) { fixture.executed.count == 4 }
    #expect(fixture.executed.last?.0 == AgentProfile.defaults.actions["ok"])
    model.setAction(nil, for: "ok")
    try #require(model.saveConfigurationChanges())
    fixture.focus.textFocus.kind = .other
    fixture.tap(0x28)
    #expect(!model.isRunning)
    #expect(model.profile?.overriddenSlots == ["plus", "ok"])
}

@Test(arguments: ["com.colliderli.iina", "com.apple.QuickTimePlayerX", "com.apple.TV"])
@MainActor func nativePlayerConfirmFollowsWindowAndTextFocus(bundleID: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: bundleID, pid: 94)
    let model = fixture.model(in: folder)
    for state in [false, true, true] {
        fixture.focus.nativePlayback = state
        if fixture.executed.count == 2 { fixture.focus.textFocus.kind = .editable }
        fixture.tap(0x28)
        await waitForRouting(timeout: .seconds(10)) { !model.isRunning }
    }
    let space = AgentAction.foregroundKey(.init(keyCode: 49, modifiers: [], keyName: "Space"))
    let enter = try #require(AgentProfile.defaults.actions["ok"])
    #expect(fixture.executed.map(\.0) == [enter, space, enter])
    #expect(fixture.executed.allSatisfy { $0.1 == bundleID })
}

// Opt-in desktop acceptance. Only post to the named player when its focused
// window contains the disposable test movie; ordinary test runs never send keys.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IR_TEST_PLAYER"] != nil))
@MainActor func foregroundPlayerReceivesRemoteConfirm() async throws {
    let bundleID = try #require(ProcessInfo.processInfo.environment["IR_TEST_PLAYER"])
    try #require(NativePlayer.bundleIDs.contains(bundleID))
    let media = try #require(ProcessInfo.processInfo.environment["IR_TEST_MOVIE"])
    let file = URL(fileURLWithPath: media).standardizedFileURL
    try #require(file.lastPathComponent == "ir-player-acceptance.mp4" && FileManager.default.fileExists(atPath: file.path))
    let app = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID))
    _ = try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    await waitForRouting(timeout: .seconds(8)) {
        guard let current = ForegroundContext.current(), current.bundleID == bundleID, let window = current.window else { return false }
        return (Accessibility.string(window, "AXDocument") ?? "").contains(file.lastPathComponent)
            || (Accessibility.string(window, "AXTitle") ?? "").contains("ir-player-acceptance")
    }
    let context = try #require(ForegroundContext.current())
    try #require(context.bundleID == bundleID)
    let window = try #require(context.window)
    let doc = Accessibility.string(window, "AXDocument") ?? ""
    let title = Accessibility.string(window, "AXTitle") ?? ""
    try #require(URL(string: doc)?.deletingPathExtension().lastPathComponent == "ir-player-acceptance" || title == "ir-player-acceptance" || title == "ir-player-acceptance.mp4")
    try #require(context.nativePlayback && context.textFocus.kind == .other)
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    seedInstalledLegacyModel(in: folder.appending(path: "RemoteModels"))
    var sent: [AgentAction] = []
    let model = RemoteModel(hid: fixture, storeURL: folder.appending(path: "configuration.json"),
                            permissions: .init(postEvents: { true }, accessibility: { true }),
                            runAction: { action, target in
                                try #require(target?.bundleID == bundleID && context.sameRoute(as: ForegroundContext.current()))
                                try await AgentRunner.run(action, target: target)
                                sent.append(action)
                            })
    model.refreshPermissions()
    fixture.tap(0x28)
    await waitForRouting(timeout: .seconds(10)) { !sent.isEmpty }
    #expect(sent == [.foregroundKey(.init(keyCode: 49, modifiers: [], keyName: "Space"))])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IR_TEST_BILIBILI_HOME"] == "1"))
@MainActor func liveBilibiliHomeResolvesTwoMovesBeforeOpening() async throws {
    let target = AppTarget(bundleID: "com.bilibili.bilibiliPC")
    let url = try #require(AgentRunner.appURL(target))
    let app = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    let element = AXUIElementCreateApplication(app.processIdentifier)
    TextInputFocus.prepare(in: element)
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target == target })
    let windows = Accessibility.value(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
    for window in windows {
        let candidate = ForegroundContext(bundleID: target.bundleID, pid: app.processIdentifier, window: window)
        if VideoNavigation.page(in: candidate, among: mapping.pages)?.browsesContent == true {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            break
        }
    }
    // A previous test may have left the empty homepage search field focused.
    // Move out of that field without modifying an existing search or activating a link.
    if let initial = ForegroundContext.current(), initial.bundleID == target.bundleID,
       initial.textFocus.kind == .editable, let field = initial.textFocus.element,
       Accessibility.string(field, "AXValue") == "",
       VideoNavigation.page(in: initial, among: mapping.pages)?.browsesContent == true {
        try AgentRunner.post(keyCode: 48, flags: [], pid: initial.pid)
    }
    await waitForRouting(timeout: .seconds(10)) { ForegroundContext.current()?.videoPage?.browsesContent == true }
    let home = try #require(ForegroundContext.current())
    try #require(home.bundleID == target.bundleID && home.videoPage?.browsesContent == true)
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    seedInstalledLegacyModel(in: folder.appending(path: "RemoteModels"))
    var completed: [VideoNavigationCommand] = []
    let model = RemoteModel(hid: fixture, storeURL: folder.appending(path: "configuration.json"),
                            runVideo: { command, context, current in
                                try await VideoNavigation.run(command, in: context, current: current)
                                completed.append(command)
                            }, runAction: AgentRunner.run)
    model.refreshPermissions()
    fixture.tap(0x4F)
    fixture.tap(0x4F)
    fixture.tap(0x28)
    await waitForRouting(timeout: .seconds(15)) { !model.isRunning }
    try #require(model.error == nil)
    #expect(completed == [.nextTitle, .nextTitle, .openTitle])
    await waitForRouting(timeout: .seconds(8)) { ForegroundContext.current()?.videoPage?.playback == true }
    #expect(ForegroundContext.current()?.videoPage?.playback == true)
}

@MainActor @Test func dictationMenuRecognizesActiveSessionsAndIgnoresUnrelatedCommands() {
    typealias Command = SystemDictation.MenuCommand
    #expect(Command(identifier: "stopDictation:", localizedTitle: nil) == .stop)
    #expect(Command(identifier: nil, localizedTitle: "Stop Dictation…") == .stop)
    #expect(Command(identifier: "", localizedTitle: "停止听写") == .stop)
    #expect(Command(identifier: nil, localizedTitle: "開始聽寫…") == .start)
    #expect(Command(identifier: "other:", localizedTitle: "开始听写") == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IR_TEST_TEXTEDIT_DICTATION"] == "1"))
@MainActor func textEditCanReuseAnActiveDictationSession() async throws {
    let context = try #require(ForegroundContext.current())
    try #require(context.bundleID == "com.apple.TextEdit")
    let window = try #require(context.window)
    try #require(Accessibility.string(window, kAXTitleAttribute)?.hasPrefix("ir-dictation-acceptance") == true)
    let app = AXUIElementCreateApplication(context.pid)
    try #require(SystemDictation.dictationItem(in: app)?.0 == .start)
    try #require(try SystemDictation.start(in: context) == .requested)
    defer {
        if context.matches(ForegroundContext.currentWindow()),
           let (command, item) = SystemDictation.dictationItem(in: app), command == .stop { _ = Accessibility.press(item) }
    }
    await waitForRouting(timeout: .seconds(8)) { SystemDictation.dictationItem(in: app)?.0 == .stop }
    try #require(try SystemDictation.start(in: context) == .alreadyActive)
    #expect(SystemDictation.dictationItem(in: app)?.0 == .stop)
}

@MainActor @Test func coldDictationRequiresAnEnabledMatchingShortcut() {
    typealias Shortcut = SystemDictation.DictationShortcut
    let modifiers = CGEventFlags([.maskAlternate, .maskControl])
    let preference: [String: Any] = ["virtualKey": 38, "modifiers": NSNumber(value: modifiers.rawValue)]
    var registered: [String: Any] = ["kHISymbolicHotKeyCode": 38, "kHISymbolicHotKeyModifiers": 6144, "kHISymbolicHotKeyEnabled": true]
    #expect(Shortcut(preference: preference, registrations: [registered])?.flags == modifiers)
    #expect(Shortcut(preference: preference, registrations: []) == nil)
    registered["kHISymbolicHotKeyEnabled"] = false
    #expect(Shortcut(preference: preference, registrations: [registered]) == nil)
    registered["kHISymbolicHotKeyEnabled"] = true
    registered["kHISymbolicHotKeyCode"] = 37
    #expect(Shortcut(preference: preference, registrations: [registered]) == nil)
    #expect(Shortcut(preference: ["virtualKey": 37, "modifiers": 0], registrations: [registered]) == nil)
}

// Opt in with mono, 16 kHz, signed 16-bit little-endian PCM of “今天我们测试语音输入”.
// Exercise the same output queue as the remote. Only the disposable front document may receive text.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["IR_TEST_DICTATION_PCM"] != nil))
func dictationInsertsSpokenChineseIntoTextEdit() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["IR_TEST_DICTATION_PCM"])
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    try #require(data.count >= 32_000 && data.count <= 320_000 && data.count.isMultiple(of: 2))
    let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    let file = FileManager.default.temporaryDirectory.appending(path: "ir-dictation-acceptance-\(UUID().uuidString).txt")
    try "听写验收\n".write(to: file, atomically: true, encoding: .utf8)
    let editor = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit"))
    _ = try await NSWorkspace.shared.open([file], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    await waitForRouting(timeout: .seconds(5)) {
        guard let context = ForegroundContext.current(), context.bundleID == "com.apple.TextEdit",
              let window = context.window, let document = Accessibility.string(window, kAXDocumentAttribute) else { return false }
        return URL(string: document)?.lastPathComponent == file.lastPathComponent
    }
    let context = try #require(ForegroundContext.current())
    let window = try #require(context.window)
    try #require(context.bundleID == "com.apple.TextEdit")
    let document = try #require(Accessibility.string(window, kAXDocumentAttribute))
    try #require(URL(string: document)?.lastPathComponent == file.lastPathComponent)
    let field = try #require(context.textFocus.element)
    let text = try #require(Accessibility.string(field, kAXValueAttribute))
    let phrase = "今天我们测试语音输入"
    try #require(!text.contains(phrase))
    let app = AXUIElementCreateApplication(context.pid)
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    fixture.focus = context
    model.foregroundChanged()
    var outcome: SystemDictation.Outcome?
    fixture.dictationHandler = {
        let result = try SystemDictation.start(in: $0)
        outcome = result
        return result
    }
    let array = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: Int(UInt32.max), report: 1, value: 62)
    let arrayOrigin = RemoteInputOrigin(endpoint: fixture.origin.endpoint, cookie: 5)
    fixture.additionalCapturedOrigins.insert(arrayOrigin)
    fixture.onEvent(fixture.device, .pressed(array, origin: arrayOrigin))
    try await Task.sleep(for: .milliseconds(30))
    fixture.send(62, down: true)
    defer {
        fixture.onEvent(fixture.device, .released(array, origin: arrayOrigin))
        fixture.send(62, down: false)
        if outcome == .requested, context.matches(ForegroundContext.currentWindow()),
           let (command, item) = SystemDictation.dictationItem(in: app), command == .stop { _ = Accessibility.press(item) }
    }
    try #require(fixture.systemDictationTargets == [context.pid])
    try #require(model.error == nil && outcome != nil)
    try await Task.sleep(for: .seconds(2))
    let output = LoopbackOutput()
    try #require(output.start())
    defer { output.stop() }
    for start in stride(from: 0, to: samples.count, by: 960) {
        try #require(context.sameRoute(as: ForegroundContext.current()))
        try #require(output.write(Array(samples[start..<min(start + 960, samples.count)])))
        try await Task.sleep(for: .milliseconds(60))
    }
    await waitForRouting(timeout: .seconds(10)) { Accessibility.string(field, kAXValueAttribute)?.contains(phrase) == true }
    #expect(Accessibility.string(field, kAXValueAttribute)?.contains(phrase) == true)
}

@Test(arguments: [false, true]) @MainActor
func mirroredVoiceReportsStartDictationOncePerPhysicalHold(arrayFirst: Bool) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    fixture.focus = .init(bundleID: "com.apple.TextEdit", pid: 42)
    model.foregroundChanged()
    let arrayOrigin = RemoteInputOrigin(endpoint: fixture.origin.endpoint, cookie: 5)
    fixture.additionalCapturedOrigins.insert(arrayOrigin)
    let array = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: Int(UInt32.max), report: 1, value: 62)
    let direct = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: 62, report: 1, value: 1)
    let first = arrayFirst ? (array, arrayOrigin) : (direct, fixture.origin)
    let second = arrayFirst ? (direct, fixture.origin) : (array, arrayOrigin)
    for press in 1...2 {
        fixture.onEvent(fixture.device, .pressed(first.0, origin: first.1))
        fixture.onEvent(fixture.device, .pressed(second.0, origin: second.1))
        #expect(fixture.systemDictationTargets == Array(repeating: 42, count: press))
        fixture.onEvent(fixture.device, .released(first.0, origin: first.1))
        #expect(model.pressedHardwareKey == "voice")
        fixture.onEvent(fixture.device, .released(second.0, origin: second.1))
        #expect(model.pressedHardwareKey == nil)
    }
}
