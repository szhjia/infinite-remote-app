import AppKit
import SwiftUI

@MainActor
struct WorkspaceTitlebar {
    private let layout: WorkspaceLayout
    private let titleLeading: NSLayoutConstraint
    private let compactLeading: CGFloat

    init?(window: NSWindow, windows: RemoteWindows, layout: WorkspaceLayout) {
        guard let windowButton = window.standardWindowButton(.zoomButton) ?? window
            .standardWindowButton(.miniaturizeButton),
            let titlebar = windowButton.superview else { return nil }
        self.layout = layout
        compactLeading = windowButton.frame.maxX + 16

        let controls = NSHostingView(rootView: WorkspaceRemoteControls(windows: windows))
        controls.translatesAutoresizingMaskIntoConstraints = false
        titlebar.addSubview(controls)

        let title = NSHostingView(rootView: WorkspaceTitle(windows: windows))
        title.translatesAutoresizingMaskIntoConstraints = false
        titlebar.addSubview(title)
        titleLeading = title.leadingAnchor.constraint(equalTo: titlebar.leadingAnchor)
        update(for: window.frame.width)
        NSLayoutConstraint.activate([
            titleLeading,
            title.centerYAnchor.constraint(equalTo: windowButton.centerYAnchor),
            controls.trailingAnchor.constraint(equalTo: titlebar.trailingAnchor, constant: -15),
            controls.centerYAnchor.constraint(equalTo: windowButton.centerYAnchor)
        ])
    }

    func update(for width: CGFloat) {
        titleLeading.constant = layout.columns(for: width).showsSidebar ? layout.sidebarWidth + 25 : compactLeading
    }
}

private struct WorkspaceRemoteControls: View {
    unowned let windows: RemoteWindows

    var body: some View {
        let model = windows.model
        HStack(spacing: 8) {
            if windows.workspacePage == .remote, model.hasRemote {
                if model.showsRemoteMicrophoneStatus {
                    let microphone = model.remoteMicrophone
                    Image(systemName: microphone
                        .isConnected ? (microphone.isForwardingAudio ? "mic.fill" : "mic") : "mic.slash")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(microphone.isForwardingAudio ? Color.accentColor : Color.secondary)
                        .help(model.remoteMicrophoneStatus)
                        .accessibilityLabel(model.remoteMicrophoneStatus)
                }
                Label(
                    model.connected ? L10n.tr(model.canListen ? "已连接" : "已连接 · 未授权") : model.connectionStatus,
                    systemImage: model.canReadKeys ? "waveform" : "exclamationmark.circle"
                )
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .help(model.connectionStatus)
            }
            RemoteModelButton(windows: windows)
        }
        .fixedSize()
    }
}

private struct WorkspaceTitle: View {
    unowned let windows: RemoteWindows

    var body: some View {
        Text(windows.workspacePage.title)
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
            .fixedSize()
    }
}

struct RemoteModelButton: View {
    unowned let windows: RemoteWindows

    var body: some View {
        let visible = windows.isRemoteModelVisible && windows.model.hasRemote
        let title = visible ? L10n.tr("隐藏遥控器模型") : L10n.tr("显示遥控器模型")
        Button(action: windows.toggleRemoteModel) {
            RemoteControlIcon()
                .foregroundStyle(visible ? Color.accentColor : .secondary)
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
        .disabled(!windows.model.hasRemote)
    }
}

/// Orbit Remote: native vector artwork on a square canvas.
private struct RemoteControlIcon: View {
    var body: some View {
        ZStack {
            OrbitRemoteOutline()
                .stroke(style: StrokeStyle(lineWidth: 1.05, lineCap: .round, lineJoin: .round))
            OrbitRemoteDirections().fill()
        }
        .frame(width: 12, height: 15)
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }
}

private struct OrbitRemoteOutline: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        // The outer shell joins the direction ring above and below the side gaps.
        path.move(to: CGPoint(x: 1, y: 12))
        path.addLine(to: CGPoint(x: 1, y: 8))
        path.addCurve(to: CGPoint(x: 8, y: 1), control1: CGPoint(x: 1, y: 4), control2: CGPoint(x: 4, y: 1))
        path.addLine(to: CGPoint(x: 16, y: 1))
        path.addCurve(to: CGPoint(x: 23, y: 8), control1: CGPoint(x: 20, y: 1), control2: CGPoint(x: 23, y: 4))
        path.addLine(to: CGPoint(x: 23, y: 12))
        path.addCurve(to: CGPoint(x: 1, y: 12), control1: CGPoint(x: 20, y: 2.5), control2: CGPoint(x: 4, y: 2.5))
        path.closeSubpath()

        path.move(to: CGPoint(x: 1, y: 16.5))
        path.addLine(to: CGPoint(x: 1, y: 22))
        path.addCurve(to: CGPoint(x: 8, y: 29), control1: CGPoint(x: 1, y: 26), control2: CGPoint(x: 4, y: 29))
        path.addLine(to: CGPoint(x: 16, y: 29))
        path.addCurve(to: CGPoint(x: 23, y: 22), control1: CGPoint(x: 20, y: 29), control2: CGPoint(x: 23, y: 26))
        path.addLine(to: CGPoint(x: 23, y: 16.5))
        path.addCurve(to: CGPoint(x: 1, y: 16.5), control1: CGPoint(x: 20, y: 26), control2: CGPoint(x: 4, y: 26))
        path.closeSubpath()

        path.move(to: CGPoint(x: 9, y: 25.5))
        path.addLine(to: CGPoint(x: 15, y: 25.5))
        return path.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 30)
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
    }
}

private struct OrbitRemoteDirections: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for points in [
            [CGPoint(x: 12, y: 7.5), CGPoint(x: 10.3, y: 10), CGPoint(x: 13.7, y: 10)],
            [CGPoint(x: 12, y: 21), CGPoint(x: 10.3, y: 18.5), CGPoint(x: 13.7, y: 18.5)],
            [CGPoint(x: 4.8, y: 14.25), CGPoint(x: 7.3, y: 12.5), CGPoint(x: 7.3, y: 16)],
            [CGPoint(x: 19.2, y: 14.25), CGPoint(x: 16.7, y: 12.5), CGPoint(x: 16.7, y: 16)]
        ] {
            path.addLines(points)
            path.closeSubpath()
        }
        return path.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 30)
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
    }
}
