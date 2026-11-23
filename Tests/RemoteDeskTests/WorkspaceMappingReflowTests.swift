import AppKit
import RemoteCore
@testable import RemoteDesk
import SwiftUI
import Testing

@MainActor
@Test
func resizingTheHostedWorkspacePreservesTheSelectedAppKeyAndAllThreeDraftGestures() throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = folder.appending(path: "configuration.json")
    func loadModel() -> RemoteModel {
        fixtureRemoteModel(hid: InputFixture(devices: []), storeURL: store, foregroundApp: .finder) { _, _ in }
    }
    let model = loadModel()
    let key = try #require(model.keys.first { $0.id == "ok" })
    let layout = WorkspaceLayout.defaults
    let controller = NSHostingController(rootView: Workspace(
        model: model,
        library: ResourceLibrary(directory: model.libraryDirectory),
        page: .constant(.remote),
        showSettings: { _ in }
    ))
    let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: layout.initialSize),
        styleMask: [.titled, .resizable, .fullSizeContentView],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentViewController = controller
    window.contentMinSize = layout.minimumSize
    defer { window.close() }

    model.selectSlot(key.id)
    struct Change {
        let width: CGFloat
        let slot: String
        let action: AgentAction
    }
    let changes = [
        Change(width: layout.expandedWidth, slot: key.id, action: .volumeUp),
        Change(width: 1024, slot: key.doubleSlot, action: .showDesktop),
        Change(width: 1110, slot: key.holdSlot, action: .lockScreen)
    ]
    for change in changes {
        window.setContentSize(CGSize(width: change.width, height: 600))
        controller.view.layoutSubtreeIfNeeded()
        #expect(controller.view.bounds.width == change.width)
        model.setAction(change.action, for: change.slot)
    }
    window.setContentSize(CGSize(width: 1024, height: 600))
    controller.view.layoutSubtreeIfNeeded()
    #expect(controller.view.bounds.width == 1024)
    #expect(model.slot == key.id)
    #expect(model.editingApp.bundleID == AppTarget.finder.bundleID)
    #expect(model.hasConfigurationChanges)
    #expect(model.saveConfigurationChanges(as: "Keyboard"))

    let restored = loadModel()
    #expect(restored.profile?.name == "Keyboard")
    for change in changes {
        #expect(restored.editableActions[change.slot] == change.action)
    }
}
