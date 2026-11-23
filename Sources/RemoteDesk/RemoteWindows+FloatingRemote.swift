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
            layoutRemote(nextTo: configuration, fitToScreen: panel.parent !== configuration)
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

    func layoutRemote(nextTo workspace: NSWindow, fitToScreen: Bool) {
        let panel = remoteWindow()
        var frame = workspace.frame
        let screen = (workspace.screen ?? NSScreen.main)?.visibleFrame
        let height = min(LiveRemoteView.preferredHeight, frame.height)
        let preferredWidth = remotePanelWidth(for: height)
        var width = preferredWidth
        if let screen {
            width = min(preferredWidth, max(100, screen.width - frame.width))
            if fitToScreen {
                frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width - width))
                if frame.origin != workspace.frame.origin {
                    workspace.setFrameOrigin(frame.origin)
                }
            } else {
                width = min(width, max(100, screen.maxX - frame.maxX))
            }
        }
        panel.setFrame(
            NSRect(x: frame.maxX, y: frame.maxY - height, width: width, height: height),
            display: panel.isVisible
        )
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
            layoutRemote(nextTo: configuration, fitToScreen: true)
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
