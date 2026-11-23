import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

@MainActor
private final class DictationFixture: DictationSession {
    var starts = 0
    var stops = 0
    var sends = 0
    var cancellations = 0
    var resultReady = false
    var contextChanged = false

    func begin() -> any DictationSession {
        starts += 1
        return self
    }

    func isRecording() throws -> Bool {
        if contextChanged {
            throw DictationFailure.contextChanged
        }
        return true
    }

    func stop() throws {
        if contextChanged {
            throw DictationFailure.contextChanged
        }
        stops += 1
    }

    func submitTranscriptIfReady() throws -> DictationSubmission {
        if contextChanged {
            throw DictationFailure.contextChanged
        }
        guard resultReady else { return .waitingForTranscript }
        if sends == 0 {
            sends += 1
            return .awaitingConfirmation
        }
        return .confirmed
    }

    func cancel() {
        cancellations += 1
    }
}

@Test @MainActor
func voiceShortPressDoesNotRecordAndPhysicalReleaseSubmitsOnlyOnce() async throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米 2 Pro")
    let code = InputCode(collectionPage: 12, collectionUsage: 1, page: 12, usage: 5, report: 1, value: 1)
    let input = InputFixture(devices: [device])
    input.state = .listening
    let driver = DictationFixture()
    let dictation = DictationController(holdDelay: .milliseconds(15), begin: driver.begin)
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: directory.appending(path: "configuration.json"),
        dictation: dictation,
        runAction: { _, _ in }
    )
    model.refreshPermissions()
    model.setAction(.dictation, for: "voice")
    try #require(model.saveConfigurationChanges(as: "Legacy dictation"))
    model.selectSlot("voice")
    model.startLearning()
    input.onEvent(device, .pressed(code))
    input.onEvent(device, .released(code))
    model.saveConfigurationChanges()

    input.onEvent(device, .pressed(code))
    #expect(model.hardwarePress?.key == "voice")
    #expect(model.hardwarePress?.phase == .down)
    input.onEvent(device, .released(code))
    #expect(model.hardwarePress?.phase == .shortPress)
    #expect(dictation.phase == .idle)
    #expect(driver.starts == 0)

    let origin = RemoteInputOrigin(endpoint: 11, cookie: 2)
    input.onEvent(device, .pressed(code, origin: origin))
    input.onEvent(device, .pressed(code, origin: origin))
    try await waitUntil { dictation.phase == .recording && model.hardwarePress?.phase == .holding }
    #expect(driver.starts == 1)
    input.onEvent(device, .released(code, origin: .init(endpoint: 12, cookie: 2)))
    #expect(dictation.phase == .recording)
    #expect(model.hardwarePress?.phase == .holding)
    input.onEvent(device, .released(code, origin: origin))
    input.onEvent(device, .released(code, origin: origin))
    #expect(dictation.phase == .transcribing)
    #expect(model.hardwarePress?.phase == .longPress)
    #expect(driver.sends == 0)
    driver.resultReady = true
    try await waitUntil { dictation.phase == .sent }
    #expect(driver.stops == 1)
    #expect(driver.sends == 1)
    #expect(model.activity.contains { $0.text == L10n.format("松开 · %@%@", "语音 · ", code.label) })
}

@Test(arguments: [true, false]) @MainActor
func xiaomiKeyboardF5ShowsLongPressWithoutStartingOrSubmittingAXDictation(_ arrayReport: Bool) async throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米 2 Pro")
    let code = InputCode(
        collectionPage: 1,
        collectionUsage: 6,
        page: 7,
        usage: arrayReport ? Int(UInt32.max) : 0x3E,
        report: 1,
        value: arrayReport ? 0x3E : 1
    )
    let input = InputFixture(devices: [device])
    input.state = .listening
    let driver = DictationFixture()
    let dictation = DictationController(holdDelay: .milliseconds(15), begin: driver.begin)
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: directory.appending(path: "configuration.json"),
        dictation: dictation,
        runAction: { _, _ in }
    )
    model.refreshPermissions()
    model.selectSlot("voice")
    model.startLearning()
    input.onEvent(device, .pressed(code))
    input.onEvent(device, .released(code))
    model.saveConfigurationChanges()

    input.onEvent(device, .pressed(code))
    try await waitUntil { model.hardwarePress?.phase == .holding }
    input.onEvent(device, .released(code))

    #expect(model.hardwarePress?.phase == .longPress)
    #expect(dictation.phase == .idle)
    #expect(driver.starts == 0)
    #expect(driver.sends == 0)
}

@Test(arguments: ["disconnect", "pause", "context", "permission", "ambiguity", "endpoint"]) @MainActor
func dictationNeverSubmitsAfterAnInterruption(_ interruption: String) async throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米 2 Pro")
    let code = InputCode(collectionPage: 12, collectionUsage: 1, page: 12, usage: 5, report: 1, value: 1)
    let input = InputFixture(devices: [device])
    input.state = .listening
    let driver = DictationFixture()
    let dictation = DictationController(holdDelay: .zero, begin: driver.begin)
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = fixtureRemoteModel(
        hid: input,
        storeURL: directory.appending(path: "configuration.json"),
        dictation: dictation,
        runAction: { _, _ in }
    )
    model.refreshPermissions()
    model.setAction(.dictation, for: "voice")
    try #require(model.saveConfigurationChanges(as: "Legacy dictation"))
    model.selectSlot("voice")
    model.startLearning()
    input.onEvent(device, .pressed(code))
    input.onEvent(device, .released(code))
    model.saveConfigurationChanges()
    let origin = RemoteInputOrigin(endpoint: 19, cookie: 1)
    input.onEvent(device, .pressed(code, origin: origin))
    try await waitUntil { dictation.phase == .recording }
    input.onEvent(device, .released(code, origin: origin))
    #expect(dictation.phase == .transcribing)

    switch interruption {
    case "disconnect": input.onDevices([])
    case "pause": model.isEnabled = false
    case "context": driver.contextChanged = true
    case "permission": input.onMonitorState(.permission)
    case "ambiguity": input.onAmbiguousDevices([device])
    case "endpoint": input.onEvent(device, .endpointClosed(19))
    default: Issue.record("Unexpected interruption")
    }
    driver.resultReady = true
    try await waitUntil { !dictation.phase.active }
    #expect(driver.sends == 0)
    #expect(driver.cancellations == 1)
}

@Test @MainActor
func dictationRefusesAnExistingDraftBeforeOpeningSession() async throws {
    let dictation = DictationController(holdDelay: .zero, begin: { throw DictationFailure.draft })
    dictation.press()
    try await waitUntil { !dictation.phase.active }
    #expect(dictation.phase == .failed(DictationFailure.draft.localizedDescription))
    dictation.release()
    #expect(dictation.phase != .sent)
}

@Test @MainActor
func systemShortcutRequiresTheSameEnabledCombination() throws {
    let original = SystemHotKey(keyCode: 120, flags: 262_144)
    let rebound = SystemHotKey(keyCode: 120, flags: 524_288)
    try SystemActions.validate(original, enabled: [original])
    #expect(throws: SystemActions.Failure.shortcutChanged) { try SystemActions.validate(original, enabled: [rebound]) }
    #expect(throws: SystemActions.Failure.shortcutChanged) { try SystemActions.validate(original, enabled: []) }
}
