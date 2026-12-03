import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

@Test @MainActor
func uninstalledPresetDisappearsWithoutDeletingTheMapping() {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = RoutingFixture().model(in: folder)
    let id = "com.netease.163music"
    #expect(model.railApps(installed: [id]).contains { $0.bundleID == id })
    #expect(!model.railApps(installed: []).contains { $0.bundleID == id })
    #expect(model.apps.contains { $0.bundleID == id })
    #expect(!model.removeApp(.finder))
}

@Test(arguments: ["com.netease.163music", "example.editor"]) @MainActor
func removalSurvivesRestartAndReaddingRestoresTheProfile(_ id: String) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    let app = AppTarget(bundleID: id)
    let shortcut = KeyboardShortcut(keyCode: 15, modifiers: [.command], keyName: "R")
    try #require(model.addApp(app))
    model.setAction(.shortcut(shortcut), for: "ok")
    #expect(!model.removeApp(app))
    #expect(model.railApps(installed: []).contains { $0.bundleID == id })
    try #require(model.saveConfigurationChanges(as: "Custom"))
    try #require(model.removeApp(app))
    #expect(model.editingApp == .finder)
    let reopened = fixture.model(in: folder)
    #expect(!reopened.railApps(installed: [id]).contains { $0.bundleID == id })
    let context = ForegroundContext(bundleID: id, pid: 12)
    #expect(!reopened.usesConfiguredRouting(in: context))
    try #require(reopened.addApp(app))
    #expect(reopened.usesConfiguredRouting(in: context))
    #expect(reopened.profile?.actions["ok"] == .shortcut(shortcut))
    #expect(reopened.apps.filter { $0.bundleID == id }.count == 1)
}
