import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

private let navigationWithoutVoice = RemoteKeyboardCapture.navigation([0x35, 0x4A, 0x4F, 0x50, 0x51, 0x52, 0x66])

@Test @MainActor
func finderBackSendsEscapeEvenWhenAMenuObscuresTheBrowserView() async {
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
    let qqApp = AppTarget(bundleID: "com.tencent.qq")
    #expect(fixture.keyboardCapture == .full)
    fixture.focus = .init(bundleID: qqApp.bundleID, pid: 12)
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

    try #require(model.addApp(qqApp))
    #expect(fixture.keyboardCapture == .full)
    fixture.tap(0x28)
    await waitForRouting { fixture.executed.count == 4 && !model.isRunning }
    #expect(fixture.executed.last?.0 == AgentProfile.defaults.actions["ok"])
    #expect(fixture.executed.last?.1 == qqApp.bundleID)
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

@Test func inheritedXiaomiMenuDoesNotBecomeAnAppBindingDuringUpgrade() {
    var old = Configuration()
    old.version = 12
    old.agents = [
        .init(
            name: "爱奇艺",
            target: .init(bundleID: "com.iqiyi.player"),
            actions: ["menu": .appSwitcher, "ok": .openApp],
            modelID: "xiaomi-2-pro"
        ),
        .init(
            name: "QQ 音乐",
            target: .init(bundleID: "com.tencent.QQMusicMac"),
            actions: ["menu": .qqMusic(.menu), "menu-long": .appSwitcher],
            modelID: "xiaomi-2-pro"
        )
    ]
    old.upgradeLegacy()
    #expect(old.version == Configuration.currentVersion)
    #expect(old.agents[0].actions == ["ok": .openApp])
    #expect(old.agents[1].actions == ["menu": .qqMusic(.menu), "menu-long": .appSwitcher])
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
func globalHomeClosesTheChooserAndDeduplicatesAliasReports() async {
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
    let array = InputCode(
        collectionPage: 1,
        collectionUsage: 6,
        page: 7,
        usage: Int(UInt32.max),
        report: 1,
        value: 0x4A
    )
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
        Issue.record("Expected one navigation key")
        return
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
