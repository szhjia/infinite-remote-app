import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

@MainActor
final class InputFixture: RemoteInputSource {
    let devices: [DeviceID]
    var state: InputMonitorState = .permission
    var onDevices: ([DeviceID]) -> Void = { _ in }
    var onMonitorState: (InputMonitorState) -> Void = { _ in }
    var onEvent: (DeviceID, RemoteInputEvent) -> Void = { _, _ in }
    var onAmbiguousDevices: (Set<DeviceID>) -> Void = { _ in }
    var capturesKeyboard = false
    var capturedUsages: Set<Int>?

    func captures(_ input: InputCode, from _: RemoteInputOrigin?) -> Bool {
        capturesKeyboard && (capturedUsages.map { $0.contains(input.keyboardUsage ?? 0) } ?? true)
    }

    func press(_ device: DeviceID, _ input: InputCode) {
        onEvent(device, .pressed(input))
    }

    var selectedDevice: DeviceID?

    init(devices: [DeviceID]) {
        self.devices = devices
    }

    func refresh() -> InputMonitorState {
        onDevices(devices)
        return state
    }
}

@MainActor
func waitForAction(on model: RemoteModel) async throws {
    try #require(model.isRunning)
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(2))
    while model.isRunning, clock.now < deadline {
        try await clock.sleep(for: .milliseconds(5))
    }
    try #require(!model.isRunning)
}

@MainActor
func waitUntil(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
    let clock = ContinuousClock()
    // The timeout detects a stalled transition; the behavior under test is the state, not main-actor scheduling
    // latency.
    let deadline = clock.now.advanced(by: .seconds(10))
    while !condition(), clock.now < deadline {
        try await clock.sleep(for: .milliseconds(5))
    }
    try #require(condition(), sourceLocation: sourceLocation)
}
