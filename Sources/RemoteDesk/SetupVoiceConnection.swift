import SwiftUI

struct SetupVoiceConnection: View {
    enum Status: Equatable {
        case testingButtons, paused, inputUnavailable, unidentified, connecting, unavailable, ready

        @MainActor init(model: RemoteModel) {
            if model.isDiagnosing {
                self = .testingButtons
            } else if !model.isEnabled {
                self = .paused
            } else if !model.canReadKeys {
                self = .inputUnavailable
            } else {
                self.init(
                    identifier: model.hid.selectedBluetoothIdentifier,
                    connecting: model.remoteMicrophone.isConnecting,
                    connected: model.remoteMicrophone.isConnected
                )
            }
        }

        init(identifier: UUID?, connecting: Bool, connected: Bool) {
            guard identifier != nil else {
                self = .unidentified
                return
            }
            if connected {
                self = .ready
            } else {
                self = connecting ? .connecting : .unavailable
            }
        }
    }

    let model: RemoteModel

    var body: some View {
        switch Status(model: model) {
        case .testingButtons:
            Label(L10n.tr("遥控器麦克风已暂停。"), systemImage: "pause.circle").font(.headline)
            Text(L10n.tr("结束当前的实体按键测试后，应用会重新连接麦克风。"))
        case .paused:
            Label(L10n.tr("遥控器麦克风已暂停。"), systemImage: "pause.circle").font(.headline)
            Button(L10n.tr("恢复遥控器响应")) { model.isEnabled = true }
        case .inputUnavailable:
            Label(model.connectionStatus, systemImage: "keyboard").font(.headline)
            Text(L10n.tr("请在「权限与引导」中检查按键权限，然后重新检查监听。"))
            Button(L10n.tr("重新检查"), action: model.refreshPermissions)
        case .unidentified:
            Label(L10n.tr("无法确认所选遥控器的蓝牙身份。"), systemImage: "mic.slash").font(.headline)
            Text(L10n.tr("请在蓝牙设置中重新连接这支遥控器，然后返回此处。"))
            Button(L10n.tr("打开蓝牙设置"), action: model.openBluetooth)
        case .connecting:
            ProgressView(L10n.tr("正在连接遥控器麦克风…")).controlSize(.small)
        case .unavailable:
            Label(model.remoteMicrophoneStatus, systemImage: "mic.slash").font(.headline)
            Button(L10n.tr("打开蓝牙设置"), action: model.openBluetooth)
        case .ready:
            Label(model.remoteMicrophoneStatus, systemImage: "mic").font(.headline)
            Text(L10n.tr("使用机身收音时，请确认目标听写应用的输入源为 BlackHole 2ch。按住实体语音键说话，松开结束收音。"))
            Button(L10n.tr("打开键盘设置…"), action: SystemDictation.openKeyboardSettings)
        }
    }
}
