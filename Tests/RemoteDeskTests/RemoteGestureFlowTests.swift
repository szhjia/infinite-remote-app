import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

@Test @MainActor
func powerDispatchesExactlyOneActionAndDropsInterruptedPresses() async throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米 2 Pro")
    let code = InputCode(collectionPage: 12, collectionUsage: 1, page: 12, usage: 0x30, report: 1, value: 1)
    let origin = RemoteInputOrigin(endpoint: 8, cookie: 1)
    let input = InputFixture(devices: [device])
    input.state = .listening
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    var dispatched: [AgentAction] = []
    var gestureTime: ContinuousClock.Instant?
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: directory.appending(path: "configuration.json"),
        powerHoldDelay: .milliseconds(50),
        gestureNow: { gestureTime ?? .now },
        runAction: { action, _ in dispatched.append(action) }
    )
    model.refreshPermissions()
    model.selectSlot("power")
    model.startLearning()
    input.onEvent(device, .pressed(code, origin: origin))
    input.onEvent(device, .released(code, origin: origin))
    #expect(model.saveConfigurationChanges())

    gestureTime = .now
    input.onEvent(device, .pressed(code, origin: origin))
    #expect(dispatched.isEmpty)
    input.onEvent(device, .released(code, origin: origin))
    gestureTime = nil
    try await waitForAction(on: model)
    try #require(dispatched == [.toggleDisplays])

    input.onEvent(device, .pressed(code, origin: origin))
    input.onEvent(device, .pressed(code, origin: origin))
    try await waitUntil { dispatched.count == 2 && !model.isRunning }
    input.onEvent(device, .released(code, origin: origin))
    #expect(dispatched == [.toggleDisplays, .lockScreen])

    input.onEvent(device, .pressed(code, origin: origin))
    model.isEnabled = false
    model.isEnabled = true
    input.onEvent(device, .released(code, origin: origin))
    input.onEvent(device, .pressed(code, origin: origin))
    input.onEvent(device, .endpointClosed(origin.endpoint))
    try await Task.sleep(for: .milliseconds(80))
    #expect(dispatched == [.toggleDisplays, .lockScreen])
}

@Test @MainActor
func xiaomiButtonsWorkWithoutLearningAndUseTheSavedAction() async throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米 2 Pro")
    let input = InputFixture(devices: [device])
    input.state = .listening
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    var dispatched: [AgentAction] = []
    let model = fixtureRemoteModel(hid: input, storeURL: directory.appending(path: "configuration.json")) { action, _ in
        dispatched.append(action)
    }
    model.refreshPermissions()
    func press(_ usage: Int) {
        input.press(device, InputCode(
            collectionPage: 1,
            collectionUsage: 6,
            page: 7,
            usage: Int(UInt32.max),
            report: 1,
            value: usage
        ))
    }

    press(0x80)
    try await waitForAction(on: model)
    press(0x81)
    try await waitForAction(on: model)
    #expect(dispatched == [.volumeUp, .volumeDown])
    press(0x52)
    #expect(model.hardwarePress?.key == "up")
    #expect(!model.isRunning) // The system already delivers this arrow event.
    var openedSwitcher = false
    model.onSwitchApps = { openedSwitcher = true }
    press(0x65)
    #expect(!openedSwitcher)

    model.setAction(.showDesktop, for: "plus")
    #expect(model.hasConfigurationChanges)
    #expect(model.saveConfigurationChanges(as: "自定义"))
    input.capturesKeyboard = true
    press(0x80)
    try await waitForAction(on: model)
    #expect(dispatched == [.volumeUp, .volumeDown, .showDesktop])
    #expect(model.editableRemote?.keys.isEmpty == true)
}

