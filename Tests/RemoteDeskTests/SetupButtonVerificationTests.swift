import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

struct SetupButtonVerificationTests {
    @Test(arguments: [true, false]) @MainActor
    func aPhysicalPressAndReleaseVerifiesTheSelectedRemoteWhileEitherWindowRemainsOpen(
        closeSetupFirst: Bool
    ) throws {
        let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Xiaomi Remote")
        let signal = InputCode(
            collectionPage: 1, collectionUsage: 6, page: 7, usage: Int(UInt32.max), report: 1, value: 0x28
        )
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appending(path: "configuration.json")
        seedInstalledLegacyModel(in: directory.appending(path: "RemoteModels"))

        let input = InputFixture(devices: [device])
        input.state = .listening
        func open() -> RemoteModel {
            let model = RemoteModel(
                hid: input, storeURL: storeURL,
                permissions: .init(postEvents: { true }, accessibility: { true }),
                foreground: { nil },
                microphoneRequirements: .init(bluetoothAuthorized: { false }, loopbackAvailable: { false }),
                runAction: { _, _ in Issue.record("Testing a button executed a mapped action") }
            )
            model.refreshPermissions()
            return model
        }
        let model = open()
        var readiness: SetupReadiness {
            SetupReadiness(model: model)
        }
        var feedback: SetupButtonStep.Feedback {
            .init(model: model, readiness: readiness)
        }
        let name = try #require(model.keys.first(where: { $0.id == "ok" })?.name)
        #expect(SetupStage.remote.next(using: readiness) == .permissions)
        #expect(SetupStage.permissions.next(using: readiness) == .ready)
        #expect(SetupStage.permissions.canAdvance(using: readiness))
        #expect(!SetupStage.ready.canAdvance(using: readiness))
        #expect(SetupStage.voiceDriver.next(using: readiness) == .ready)

        let first: DiagnosticSource = closeSetupFirst ? .setup : .buttonTest
        let second: DiagnosticSource = closeSetupFirst ? .buttonTest : .setup
        model.setDiagnosing(true, for: first)
        model.pressVirtualKey("ok")
        input.onEvent(device, .released(signal))
        #expect(feedback == .waiting)
        input.press(device, signal)
        #expect(feedback == .pressed(name))
        #expect(!readiness.canFinish)
        model.setDiagnosing(true, for: second)
        model.setDiagnosing(false, for: first)
        model.setDiagnosing(false, for: first)
        #expect(model.isDiagnosing)
        #expect(feedback == .pressed(name))

        input.onEvent(device, .released(signal))
        #expect(model.diagnosticKeyID == "ok")
        #expect(feedback == .verified(name))
        #expect(SetupStage.ready.canAdvance(using: readiness))
        #expect(SetupStage.ready.next(using: readiness) == nil)
        #expect(SetupStage.voiceDriver.next(using: readiness) == nil)
        model.setDiagnosing(false, for: second)
        #expect(!model.isDiagnosing)
        #expect(model.readiness == .listening)

        let reopened = open()
        let restored = SetupReadiness(model: reopened)
        #expect(SetupButtonStep.Feedback(model: reopened, readiness: restored) == .verified(nil))
        #expect(SetupStage.ready.canAdvance(using: restored))
        input.onMonitorState(.permission)
        #expect(SetupStage.voiceDriver.next(using: SetupReadiness(model: reopened)) == .permissions)
        input.onDevices([])
        let disconnected = SetupReadiness(model: reopened)
        #expect(!SetupStage.ready.canAdvance(using: disconnected))
        #expect(SetupButtonStep.Feedback(model: reopened, readiness: disconnected) == .unavailable)
        #expect(SetupStage.voiceDriver.next(using: disconnected) == .remote)
        #expect(SetupStage.voiceDriver.restored(hasModel: false, readiness: disconnected) == .voiceDriver)
    }

    @Test @MainActor func optionalMicrophoneSetupShowsOnlyTheNextMissingRequirement() {
        let missing = SetupVoiceRequirements(driver: .missing, bluetoothAuthorized: false)
        #expect(missing.next(supported: false, enabled: false) == .pairRemote)
        #expect(missing.next(supported: true, enabled: false) == .enableMicrophone)
        #expect(missing.next(supported: true, enabled: true) == .installDriver)
        let installed = SetupVoiceRequirements(driver: .installed, bluetoothAuthorized: false)
        #expect(installed.next(supported: true, enabled: true) == .reloadDriver)
        let loaded = SetupVoiceRequirements.read(.init(bluetoothAuthorized: { false }, loopbackAvailable: { true }))
        #expect(loaded.driver == .available)
        #expect(loaded.next(supported: true, enabled: true) == .authorizeBluetooth)
        let authorized = SetupVoiceRequirements(driver: .available, bluetoothAuthorized: true)
        #expect(authorized.next(supported: true, enabled: true) == .microphoneConnection)
    }

    @Test @MainActor func microphoneSetupChecksTheSelectedRemoteAfterAuthorizationAndButtonTesting() {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let remote = RoutingFixture()
        let model = remote.model(in: directory)
        let requirements = SetupVoiceRequirements.read(model.microphoneRequirements)
        #expect(requirements.next(supported: model.supportsRemoteMicrophone, enabled: model.usesRemoteMicrophone)
            == .microphoneConnection)
        #expect(!model.remoteMicrophone.isConnecting)
        #expect(!model.remoteMicrophone.isConnected)
        #expect(SetupVoiceConnection.Status(model: model) == .unidentified)

        model.setDiagnosing(true, for: .setup)
        model.setDiagnosing(true, for: .buttonTest)
        model.setDiagnosing(false, for: .setup)
        #expect(SetupVoiceConnection.Status(model: model) == .testingButtons)
        model.setDiagnosing(false, for: .buttonTest)
        #expect(SetupVoiceConnection.Status(model: model) == .unidentified)

        model.isEnabled = false
        #expect(SetupVoiceConnection.Status(model: model) == .paused)
        model.isEnabled = true
        remote.onMonitorState(.permission)
        #expect(SetupVoiceConnection.Status(model: model) == .inputUnavailable)
    }

    @Test func dictationInputInstructionsRequireTheSelectedRemotesReadyVoiceService() {
        typealias Status = SetupVoiceConnection.Status
        let identifier = UUID()
        #expect(Status(identifier: nil, connecting: false, connected: true) == .unidentified)
        #expect(Status(identifier: identifier, connecting: false, connected: false) == .unavailable)
        #expect(Status(identifier: identifier, connecting: true, connected: false) == .connecting)
        #expect(Status(identifier: identifier, connecting: false, connected: true) == .ready)
    }
}
