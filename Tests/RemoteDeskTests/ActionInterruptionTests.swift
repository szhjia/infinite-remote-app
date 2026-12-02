import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

@Test(arguments: ["pause", "diagnostics", "calibration", "monitoring loss", "disconnect"]) @MainActor
func ordinaryActionMustNotStartAfterInputIsInterrupted(_ interruption: String) async throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Test remote")
    let input = InputFixture(devices: [device])
    input.state = .listening
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var dispatched: [AgentAction] = []
    let model = fixtureRemoteModel(hid: input, storeURL: directory.appending(path: "configuration.json")) { action, _ in
        dispatched.append(action)
    }
    model.refreshPermissions()
    let home = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: 0x4A, report: 1, value: 1)

    input.press(device, home)
    try #require(model.isRunning)
    #expect(dispatched.isEmpty)

    // Interrupt input before the scheduled action gets a turn on MainActor.
    switch interruption {
    case "pause":
        model.stopResponding()
        model.isEnabled = true
    case "diagnostics":
        model.setDiagnosing(true)
        model.setDiagnosing(false)
    case "calibration":
        model.selectSlot("back")
        model.startLearning()
        try #require(model.learning == "back")
    case "monitoring loss":
        input.onMonitorState(.permission)
        input.onMonitorState(.listening)
    case "disconnect":
        input.onDevices([])
        input.onDevices([device])
    default:
        Issue.record("Unknown interruption")
    }

    try await waitUntil { !model.isRunning }
    #expect(dispatched.isEmpty)

    model.cancelLearning()
    model.pressVirtualKey("home")
    try await waitForAction(on: model)
    #expect(dispatched == [.openFinder])
}

@Test @MainActor
func pausingKeepsStartedActionSerializedUntilItReturns() async throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Test remote")
    let input = InputFixture(devices: [device])
    input.state = .listening
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var started = 0
    var completion: CheckedContinuation<Void, Never>?
    defer { completion?.resume() }
    let model = fixtureRemoteModel(hid: input, storeURL: directory.appending(path: "configuration.json")) { _, _ in
        started += 1
        if started == 1 {
            await withCheckedContinuation { completion = $0 }
        }
    }
    model.refreshPermissions()

    model.pressVirtualKey("home")
    try await waitUntil { completion != nil }
    model.stopResponding()
    model.isEnabled = true
    #expect(model.isRunning)
    model.pressVirtualKey("home")

    let firstCompletion = try #require(completion)
    completion = nil
    firstCompletion.resume()
    try await waitUntil { !model.isRunning }
    #expect(started == 1)

    model.pressVirtualKey("home")
    try await waitForAction(on: model)
    #expect(started == 2)
}
