import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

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
    func capability() -> RemoteDefinition.Capability? {
        model.deviceCapabilities.first { $0.id == "microphone" }
    }
    #expect(capability()?.description == L10n.tr("机身麦克风使用条件"))
    #expect(capability()?.statusText == model.remoteMicrophoneStatus)
    #expect(model.usesRemoteMicrophone)
    #expect(model.remoteMicrophoneStatus == L10n.tr("未检测到 BlackHole 2ch，遥控器麦克风尚未连接。"))
    #expect(model.remoteMicrophone.status == nil)
    #expect(!model.needsRemoteMicrophoneBluetooth)
    fixture.send(0x3E, down: true)
    #expect(!model.remoteMicrophone.canStream())

    fixture.microphoneLoopbackAvailable = true
    model.refreshPermissions()
    #expect(model.remoteMicrophoneStatus == L10n.tr("遥控器麦克风需要蓝牙权限。"))
    #expect(capability()?.statusText == model.remoteMicrophoneStatus)
    #expect(model.needsRemoteMicrophoneBluetooth)
    #expect(model.remoteMicrophone.status == nil)

    fixture.microphoneBluetoothAuthorized = true
    model.remoteMicrophone.onBluetoothAuthorizationChanged()
    #expect(model.remoteMicrophoneStatus == L10n.tr("无法确认所选遥控器的蓝牙身份。"))
    #expect(capability()?.statusText == model.remoteMicrophoneStatus)
    #expect(!model.needsRemoteMicrophoneBluetooth)
    #expect(!model.remoteMicrophone.canStream())
    fixture.send(0x3E, down: false)
    fixture.send(0x3E, down: true)
    #expect(model.remoteMicrophone.canStream())
    model.setRemoteMicrophoneEnabled(false)
    #expect(capability()?.statusText == L10n.tr("遥控器麦克风未开启。"))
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
