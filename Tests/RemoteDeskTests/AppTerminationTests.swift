import AppKit
import RemoteCore
@testable import RemoteDesk
import Testing

@MainActor
private final class QuitFixture {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let gate = AppTermination()
    var nameRequests: [Bool] = []
    var failures: [String] = []
    var replies: [Bool] = []
    var brightness: Float = 0.7
    var restartAttempts = 0
    lazy var displays = DisplayToggle(hardware: .init(
        hasBuiltIn: { true }, readBrightness: { self.brightness },
        writeBrightness: {
            self.brightness = $0
            return true
        }, externalDisplays: { [] }
    ))
    lazy var model = reopen()

    func reopen() -> RemoteModel {
        fixtureRemoteModel(
            hid: InputFixture(devices: []),
            storeURL: directory.appending(path: "configuration.json"),
            foregroundApp: .finder,
            runAction: { _, _ in }
        )
    }

    func begin(_ choice: AppTermination.DraftChoice, restart: Bool? = nil) -> NSApplication.TerminateReply {
        let prepare = restart.map { result in
            {
                self.restartAttempts += 1
                return result
            }
        }
        return gate.begin(model: model, displays: displays, prepareRestart: prepare, choose: { needsName in
            self.nameRequests.append(needsName)
            return choice
        }, saveFailed: { self.failures.append($0) }, reply: { self.replies.append($0) })
    }

    func waitForReply() async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while replies.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(replies.count == 1)
        return replies.removeFirst()
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
struct AppTerminationTests {
    @Test func cleanQuitIsImmediateAndNeverPrompts() {
        let fixture = QuitFixture()
        defer { fixture.cleanUp() }
        #expect(fixture.begin(.cancel) == .terminateNow)
        #expect(fixture.nameRequests.isEmpty)
        #expect(fixture.replies.isEmpty)
    }

    @Test func cancellingDuplicateQuitKeepsTheDraftAndDoesNotScheduleARestartOrRestoreDisplays() async throws {
        let fixture = QuitFixture()
        defer { fixture.cleanUp() }
        let model = fixture.model
        let defaults = model.editableActions
        model.setAction(.volumeUp, for: "ok")
        try #require(model.hasConfigurationChanges)
        try await fixture.displays.toggle()
        #expect(fixture.begin(.cancel, restart: true) == .terminateLater)
        #expect(fixture.begin(.discard, restart: true) == .terminateLater)
        #expect(try await !fixture.waitForReply())
        #expect(fixture.nameRequests == [true])
        #expect(fixture.restartAttempts == 0)
        #expect(fixture.brightness == 0)
        #expect(!fixture.gate.inProgress)
        #expect(model.hasConfigurationChanges)

        #expect(fixture.reopen().editableActions == defaults)
        #expect(fixture.begin(.save("Desk"), restart: true) == .terminateLater)
        #expect(try await fixture.waitForReply())
        #expect(fixture.restartAttempts == 1)
        #expect(fixture.brightness == 0.7)
        let reopened = fixture.reopen()
        #expect(reopened.profile?.name == "Desk")
        #expect(reopened.editableActions["ok"] == .volumeUp)
        try #require(reopened.selectProfile(AgentProfile.defaults.id))
        #expect(reopened.editableActions == defaults)
        #expect(reopened.profiles.contains { $0.name == "Desk" })
    }

    @Test func invalidNameAndWriteFailureKeepTheDraftAvailableForRetry() async throws {
        let fixture = QuitFixture()
        defer { fixture.cleanUp() }
        let model = fixture.model
        model.setAction(.volumeDown, for: "ok")
        try #require(model.saveConfigurationChanges(as: "Desk"))
        let customID = try #require(model.profile?.id)
        try #require(model.selectProfile(AgentProfile.defaults.id))
        model.setAction(.volumeUp, for: "ok")
        for name in [" ", "desk"] {
            #expect(fixture.begin(.save(name), restart: true) == .terminateLater)
            #expect(try await !fixture.waitForReply())
            #expect(model.hasConfigurationChanges)
        }
        #expect(fixture.failures == [L10n.tr("请输入配置名称。"), L10n.tr("此配置名称已存在。")])
        try #require(model.selectProfile(customID, discardingDraft: true))
        model.setAction(.volumeUp, for: "ok")
        let file = fixture.directory.appending(path: "configuration.json")
        let backup = fixture.directory.appending(path: "saved.json")
        try FileManager.default.moveItem(at: file, to: backup)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        #expect(fixture.begin(.save(nil), restart: true) == .terminateLater)
        #expect(try await !fixture.waitForReply())
        #expect(fixture.failures.last == model.storageError)
        #expect(fixture.restartAttempts == 0)
        #expect(model.hasConfigurationChanges)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: backup, to: file)
        #expect(fixture.begin(.save(nil)) == .terminateLater)
        #expect(try await fixture.waitForReply())
        #expect(fixture.nameRequests == [true, true, false, false])
        #expect(fixture.reopen().profile?.id == customID)
        #expect(fixture.reopen().editableActions["ok"] == .volumeUp)
    }

    @Test func discardDoesNotWriteTheDraftAndAFailedRelaunchLeavesItInTheEditor() async throws {
        let fixture = QuitFixture()
        defer { fixture.cleanUp() }
        let model = fixture.model
        let original = model.editableActions["ok"]
        model.setAction(.volumeUp, for: "ok")
        #expect(fixture.begin(.discard, restart: false) == .terminateLater)
        #expect(try await !fixture.waitForReply())
        #expect(model.hasConfigurationChanges)
        #expect(!fixture.gate.inProgress)
        #expect(fixture.begin(.discard) == .terminateLater)
        #expect(try await fixture.waitForReply())
        #expect(fixture.reopen().editableActions["ok"] == original)
    }

    @Test func unresolvedCalibrationIsKeptAndTheResolvedMappingSavesWithoutAProfileName() async throws {
        let fixture = QuitFixture()
        defer { fixture.cleanUp() }
        let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Xiaomi Remote")
        let input = InputFixture(devices: [device])
        input.state = .listening
        let store = fixture.directory.appending(path: "configuration.json")
        fixture.model = fixtureRemoteModel(hid: input, storeURL: store, foregroundApp: .finder, runAction: { _, _ in })
        let model = fixture.model
        model.refreshPermissions()
        model.selectSlot("tv")
        model.startLearning()
        let signal = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: 0x4A, report: 1, value: 1)
        input.press(device, signal)
        try #require(model.calibrationConflict?.previous == "home")
        #expect(fixture.begin(.save(nil), restart: true) == .terminateLater)
        #expect(try await !fixture.waitForReply())
        #expect(fixture.failures == [L10n.tr("请先完成或取消按键校准，再保存更改。")])
        #expect(fixture.restartAttempts == 0)
        #expect(model.calibrationConflict != nil)
        model.resolveCalibrationConflict(transfer: true)
        #expect(fixture.begin(.save(nil)) == .terminateLater)
        #expect(try await fixture.waitForReply())
        #expect(fixture.nameRequests == [false, false])
        #expect(fixture.reopen().config.activeRemote?.input(for: "tv") == signal)
    }
}
