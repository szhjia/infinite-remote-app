import SwiftUI

struct SetupVoiceRequirements: Equatable {
    enum Driver { case missing, installed, available }
    enum Step { case pairRemote, enableMicrophone, installDriver, reloadDriver, authorizeBluetooth,
                     microphoneConnection
    }

    let driver: Driver
    let bluetoothAuthorized: Bool

    @MainActor static func read(_ requirements: RemoteMicrophone.Requirements) -> Self {
        let driver: Driver
        if requirements.loopbackAvailable() {
            driver = .available
        } else {
            // The installer can finish before Core Audio loads the driver.
            let bundle = "/Library/Audio/Plug-Ins/HAL/BlackHole2ch.driver/Contents/Info.plist"
            driver = FileManager.default.fileExists(atPath: bundle) ? .installed : .missing
        }
        return Self(driver: driver, bluetoothAuthorized: requirements.bluetoothAuthorized())
    }

    func next(supported: Bool, enabled: Bool) -> Step {
        guard supported else { return .pairRemote }
        guard enabled else { return .enableMicrophone }
        switch driver {
        case .missing: return .installDriver
        case .installed: return .reloadDriver
        case .available: return bluetoothAuthorized ? .microphoneConnection : .authorizeBluetooth
        }
    }
}

struct SetupVoiceStep: View {
    let model: RemoteModel
    @State private var requirements: SetupVoiceRequirements

    init(model: RemoteModel) {
        self.model = model
        _requirements = State(initialValue: .read(model.microphoneRequirements))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch requirements.next(supported: model.supportsRemoteMicrophone, enabled: model.usesRemoteMicrophone) {
            case .pairRemote:
                if requirements.driver == .available {
                    Label(L10n.tr("已检测到 BlackHole 2ch"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
                Text(L10n.tr("请先选择并连接支持机身麦克风的遥控器。"))
            case .enableMicrophone:
                Text(L10n.tr("遥控器麦克风未开启。"))
                Button(L10n.tr("开启遥控器麦克风")) { model.setRemoteMicrophoneEnabled(true) }
            case .installDriver:
                installer
            case .reloadDriver:
                Label(L10n.tr("BlackHole 2ch 已安装，正在等待系统加载。"), systemImage: "waveform")
                    .font(.headline)
                Text(L10n.tr("如果设备仍未出现，请重启 Mac 并重新打开无限遥控器。"))
                Button(L10n.tr("重新检查"), action: refresh)
            case .authorizeBluetooth:
                Label(L10n.tr("遥控器麦克风需要蓝牙权限。"), systemImage: "mic")
                    .font(.headline)
                Button(L10n.tr("授权蓝牙…"), action: model.requestVoiceBluetooth)
            case .microphoneConnection:
                SetupVoiceConnection(model: model)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            model.updateMicrophoneConnection()
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var installer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(L10n.tr("尚未检测到 BlackHole 2ch"), systemImage: "waveform").font(.headline)
            Text(L10n.tr("1. 从 Existential Audio 下载 BlackHole 2ch。"))
            Text(L10n.tr("2. 打开安装包，用 Mac 管理员权限完成安装。"))
            HStack(spacing: 14) {
                Link(
                    L10n.tr("下载 BlackHole 2ch"),
                    destination: URL(string: "https://existential.audio/downloads/BlackHole2ch-0.7.1.pkg")!
                )
                .buttonStyle(.borderedProminent)
                Link(L10n.tr("打开官方下载页"), destination: URL(string: "https://existential.audio/blackhole/")!)
                Button(L10n.tr("重新检查"), action: refresh)
            }
        }
    }

    private func refresh() {
        let current = SetupVoiceRequirements.read(model.microphoneRequirements)
        if current != requirements {
            requirements = current
            model.refreshPermissions()
        }
    }
}