@Test(arguments: [0x35, 0x65]) @MainActor
func xiaomiChooserStaysOpenAfterOnePressWithMultipleHIDReports(usage: Int) throws {
    let key = try #require([0x35: "tv", 0x65: "menu"][usage])
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米 2 Pro")
    let array = InputCode(
        collectionPage: 1,
        collectionUsage: 6,
        page: 7,
        usage: Int(UInt32.max),
        report: 1,
        value: usage
    )
    let direct = InputCode(
        collectionPage: 1,
        collectionUsage: 6,
        page: 7,
        usage: usage,
        report: 1,
        value: 1
    )
    let packed = InputCode(
        collectionPage: 1,
        collectionUsage: 6,
        page: 7,
        usage: Int(UInt32.max),
        report: 1,
        value: usage << 16
    )
    let packedOrigin = RemoteInputOrigin(endpoint: 8, cookie: 3)
    let arrayOrigin = RemoteInputOrigin(endpoint: 8, cookie: 1)
    let directOrigin = RemoteInputOrigin(endpoint: 8, cookie: 2)
    let input = InputFixture(devices: [device])
    input.state = .listening
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: directory.appending(path: "configuration.json"),
        foregroundApp: .finder,
        runAction: { _, _ in }
    )
    model.refreshPermissions()
    var visible = false
    var toggles = 0
    model.onSwitchApps = {
        visible = true
        toggles += 1
    }
    model.onShowMedia = {
        visible = true
        toggles += 1
    }
    model.onMediaKey = { slot, _ in
        guard visible, slot == key else { return false }
        visible = false
        toggles += 1
        return true
    }

    input.onEvent(device, .pressed(array, origin: arrayOrigin))
    input.onEvent(device, .pressed(direct, origin: directOrigin))
    input.onEvent(device, .pressed(packed, origin: packedOrigin))
    #expect(visible)
    #expect(toggles == 1)
    input.onEvent(device, .released(array, origin: arrayOrigin))
    input.onEvent(device, .released(direct, origin: directOrigin))
    input.onEvent(device, .released(packed, origin: packedOrigin))
    #expect(visible)

    input.onEvent(device, .pressed(direct, origin: directOrigin))
    input.onEvent(device, .pressed(array, origin: arrayOrigin))
    #expect(!visible)
    #expect(toggles == 2)
}

@Test(arguments: [false, true]) @MainActor
func xiaomiHomeReportsAreOnePressDuringLearningAndAfterRemapping(directFirst: Bool) throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米 2 Pro")
    let array = InputCode(
        collectionPage: 1,
        collectionUsage: 6,
        page: 7,
        usage: Int(UInt32.max),
        report: 1,
        value: 0x4A
    )
    let direct = InputCode(
        collectionPage: 1,
        collectionUsage: 6,
        page: 7,
        usage: 0x4A,
        report: 1,
        value: 1
    )
    let reports: [(InputCode, RemoteInputOrigin)] = [
        (array, .init(endpoint: 8, cookie: 1)),
        (direct, .init(endpoint: 8, cookie: 2))
    ]
    let learningOrder = directFirst ? Array(reports.reversed()) : reports
    let input = InputFixture(devices: [device])
    input.state = .listening
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: directory.appending(path: "configuration.json"),
        runAction: { _, _ in }
    )
    model.refreshPermissions()
    var switches = 0
    var mediaOpenings = 0
    model.onSwitchApps = { switches += 1 }
    model.onShowMedia = { mediaOpenings += 1 }

    model.selectSlot("tv")
    model.startLearning()
    try #require(model.learning == "tv")
    for (code, origin) in learningOrder {
        input.onEvent(device, .pressed(code, origin: origin))
    }
    #expect(switches == 0)
    #expect(mediaOpenings == 0)
    #expect(model.editableRemote?.input(for: "tv") == nil)
    #expect(model.calibrationConflict?.previous == "home")
    #expect(!model.saveConfigurationChanges())
    model.resolveCalibrationConflict(transfer: true)
    #expect(model.editableRemote?.input(for: "tv") == learningOrder[0].0)
    try #require(model.saveConfigurationChanges())
    for (code, origin) in learningOrder {
        input.onEvent(device, .released(code, origin: origin))
    }

    // The unrecorded report can arrive first on the next physical press.
    for (code, origin) in learningOrder.reversed() {
        input.onEvent(device, .pressed(code, origin: origin))
    }
    #expect(switches == 0)
    #expect(mediaOpenings == 1)
}

