import Foundation
import Observation
import RemoteCore

struct RemoteKeyRelease: Equatable {
    let id = UUID()
    let key: String
}

struct RemoteHardwarePress {
    enum Phase: Equatable {
        case down, holding, shortPress, doublePress, longPress
    }

    let key: String
    let phase: Phase
}

enum DiagnosticSource: Hashable {
    case buttonTest, setup
}

extension RemoteModel {
    struct Activity: Identifiable {
        let id = UUID()
        let time: Date
        let text: String
    }

    typealias HardwarePress = RemoteHardwarePress

    fileprivate struct HardwareDown {
        let key: String
        let code: InputCode
        let origin: RemoteInputOrigin?
        let time: ContinuousClock.Instant
    }

    @MainActor @Observable
    final class HardwareState {
        fileprivate var sources: Set<DiagnosticSource> = []
        fileprivate var diagnosticSignal: (device: DeviceID, key: String)?
        fileprivate var press: HardwarePress?
        fileprivate var lastRelease: RemoteKeyRelease?
        fileprivate var down: HardwareDown?
        fileprivate var task: Task<Void, Never>?
    }

    var isDiagnosing: Bool {
        !hardware.sources.isEmpty
    }

    var hardwarePress: HardwarePress? {
        hardware.press
    }

    var pressedHardwareKey: String? {
        hardware.down?.key
    }

    var lastKeyRelease: RemoteKeyRelease? {
        hardware.lastRelease
    }

    func registerKeyRelease(_ key: String) {
        hardware.lastRelease = RemoteKeyRelease(key: key)
    }

    func registerDoublePress(_ key: String) {
        guard hardware.down == nil, hardware.press?.key == key else { return }
        hardware.task?.cancel()
        hardware.press = HardwarePress(key: key, phase: .doublePress)
        scheduleHardwareClear()
    }

    func interruptHardwarePress(matching matches: (InputCode, RemoteInputOrigin?) -> Bool) {
        if let down = hardware.down, matches(down.code, down.origin) {
            clearHardwarePress()
        }
    }

    var hasVerifiedInput: Bool {
        guard let device = connectedDevice else { return false }
        return config.verifiedRemoteDevices?.contains(device) == true || hardware.diagnosticSignal?.device == device
    }

    var diagnosticKeyID: String? {
        guard canReadKeys, let signal = hardware.diagnosticSignal, signal.device == connectedDevice else { return nil }
        return signal.key
    }

    var diagnosticKeyName: String? {
        guard let key = diagnosticKeyID else { return nil }
        return keys.first { $0.id == key }?.name
    }

    func setDiagnosing(_ active: Bool, for source: DiagnosticSource = .buttonTest) {
        if active, !isDiagnosing {
            cancelPendingAction()
            hardware.diagnosticSignal = nil
            aliasedPresses.removeAll()
            clearHardwarePress()
            cancelLearning()
            cancelDictation()
            cancelGestures()
            onDismissMedia?()
        }
        if active {
            hardware.sources.insert(source)
        } else {
            hardware.sources.remove(source)
        }
        updateCapture()
    }

    func showHardwarePress(_ key: String, code: InputCode, origin: RemoteInputOrigin?) {
        if let down = hardware.down, down.code == code, down.origin == origin {
            return
        }
        hardware.task?.cancel()
        let time = ContinuousClock.now
        let holdDelay = keys.contains { $0.id == key && $0.longPress == true } ? powerHoldDelay : dictation.holdDelay
        hardware.down = HardwareDown(key: key, code: code, origin: origin, time: time)
        hardware.press = HardwarePress(key: key, phase: .down)
        hardware.task = Task { [weak self] in
            do {
                try await Task.sleep(until: time.advanced(by: holdDelay), clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.hardware.press = HardwarePress(key: key, phase: .holding)
                try await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.clearHardwarePress()
            } catch { return }
        }
    }

    func finishHardwarePress(_ code: InputCode, origin: RemoteInputOrigin?) {
        guard let down = hardware.down, down.code == code, down.origin == origin else { return }
        let duration = down.time.duration(to: .now)
        hardware.task?.cancel()
        hardware.down = nil
        registerKeyRelease(down.key)
        if isDiagnosing, let device = connectedDevice {
            hardware.diagnosticSignal = (device, down.key)
            if config.verifiedRemoteDevices?.contains(device) != true {
                var updated = config
                updated.verifiedRemoteDevices = (updated.verifiedRemoteDevices ?? []) + [device]
                save(updated)
            }
        }
        let holdDelay = keys.contains { $0.id == down.key && $0.longPress == true } ? powerHoldDelay : dictation
            .holdDelay
        hardware.press = HardwarePress(key: down.key, phase: duration >= holdDelay ? .longPress : .shortPress)
        scheduleHardwareClear()
    }

    private func scheduleHardwareClear() {
        hardware.task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.clearHardwarePress()
        }
    }

    func clearHardwarePress() {
        hardware.task?.cancel()
        hardware.task = nil
        hardware.down = nil
        hardware.press = nil
    }
}
