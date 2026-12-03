import AppKit
import SwiftUI

extension RemoteWindows {
    func toggleRemoteModel() {
        setRemoteModelVisible(!isRemoteModelVisible)
    }

    private func setRemoteModelVisible(_ visible: Bool) {
        isRemoteModelVisible = visible
        UserDefaults.standard.set(isRemoteModelVisible, forKey: Self.remoteModelVisibilityKey)
        if visible {
            if NSApp.isHidden {
                NSApp.unhide(nil)
            }
            NSApp.activate()
        }
        updateRemoteAttachment()
    }

    func updateRemoteAttachment() {
        guard !needsInitialSetup && isRemoteModelVisible && model.hasRemote else {
            if let remote {
                remote.parent?.removeChildWindow(remote)
                remote.orderOut(nil)
            }
            return
        }
        let panel = remoteWindow()
        if let configuration, isWorkspaceVisible {
            if panel.parent !== configuration {
                makeRoomForRemote(beside: configuration)
            }
            layoutRemote(nextTo: configuration)
            panel.isMovable = false
            if panel.parent !== configuration {
                configuration.addChildWindow(panel, ordered: .above)
            }
        } else {
            panel.parent?.removeChildWindow(panel)
            panel.isMovable = true
        }
        panel.level = remoteWindowLevel
        panel.orderFront(nil)
    }

    /// Reserve space only on initial attachment. A change of screen can occur
    /// mid-drag, when AppKit still owns the workspace's position.
    private func makeRoomForRemote(beside workspace: NSWindow) {
        guard let screen = workspace.screen?.visibleFrame, NSEvent.pressedMouseButtons & 1 == 0 else { return }
        let frame = workspace.frame
        let width = remotePanelWidth(for: min(LiveRemoteView.preferredHeight, frame.height))
        let originX = max(screen.minX, min(frame.minX, screen.maxX - frame.width - width))
        if originX != frame.minX {
            workspace.setFrameOrigin(NSPoint(x: originX, y: frame.minY))
        }
    }

    func layoutRemote(nextTo workspace: NSWindow) {
        let frame = workspace.frame
        let height = min(LiveRemoteView.preferredHeight, frame.height)
        Self.placeRemote(
            remoteWindow(), beside: frame, screen: workspace.screen?.visibleFrame,
            size: NSSize(width: remotePanelWidth(for: height), height: height)
        )
    }

    static func placeRemote(_ panel: NSWindow, beside frame: NSRect, screen: NSRect?, size: NSSize) {
        // While straddling displays, the panel may already be on the adjacent
        // screen. Do not leave it squeezed when the workspace crosses back.
        let available = screen.map { frame.maxX > $0.maxX ? $0.width - frame.width : $0.maxX - frame.maxX }
        let width = min(size.width, max(100, available ?? size.width))
        let target = NSRect(x: frame.maxX, y: frame.maxY - size.height, width: width, height: size.height)
        if panel.frame != target {
            panel.setFrame(target, display: panel.isVisible)
        }
    }

    private func remoteWindow() -> NSWindow {
        if let remote {
            return remote
        }
        let window = BorderlessRemoteWindow(
            contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.title = L10n.tr("遥控器")
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.onDismiss = { [weak self] in self?.setRemoteModelVisible(false) }
        let hosting = NSHostingController(rootView: LiveRemoteView(
            model: model,
            workspaceVisible: { [weak self] in self?.isWorkspaceVisible == true },
            toggleWorkspace: { [weak self] in self?.toggleWorkspace() },
            isAlwaysOnTop: Binding(
                get: { [weak self] in self?.isRemoteAlwaysOnTop == true },
                set: { [weak self] in self?.isRemoteAlwaysOnTop = $0 }
            ), hideModel: { [weak self] in self?.setRemoteModelVisible(false) },
            confirmQuit: { [weak self] in self?.confirmQuitFromRemote() }
        ))
        // The device artwork measures the space it receives; AppKit sets the window size.
        hosting.sizingOptions = []
        window.contentViewController = hosting
        let height = min(LiveRemoteView.preferredHeight, (NSScreen.main?.visibleFrame.height ?? 780) - 30)
        window.setContentSize(NSSize(width: remotePanelWidth(for: height), height: height))
        window.center()
        remote = window
        return window
    }

    private func confirmQuitFromRemote() {
        guard !model.hasConfigurationChanges else {
            NSApp.terminate(nil)
            return
        }
        let alert = NSAlert()
        alert.messageText = L10n.tr("退出无限遥控器？")
        alert.informativeText = L10n.tr("退出后将停止监听遥控器。")
        alert.addButton(withTitle: L10n.tr("取消")).keyEquivalent = "\u{1B}"
        alert.addButton(withTitle: L10n.tr("退出")).hasDestructiveAction = true
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn {
            NSApp.terminate(nil)
        }
    }

    private func remotePanelWidth(for height: CGFloat) -> CGFloat {
        max(160, (height * model.remoteDefinition.layout.bodyRatio + 8).rounded())
    }

    func resizeRemoteForModel() {
        guard let remote else {
            if isRemoteModelVisible, model.hasRemote {
                updateRemoteAttachment()
            }
            return
        }
        if let configuration, remote.parent === configuration {
            layoutRemote(nextTo: configuration)
        } else {
            var frame = remote.frame
            frame.size.width = min(remotePanelWidth(for: frame.height), remote.screen?.visibleFrame.width ?? 700)
            if let visible = remote.screen?.visibleFrame {
                frame.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
            }
            remote.setFrame(frame, display: remote.isVisible)
        }
    }
}

private final class BorderlessRemoteWindow: NSWindow {
    var onDismiss: (() -> Void)?

    override var canBecomeKey: Bool {
        true
    }

    override func cancelOperation(_: Any?) {
        onDismiss?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            onDismiss?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