@Test @MainActor
func xiaomiDirectionsRouteOneSwitcherMovePerPhysicalPress() throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米 2 Pro")
    let input = InputFixture(devices: [device])
    input.state = .listening
    input.capturesKeyboard = true
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var catalog = RemoteCatalog(directory: directory.appending(path: "RemoteModels"))
    let package = try #require(Bundle.module.url(
        forResource: "xiaomi-2-pro",
        withExtension: nil,
        subdirectory: "Fixtures/Packages"
    ))
    _ = try catalog.install(package, configuredSlotsByModel: [:])
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: directory.appending(path: "configuration.json"),
        foregroundApp: .finder
    ) { action, _ in
        Issue.record("Unexpected action while switching apps: \(action)")
    }
    model.refreshPermissions()
    var visible = false
    var moves: [String] = []
    model.onSwitchApps = { visible = true }
    model.onMediaKey = { slot, nativeKeyboard in
        guard visible else { return false }
        #expect(!nativeKeyboard)
        moves.append(slot)
        return true
    }
    input.press(device, .init(collectionPage: 1, collectionUsage: 6, page: 7, usage: 0x65, report: 1, value: 1))
    try #require(visible)

    for (slot, usage) in [("right", 0x4F), ("left", 0x50), ("down", 0x51), ("up", 0x52)] {
        let array = InputCode(
            collectionPage: 1,
            collectionUsage: 6,
            page: 7,
            usage: Int(UInt32.max),
            report: 1,
            value: usage
        )
        let discrete = InputCode(
            collectionPage: 1,
            collectionUsage: 6,
            page: 7,
            usage: usage,
            report: 1,
            value: 1
        )
        let reports = [(array, RemoteInputOrigin(endpoint: 8, cookie: 1)),
                       (discrete, RemoteInputOrigin(endpoint: 8, cookie: usage))]
        moves.removeAll()
        for order in [reports, Array(reports.reversed())] {
            for (code, origin) in order {
                input.onEvent(device, .pressed(code, origin: origin))
            }
            for (code, origin) in order {
                input.onEvent(device, .released(code, origin: origin))
            }
        }
        #expect(moves == [slot, slot])
    }
}

@Test @MainActor
func mediaAndRunningAppChoosersConsumeNavigationBeforeConfiguredActions() throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米 2 Pro")
    let television = InputCode(collectionPage: 12, collectionUsage: 1, page: 12, usage: 0x61, report: 1, value: 1)
    let right = InputCode(collectionPage: 12, collectionUsage: 1, page: 12, usage: 0x42, report: 1, value: 1)
    let menu = InputCode(collectionPage: 12, collectionUsage: 1, page: 12, usage: 0x45, report: 1, value: 1)
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = InputFixture(devices: [device])
    input.state = .listening
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: directory.appending(path: "configuration.json"),
        foregroundApp: .finder
    ) { action, _ in
        Issue.record("Unexpected action while selecting media: \(action)")
    }
    model.refreshPermissions()
    for (slot, code) in [("tv", television), ("right", right), ("menu", menu)] {
        model.selectSlot(slot)
        model.startLearning()
        input.press(device, code)
    }
    try #require(model.saveConfigurationChanges())

    var showing = false
    var switchingApps = false
    var navigation: [String] = []
    model.onShowMedia = { showing = true }
    model.onSwitchApps = {
        showing = true
        switchingApps = true
    }
    model.onDismissMedia = { showing = false }
    model.onMediaKey = { slot, nativeKeyboard in
        guard showing else { return false }
        #expect(!nativeKeyboard)
        navigation.append(slot)
        return true
    }
    input.press(device, television)
    #expect(showing)
    input.press(device, right)
    #expect(navigation == ["right"])
    #expect(!model.isRunning)
    model.isEnabled = false
    #expect(!showing)
    model.isEnabled = true
    input.press(device, menu)
    #expect(showing && switchingApps)
    input.press(device, right)
    #expect(navigation == ["right", "right"])
}

