import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

@Test @MainActor
func setupSeparatesHardwareConnectionFromPermissionListeningAndPause() {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Xiaomi Remote")
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = InputFixture(devices: [device])
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: directory.appending(path: "configuration.json"),
        runAction: { _, _ in }
    )

    #expect(model.readiness == .unpaired)
    model.refreshPermissions()
    #expect(model.connected)
    #expect(model.readiness == .needsInputMonitoring)
    input.onMonitorState(.failed(-1))
    #expect(model.readiness == .monitorUnavailable)
    input.onMonitorState(.listening)
    #expect(model.readiness == .listening)
    model.isEnabled = false
    #expect(model.readiness == .paused)
    model.setDiagnosing(true)
    #expect(model.readiness == .diagnosing)
    model.setDiagnosing(false)
    #expect(model.readiness == .paused)
}

@Test @MainActor
func setupShowsAccessibilityWhileShortcutPermissionCatchesUp() {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Xiaomi Remote")
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = InputFixture(devices: [device])
    var accessibilityAllowed = false
    var listeningAllowed = false
    var postingAllowed = false
    let model = fixtureRemoteModel(
        hid: input, storeURL: directory.appending(path: "configuration.json"),
        permissions: .init(
            postEvents: { postingAllowed },
            accessibility: { accessibilityAllowed },
            listenEvents: { listeningAllowed }
        ),
        runAction: { _, _ in }
    )

    model.refreshPermissions()
    #expect(SetupReadiness(model: model).connected)
    #expect(PermissionKind.accessibility.status(in: model) == .notAllowed)
    #expect(PermissionKind.inputMonitoring.status(in: model) == .notAllowed)
    #expect(!SetupReadiness(model: model).needsSeparateInputAuthorization)
    #expect(!model.shortcutsNeedRestart)

    listeningAllowed = true
    input.state = .listening
    model.refreshPermissions()
    #expect(PermissionKind.inputMonitoring.status(in: model) == .allowed)
    #expect(!SetupReadiness(model: model).canTestButtons)
    #expect(!SetupReadiness(model: model).canFinish)

    // macOS can grant listening with Accessibility while event posting still needs a relaunch.
    accessibilityAllowed = true
    model.refreshPermissions()
    #expect(PermissionKind.accessibility.status(in: model) == .allowed)
    #expect(PermissionKind.inputMonitoring.status(in: model) == .coveredByAccessibility)
    #expect(!SetupReadiness(model: model).needsSeparateInputAuthorization)
    #expect(model.shortcutsNeedRestart)
    #expect(!SetupReadiness(model: model).canTestButtons)
    #expect(!SetupReadiness(model: model).canFinish)

    postingAllowed = true
    model.refreshPermissions()
    #expect(!model.shortcutsNeedRestart)
    let authorized = SetupReadiness(model: model)
    #expect(authorized.canTestButtons)
    #expect(!authorized.canFinish)

    listeningAllowed = false
    input.state = .permission
    model.refreshPermissions()
    #expect(SetupReadiness(model: model).needsSeparateInputAuthorization)
    #expect(!SetupReadiness(model: model).canTestButtons)
    #expect(!SetupReadiness(model: model).canFinish)
}

