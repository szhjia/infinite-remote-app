import AppKit
@testable import RemoteDesk
import SwiftUI
import Testing

@Test @MainActor
func titlebarKeepsNativeHitTestingBehindLabelsAndBelowButtonsAfterResize() {
    let bar = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 30))
    let button = NSButton(frame: NSRect(x: 8, y: 6, width: 18, height: 18))
    bar.addSubview(button)
    let surface = WorkspaceTitlebar.installDragSurface(in: bar)
    surface.titleLeading = 100
    #expect(bar.hitTest(NSPoint(x: 15, y: 15)) === button)
    #expect(bar.hitTest(NSPoint(x: 135, y: 15)) === surface)
    #expect(!surface.mouseDownCanMoveWindow)
    #expect(surface.acceptsFirstMouse(for: nil))
    bar.setFrameSize(NSSize(width: 1500, height: 32))
    #expect(surface.frame == bar.bounds)
    #expect(bar.hitTest(NSPoint(x: 1300, y: 15)) === surface)
    let controls = TitlebarHostingView(rootView: HStack {
        Text("Status")
        Button("Go") {}.buttonStyle(.plain).frame(width: RemoteModelButton.width)
    }.fixedSize())
    controls.interactiveTrailingWidth = RemoteModelButton.width
    let window = NSWindow(contentRect: bar.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = bar
    bar.addSubview(controls)
    controls.frame = NSRect(origin: NSPoint(x: 300, y: 0), size: controls.fittingSize)
    controls.layoutSubtreeIfNeeded()
    let rect = controls.frame
    #expect(controls.hitTest(NSPoint(x: rect.minX + 5, y: rect.midY)) == nil)
    #expect(controls.hitTest(NSPoint(x: rect.maxX - RemoteModelButton.width / 2, y: rect.midY)) != nil)
}

@Test @MainActor
func titlebarOverFullSizeWorkspace() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = RoutingFixture().model(in: folder)
    let workspace = Workspace(
        model: model,
        library: ResourceLibrary(directory: model.libraryDirectory),
        page: .constant(.remote),
        showSettings: { _ in }
    )
    let window = NSWindow(
        contentRect: .zero,
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered,
        defer: false
    )
    window.title = "配置工作台"
    window.contentView = WorkspaceHostingView(rootView: workspace)
    window.setContentSize(WorkspaceLayout.defaults.initialSize)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    let bar = try #require(window.standardWindowButton(.zoomButton)?.superview)
    let surface = WorkspaceTitlebar.installDragSurface(in: bar)
    surface.titleLeading = 225
    window.contentView?.superview?.layoutSubtreeIfNeeded()
    for offset in [140, 245, 700] {
        let point = CGPoint(x: CGFloat(offset), y: window.frame.height - 15)
        let hit = window.contentView?.superview?.hitTest(point)
        #expect(window.contentView?.hitTest(point) == nil)
        #expect(hit === surface)
    }
}

@Test @MainActor
func explicitWindowDraggingPreservesTitlebarDoubleClickPreferences() {
    for preference in ["Maximize", "Fill", "Zoom"] {
        #expect(WorkspaceTitleSurface.doubleClickAction(preference: preference, legacyMinimize: true) == .zoom)
    }
    #expect(WorkspaceTitleSurface.doubleClickAction(preference: "Minimize", legacyMinimize: false) == .minimize)
    #expect(WorkspaceTitleSurface.doubleClickAction(preference: "None", legacyMinimize: true) == .none)
    #expect(WorkspaceTitleSurface.doubleClickAction(preference: nil, legacyMinimize: true) == .minimize)
    #expect(WorkspaceTitleSurface.doubleClickAction(preference: nil, legacyMinimize: false) == .zoom)
}