@Test @MainActor
func gestureDispatchSeparatesTapsAndHoldsAndCancelsPendingWork() async throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米 2 Pro")
    let input = InputFixture(devices: [device])
    input.state = .listening
    input.capturesKeyboard = true
    input.capturedUsages = [0x28]
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    var actions: [AgentAction] = []
    var gestureTime: ContinuousClock.Instant?
    let doubleClickDelay: Duration = .milliseconds(300)
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: folder.appending(path: "configuration.json"),
        doubleClickDelay: doubleClickDelay,
        gestureNow: { gestureTime ?? .now },
        runAction: { action, _ in actions.append(action) }
    )
    model.refreshPermissions()
    model.setAction(.showDesktop, for: "ok")
    model.setAction(.lockScreen, for: "ok-double")
    model.setAction(.toggleDisplays, for: "ok-long")
    model.setAction(.showDesktop, for: "voice-double")
    model.setAction(.showDesktop, for: "minus-long")
    model.setAction(.dictation, for: "ok")
    #expect(model.editableActions["voice-double"] == nil)
    #expect(model.editableActions["minus-long"] == nil)
    #expect(model.editableActions["ok"] == .showDesktop)
    try #require(model.saveConfigurationChanges(as: "手势"))

    let code = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: 0x28, report: 1, value: 1)
    let origin = RemoteInputOrigin(endpoint: 9, cookie: 1)
    func press() {
        input.onEvent(device, .pressed(code, origin: origin))
        #expect(model.pressedHardwareKey == "ok")
    }
    func release() {
        let previousRelease = model.lastKeyRelease
        input.onEvent(device, .released(code, origin: origin))
        #expect(model.pressedHardwareKey == nil)
        #expect(model.lastKeyRelease?.key == "ok")
        #expect(model.lastKeyRelease != previousRelease)
    }
    func tap() {
        press()
        release()
    }
    func gestureSequence(_ events: () -> Void) {
        // Keep synthetic HID edges together even if the test runner is descheduled.
        gestureTime = .now
        defer { gestureTime = nil }
        events()
    }

    gestureSequence {
        tap()
        #expect(!model.isRunning)
        tap()
    }
    try await waitUntil { actions.count == 1 && !model.isRunning }
    #expect(actions == [.lockScreen])

    gestureSequence { tap() }
    try await waitUntil { actions.count == 2 && !model.isRunning }
    #expect(actions == [.lockScreen, .showDesktop])

    gestureSequence {
        tap()
        press()
    }
    try await waitUntil { actions.count == 3 && !model.isRunning }
    release()
    #expect(actions == [.lockScreen, .showDesktop, .toggleDisplays])

    gestureSequence {
        tap()
        model.setDiagnosing(true)
        model.setDiagnosing(false)
        tap()
        input.onEvent(device, .endpointClosed(origin.endpoint))
    }
    try await Task.sleep(for: doubleClickDelay + .milliseconds(50))
    #expect(actions.count == 3)

    let previousRelease = model.lastKeyRelease
    press()
    input.onEvent(device, .endpointClosed(origin.endpoint))
    #expect(model.pressedHardwareKey == nil)
    #expect(model.lastKeyRelease == previousRelease)

    // Completing a double-click must not replace the feedback of a newer held key.
    let right = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: 0x4F, report: 1, value: 1)
    gestureSequence {
        tap()
        press()
        input.press(device, right)
        input.onEvent(device, .released(code, origin: origin))
    }
    #expect(model.hardwarePress?.key == "right")
    #expect(model.pressedHardwareKey == "right")
    input.onEvent(device, .released(right))
    #expect(model.pressedHardwareKey == nil)
    #expect(model.lastKeyRelease?.key == "right")
    try await waitUntil { actions.count == 4 && !model.isRunning }
    #expect(actions.last == .lockScreen)
}