@Test @MainActor
func diagnosticVerificationRequiresAFreshPhysicalPressAndReleaseAndSurvivesReload() throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Xiaomi Remote")
    let enter = InputCode(
        collectionPage: 1,
        collectionUsage: 6,
        page: 7,
        usage: Int(UInt32.max),
        report: 1,
        value: 0x28
    )
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appending(path: "configuration.json")
    let input = InputFixture(devices: [device])
    input.state = .listening
    let model = fixtureRemoteModel(hid: input, storeURL: storeURL, runAction: { _, _ in
        Issue.record("A diagnostic press must not execute an action")
    })
    model.refreshPermissions()
    model.isEnabled = false
    model.pressVirtualKey("ok")
    #expect(!model.hasVerifiedInput)
    input.press(device, enter)
    model.isEnabled = true
    model.setDiagnosing(true)
    input.onEvent(device, .released(enter))
    #expect(!model.hasVerifiedInput)
    input.press(device, enter)
    #expect(!model.hasVerifiedInput)
    #expect(!SetupReadiness(model: model).canFinish)
    input.onEvent(device, .released(enter))
    #expect(model.hasVerifiedInput)
    #expect(SetupReadiness(model: model).canFinish)
    #expect(model.diagnosticKeyName != nil)
    #expect(!model.isRunning)
    let saved = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: storeURL))
    #expect(saved.verifiedRemoteDevices == [device])
    model.setDiagnosing(false)
    #expect(model.readiness == .listening)

    let reopened = RemoteModel(hid: input, storeURL: storeURL, runAction: { _, _ in })
    reopened.refreshPermissions()
    #expect(reopened.hasVerifiedInput)
    #expect(reopened.diagnosticKeyName == nil)
    input.onDevices([])
    #expect(!reopened.hasVerifiedInput)
}

@Test @MainActor
func hardwareListenerChangesUpdateReadinessWithoutRefreshingPermissions() {
    let remote = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米蓝牙语音遥控器")
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = InputFixture(devices: [remote])
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: directory.appending(path: "configuration.json"),
        runAction: { _, _ in }
    )

    model.refreshPermissions()
    model.selectDevice(remote)
    input.onMonitorState(.listening)
    #expect(model.canReadKeys)
    model.startLearning()
    #expect(model.learning != nil)

    input.onMonitorState(.failed(-536_870_201))
    #expect(!model.canReadKeys)
    #expect(model.learning == nil)

    input.onMonitorState(.listening)
    #expect(model.canReadKeys)
    input.onDevices([])
    input.onMonitorState(.idle)
    #expect(!model.canReadKeys)

    input.onDevices([remote])
    input.onMonitorState(.listening)
    #expect(model.canReadKeys)
}

@Test @MainActor
func unregisteredRemoteCannotEnableVirtualButtons() {
    let xiaomi = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米蓝牙语音遥控器")
    let other = DeviceID(vendor: 1, product: 2, name: "通用遥控器")
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = InputFixture(devices: [xiaomi, other])
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: directory.appending(path: "configuration.json"),
        runAction: { _, _ in }
    )
    model.refreshPermissions()
    #expect(model.connectedDevice == xiaomi)
    #expect(model.connected)
    #expect(!model.canReadKeys)
    input.onDevices([other])
    #expect(model.connectedDevice == nil)
    #expect(!model.connected)

    model.selectDevice(other)
    #expect(model.connectedDevice == nil)
    #expect(!model.connected)
}

@Test @MainActor
func diagnosticsSuspendHardwareAndVirtualActionsUntilClosed() async throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米蓝牙语音遥控器")
    let enter = InputCode(
        collectionPage: 1,
        collectionUsage: 6,
        page: 7,
        usage: Int(UInt32.max),
        report: 1,
        value: 0x28
    )
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = InputFixture(devices: [device])
    input.state = .listening
    var dispatched: [AgentAction] = []
    let model = fixtureRemoteModel(hid: input, storeURL: directory.appending(path: "configuration.json")) { action, _ in
        dispatched.append(action)
    }
    model.refreshPermissions()
    model.selectDevice(device)

    model.startLearning()
    input.press(device, enter)
    #expect(model.editableRemote?.keys.count == 1)
    model.saveConfigurationChanges()

    model.startLearning()
    model.setDiagnosing(true)
    #expect(model.learning == nil)
    model.startLearning()
    #expect(model.learning == nil)
    let count = model.activity.count
    input.press(device, enter)
    model.pressVirtualKey("ok")
    #expect(model.activity.count == count + 1)
    #expect(!model.isRunning)
    #expect(dispatched.isEmpty)

    model.setDiagnosing(false)
    model.isEnabled = false
    model.pressVirtualKey("ok")
    #expect(!model.isRunning)
    model.isEnabled = true
    model.pressVirtualKey("ok")
    try await waitForAction(on: model)
    #expect(try dispatched == [#require(AgentProfile.defaults.actions["ok"])])
    input.onDevices([])
    model.pressVirtualKey("ok")
    #expect(!model.isRunning)
}

