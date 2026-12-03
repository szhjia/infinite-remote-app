import AppKit
@testable import RemoteDesk
import Testing

@Test @MainActor
func crossingDisplaysInBothDirectionsKeepsTheWorkspaceUnderTheGrabPoint() {
    let left = NSRect(x: -1920, y: 200, width: 1920, height: 1080)
    let right = NSRect(x: 0, y: 0, width: 1920, height: 1250)
    let size = NSSize(width: 160, height: 451)
    let workspace = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    let panel = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    workspace.addChildWindow(panel, ordered: .above)
    defer { workspace.removeChildWindow(panel) }

    for offset in [-1200, -660, -650, 200, -650, -660, -1200] {
        workspace.setFrame(NSRect(x: offset, y: 350, width: 1311, height: 720), display: false)
        let before = workspace.frame
        let screen = before.midX < 0 ? left : right
        RemoteWindows.placeRemote(panel, beside: before, screen: screen, size: size)
        #expect(workspace.frame == before)
        #expect(panel.frame.width == size.width)
        #expect(panel.frame.minX == before.maxX)
        #expect(panel.frame.maxY == before.maxY)
    }
}
