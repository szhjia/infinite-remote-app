import Foundation
import RemoteCore
@testable import RemoteDesk

let navigationWithVoice = RemoteKeyboardCapture.navigation([0x35, 0x3E, 0x4A, 0x4F, 0x50, 0x51, 0x52, 0x66])

@MainActor
final class RoutingFixture: RemoteInputSource {
    struct ShortcutEdge {
        let shortcut: KeyboardShortcut
        let down: Bool
        let pid: pid_t
    }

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
    var shortcutEdges: [ShortcutEdge] = []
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
        captured && (source == origin || source.map(additionalCapturedOrigins.contains) == true) &&
            !(preservesNativeF5 && input.isKeyboardF5)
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

    func model(
        in folder: URL,
        finderViewSupported: Bool = true,
        isChatGPTEnabled: Bool = true,
        powerHoldDelay: Duration = .milliseconds(45),
        doubleClickDelay: Duration = .milliseconds(60),
        codexAccess: CodexConversationControl.Access = .system,
        qqMusic: QQMusicNavigation = QQMusicNavigation()
    ) -> RemoteModel {
        seedInstalledLegacyModel(in: folder.appending(path: "RemoteModels"))
        let model = RemoteModel(
            hid: self,
            storeURL: folder.appending(path: "configuration.json"),
            permissions: .init(postEvents: { true }, accessibility: { self.accessibilityAllowed }),
            powerHoldDelay: powerHoldDelay,
            doubleClickDelay: doubleClickDelay,
            gestureNow: { self.gestureTime ?? .now },
            foreground: { self.focus },
            isChatGPTEnabled: isChatGPTEnabled,
            finderSupportsNavigation: { _ in finderViewSupported },
            startSystemDictation: { context in
                self.systemDictationTargets.append(context.pid)
                if let failure = self.systemDictationFailure {
                    throw failure
                }
                return try self.dictationHandler?(context) ?? self.systemDictationOutcome
            },
            postVoice: { self.voice.append(($0, $1)) },
            postShortcutEdge: { shortcut, down, pid in
                self.shortcutEdges.append(ShortcutEdge(shortcut: shortcut, down: down, pid: pid))
            },
            qqMusic: qqMusic,
            microphoneRequirements: .init(
                bluetoothAuthorized: { self.microphoneBluetoothAuthorized },
                loopbackAvailable: { self.microphoneLoopbackAvailable }
            ),
            codexAccess: codexAccess,
            runVideo: { command, context, current in
                try await Task.sleep(for: .milliseconds(10))
                guard context.sameRoute(as: current()) else { throw AgentRunner.Failure.focusChanged }
                self.executed.append((.videoNavigation(command), context.bundleID))
            },
            runAction: { self.executed.append(($0, $1?.bundleID)) }
        )
        model.refreshPermissions()
        return model
    }
}

@MainActor
func waitForRouting(timeout: Duration = .seconds(2), _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
}