@Test @MainActor
func firstRunDetectsDeviceBeforeAuthorizationAndOnlyFinishesWhenReady() {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Xiaomi Remote")
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = InputFixture(devices: [device])
    var allowPost = false
    var allowAccessibility = false
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: directory.appending(path: "configuration.json"),
        permissions: .init(postEvents: { allowPost }, accessibility: { allowAccessibility }),
        runAction: { _, _ in }
    )

    model.refreshPermissions()
    let beforeAuthorization = SetupReadiness(model: model)
    #expect(beforeAuthorization.connected)
    #expect(!beforeAuthorization.inputMonitoring)
    #expect(!beforeAuthorization.canTestButtons)
    #expect(!beforeAuthorization.canFinish)
    #expect(SetupStage.ready.restored(hasModel: true, readiness: beforeAuthorization) == .permissions)

    input.state = .listening
    allowPost = true
    model.refreshPermissions()
    #expect(!SetupReadiness(model: model).canTestButtons)
    #expect(!SetupReadiness(model: model).canFinish)

    allowAccessibility = true
    input.state = .failed(-1)
    model.refreshPermissions()
    #expect(SetupReadiness(model: model).hasPermissions)
    #expect(!SetupReadiness(model: model).canTestButtons)
    #expect(!SetupReadiness(model: model).canFinish)
    #expect(SetupStage.permissions.restored(hasModel: true, readiness: SetupReadiness(model: model)) == .permissions)

    input.onMonitorState(.listening)
    #expect(!model.hasVerifiedInput)
    let ready = SetupReadiness(model: model)
    #expect(ready.canTestButtons)
    #expect(!ready.canFinish)
    #expect(SetupStage.permissions.restored(hasModel: true, readiness: ready) == .ready)
    #expect(SetupStage.ready.restored(hasModel: true, readiness: ready) == .ready)
    #expect(SetupStage.welcome.restored(hasModel: true, readiness: ready) == .welcome)

    input.onAmbiguousDevices([device])
    #expect(!SetupReadiness(model: model).connected)
    #expect(!SetupReadiness(model: model).canTestButtons)
    #expect(!SetupReadiness(model: model).canFinish)

    input.onDevices([])
    let disconnected = SetupReadiness(model: model)
    #expect(!disconnected.connected)
    #expect(SetupStage.permissions.restored(hasModel: true, readiness: disconnected) == .permissions)
    #expect(SetupStage.ready.restored(hasModel: true, readiness: disconnected) == .permissions)
    #expect(SetupStage.permissions.restored(hasModel: false, readiness: disconnected) == .remote)
}

@Test @MainActor
func replacingTheSelectedRemoteKeepsAppAuthorization() throws {
    let first = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Xiaomi Remote", serial: "first")
    let second = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Xiaomi Remote", serial: "second")
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = directory.appending(path: "configuration.json")
    let input = InputFixture(devices: [first])
    input.state = .listening
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: store,
        permissions: .init(
            postEvents: { true },
            accessibility: { true },
            listenEvents: { true }
        ),
        runAction: { _, _ in }
    )

    model.refreshPermissions()
    #expect(model.connectedDevice == first)
    input.onDevices([])
    #expect(!model.connected)
    #expect(SetupReadiness(model: model).hasPermissions)

    input.onDevices([second])
    #expect(model.connectedDevice == second)
    #expect(input.selectedDevice == second)
    let replacement = SetupReadiness(model: model)
    #expect(replacement.canTestButtons)
    #expect(!replacement.canFinish)
    #expect(model.requestedPermission == nil)
    let persisted = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: store))
    #expect(persisted.selectedDevice == second)
}
