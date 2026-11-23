import Foundation
@testable import RemoteDesk
import Testing

@Test
func firstRunStaysInSetupUntilFinishedEvenAfterInstallingAModel() throws {
    let suite = "RemoteDesk.setup-startup-tests.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    #expect(SetupStartup.requiresGuide(in: defaults, hasModel: false))
    #expect(SetupStartup.stage(in: defaults) == .remote)
    SetupStartup.begin(in: defaults)
    #expect(SetupStartup.stage(in: defaults) == .remote)
    let resumed = try #require(UserDefaults(suiteName: suite))
    #expect(SetupStartup.requiresGuide(in: resumed, hasModel: true))
    SetupStartup.finish(in: resumed)
    #expect(!SetupStartup.requiresGuide(in: defaults, hasModel: false))
    #expect(!SetupStartup.requiresGuide(in: defaults, hasModel: true))
}

@Test
func upgradesKeepPriorModelAndSkipDecisions() throws {
    let suite = "RemoteDesk.setup-upgrade-tests.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    #expect(!SetupStartup.requiresGuide(in: defaults, hasModel: true))
    defaults.set(true, forKey: "RemoteDesk.setupGuideHidden")
    #expect(!SetupStartup.requiresGuide(in: defaults, hasModel: false))
}

@Test
func deferredSetupRestoresTheLastStepWithoutMarkingItFinished() throws {
    let suite = "RemoteDesk.setup-deferred-tests.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    SetupStartup.begin(in: defaults)
    #expect(SetupStartup.stage(in: defaults) == .remote)
    SetupStartup.save(.permissions, in: defaults)

    let reopened = try #require(UserDefaults(suiteName: suite))
    #expect(SetupStartup.requiresGuide(in: reopened, hasModel: true))
    #expect(SetupStartup.stage(in: reopened) == .permissions)

    SetupStartup.finish(in: reopened)
    #expect(!SetupStartup.requiresGuide(in: reopened, hasModel: true))
    #expect(SetupStartup.stage(in: reopened) == .remote)
}

@Test
func unfinishedLegacyGuideWithInstalledRemoteResumesAtConnection() throws {
    let suite = "RemoteDesk.setup-migration-tests.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    SetupStartup.begin(in: defaults)
    #expect(SetupStartup.stage(in: defaults) == .remote)
}

@Test
func driverStepResumesAfterRestartWithoutShiftingSavedLegacySteps() throws {
    let suite = "RemoteDesk.setup-driver-tests.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    SetupStartup.begin(in: defaults)
    #expect(SetupStage.buttonSteps == [.remote, .permissions, .ready])
    #expect(SetupStage.voiceDriver.position == nil)
    #expect(SetupStage.ready.position == 3)
    #expect(SetupStage.remote.previous == nil)

    SetupStartup.save(.voiceDriver, in: defaults)
    let reopened = try #require(UserDefaults(suiteName: suite))
    #expect(SetupStartup.requiresGuide(in: reopened, hasModel: false))
    #expect(reopened.integer(forKey: "RemoteDesk.setupStage") == 4)
    #expect(SetupStartup.stage(in: reopened) == .voiceDriver)

    let legacy: [SetupStage] = [.welcome, .remote, .permissions, .ready, .voiceDriver]
    for (rawValue, stage) in legacy.enumerated() {
        reopened.set(rawValue, forKey: "RemoteDesk.setupStage")
        #expect(SetupStartup.stage(in: reopened) == stage)
    }
    reopened.set(99, forKey: "RemoteDesk.setupStage")
    #expect(SetupStartup.stage(in: reopened) == .remote)
}
