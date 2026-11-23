import AppKit
import SwiftUI
#if DEBUG
    import Darwin
#endif

@main
enum RemoteDeskMain {
    @MainActor
    static func main() {
        #if DEBUG
            let lockPath = FileManager.default.temporaryDirectory
                .appendingPathComponent("infinite-remote-debug.lock").path
            let lock = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard lock >= 0 else {
                FileHandle.standardError.write(Data("Cannot open the Infinite Remote Debug lock.\n".utf8))
                return
            }
            defer { close(lock) }
            guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
                let message = errno == EWOULDBLOCK
                    ? "Infinite Remote Debug is already running."
                    : "Cannot acquire the Infinite Remote Debug lock."
                FileHandle.standardError.write(Data((message + "\n").utf8))
                return
            }
        #endif
        RemoteDeskApp.main()
    }
}

struct RemoteDeskApp: App {
    @NSApplicationDelegateAdaptor(RemoteWindows.self) private var windows

    var body: some Scene {
        @Bindable var windows = windows
        let status = trayStatus
        let isInserted = windows.isMenuBarItemInserted
        MenuBarExtra(isInserted: Binding(get: { isInserted }, set: { windows.isMenuBarItemInserted = $0 })) {
            TrayMenu(model: windows.model, windows: windows)
        } label: {
            Image(status.asset, bundle: .module)
                .accessibilityLabel(status.description)
        }
        Settings {
            AppSettingsView(
                model: windows.model,
                library: windows.resourceLibrary,
                mediaSettings: windows.mediaSettings,
                pane: $windows.settingsPane,
                showSetup: windows.startSetupFromSettings,
                previewMedia: windows.showMediaPreview
            )
            .frame(width: 600, height: 410)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                if let appUpdater = windows.appUpdater {
                    CheckForUpdatesButton(appUpdater: appUpdater)
                }
            }
            CommandGroup(after: .appSettings) {
                Button(L10n.tr("测试按键"), action: windows.showButtonTest)
            }
        }
    }

    private var trayStatus: (asset: String, description: String) {
        let model = windows.model
        return if !model.isEnabled {
            ("BridgePaused", L10n.tr("无限遥控器 · 已暂停"))
        } else if !model.canReadKeys {
            ("BridgeIdle", L10n.tr("无限遥控器 · 未监听"))
        } else if model.isDiagnosing || model.learning != nil {
            ("BridgePaused", L10n.tr("无限遥控器 · 暂停触发"))
        } else {
            ("BridgeListening", L10n.tr("无限遥控器 · 正在监听"))
        }
    }
}

private struct TrayMenu: View {
    @Bindable var model: RemoteModel
    let windows: RemoteWindows

    var body: some View {
        let remoteIsVisible = windows.isRemoteModelVisible && model.hasRemote
        Text(model.connectionStatus)
        Divider()
        Button(L10n.tr("打开工作台"), action: windows.showWorkspace)
        if windows.needsInitialSetup, windows.didDeferSetup {
            Button(L10n.tr("继续设置遥控器"), action: windows.showSetup)
        }
        Button(L10n.tr(remoteIsVisible ? "隐藏遥控器" : "显示遥控器"), action: windows.toggleRemoteModel)
            .disabled(!model.hasRemote || windows.needsInitialSetup)
        Toggle(L10n.tr("响应遥控器"), isOn: $model.isEnabled)
        Divider()
        if let dictationStatus = model.dictation.phase.message {
            Text(dictationStatus)
        }
        Button(L10n.tr("测试按键"), action: windows.showButtonTest)
        if let appUpdater = windows.appUpdater {
            CheckForUpdatesButton(appUpdater: appUpdater)
        }
        SettingsLink { Text(L10n.tr("设置…")) }
        Divider()
        Button(L10n.tr("退出")) { NSApp.terminate(nil) }
    }
}
