@preconcurrency import CoreBluetooth
import Observation
import OSLog
import RemoteCore

struct ATVVNotificationSetup {
    enum Channel { case control, audio }
    private var awaiting: Channel? = .control

    mutating func confirm(_ channel: Channel) -> Bool {
        guard channel == awaiting else { return false }
        awaiting = channel == .control ? .audio : nil
        return true
    }
}

/// The RC003 microphone is a separate BLE service on the paired HID device.
@MainActor @Observable
final class RemoteMicrophone: NSObject {
    private enum Phase { case stopped, connecting, negotiating, ready, opening, streaming }
    private static let service = CBUUID(string: "AB5E0001-5A21-4F05-BC7D-AF01F617B664")
    private static let commandID = CBUUID(string: "AB5E0002-5A21-4F05-BC7D-AF01F617B664")
    private static let audioID = CBUUID(string: "AB5E0003-5A21-4F05-BC7D-AF01F617B664")
    private static let controlID = CBUUID(string: "AB5E0004-5A21-4F05-BC7D-AF01F617B664")
    private static let log = Logger(subsystem: "com.xahacktech.infinite-remote", category: "RemoteMicrophone")
    private(set) var status: String? {
        didSet {
            if let status, oldValue != status {
                Self.log.notice("\(status, privacy: .public)")
            }
        }
    }

    private(set) var isForwardingAudio = false
    private var phase = Phase.stopped
    var isConnecting: Bool {
        phase == .connecting || phase == .negotiating
    }

    var isConnected: Bool {
        phase == .ready || phase == .opening || phase == .streaming
    }

    private var target: UUID?
    @ObservationIgnored private var reconnect: Task<Void, Never>?
    @ObservationIgnored private var reconnectDelay = 1
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var permissionCentral: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var commandCharacteristic: CBCharacteristic?
    @ObservationIgnored private var notificationSetup = ATVVNotificationSetup()
    @ObservationIgnored private var audioCharacteristic: CBCharacteristic?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var drain: Task<Void, Never>?
    @ObservationIgnored private var pendingStart: (command: [UInt8], deadline: ContinuousClock.Instant)?
    @ObservationIgnored private var pendingStartExpiry: Task<Void, Never>?
    @ObservationIgnored private var streamID: UInt8?
    @ObservationIgnored private var awaitingAudioForPress = false
    @ObservationIgnored private var transfer: RemoteMicrophoneTransfer?
    @ObservationIgnored private var frameLength = 120
    @ObservationIgnored private var output: LoopbackOutput?
    @ObservationIgnored var canStream: () -> Bool = { false }
    @ObservationIgnored var onBluetoothAuthorizationChanged: () -> Void = {}

    func requestBluetoothAuthorization() -> Bool {
        guard CBCentralManager.authorization == .notDetermined else { return false }
        if permissionCentral == nil {
            permissionCentral = makeCentralManager()
        }
        return true
    }

    func connect(_ identifier: UUID?, enabled: Bool) {
        let selected = enabled ? identifier : nil
        guard let selected else {
            if target != nil {
                disconnect()
            }
            target = nil
            status = enabled ? L10n.tr("无法确认所选遥控器的蓝牙身份。") : nil
            return
        }
        guard selected != target else { return }
        disconnect()
        target = selected
        reconnectDelay = 1
        startConnection()
    }

    private func startConnection() {
        status = L10n.tr("正在连接遥控器麦克风…")
        phase = .connecting
        central = makeCentralManager()
    }

    private func makeCentralManager() -> CBCentralManager {
        CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func voicePressDidBegin() {
        if phase == .ready {
            awaitingAudioForPress = true
            status = L10n.tr("正在等待遥控器音频…")
        }
        guard let pending = pendingStart else { return }
        guard ContinuousClock.now < pending.deadline else {
            clearPendingStart(stopping: true)
            return
        }
        clearPendingStart()
        receiveControl(pending.command)
    }

    func voicePressDidEnd() {
        Self.log.notice("Physical microphone key released")
        clearPendingStart(stopping: true)
        if phase == .opening {
            cancelRecording()
            status = L10n.tr("未收到遥控器音频，请按住语音键说话。")
        } else if phase == .ready, awaitingAudioForPress {
            status = L10n.tr("未收到遥控器音频，请按住语音键说话。")
        }
        awaitingAudioForPress = false
        if phase == .streaming {
            setTimeout(.seconds(1))
        }
    }

    func cancelRecording(reason: String = "interrupted") {
        clearPendingStart(stopping: true)
        drain?.cancel()
        let hadPress = awaitingAudioForPress
        if hadPress || phase == .opening || phase == .streaming {
            Self.log.notice("Remote microphone capture canceled")
        }
        awaitingAudioForPress = false
        if phase == .opening || phase == .streaming {
            write([0x0D, streamID ?? 0])
            logTransferEnd(reason)
            finish()
        } else if phase == .ready, hadPress {
            status = L10n.tr("遥控器收音已取消。")
        }
        output?.stop()
    }

    private func disconnect(message: String? = nil, keepCentral: Bool = false) {
        reconnect?.cancel()
        reconnect = nil
        cancelRecording()
        timeout?.cancel()
        if let peripheral {
            peripheral.delegate = nil
            central?.cancelPeripheralConnection(peripheral)
        }
        if !keepCentral {
            central?.delegate = nil
            central = nil
        }
        peripheral = nil
        commandCharacteristic = nil
        audioCharacteristic = nil
        notificationSetup = ATVVNotificationSetup()
        phase = .stopped
        status = message
    }

    private func retryConnection(message: String) {
        disconnect(message: message)
        guard let target else { return }
        let delay = reconnectDelay
        reconnectDelay = min(delay * 2, 8)
        reconnect = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.target == target else { return }
            reconnect = nil
            startConnection()
        }
    }
}

private extension RemoteMicrophone {
    func receiveControl(_ bytes: [UInt8]) {
        switch bytes[0] {
        case 0x0B where phase == .negotiating:
            guard let length = ATVVAudio.frameLength(bytes) else {
                disconnect(message: L10n.tr("遥控器音频格式不受支持。"))
                return
            }
            frameLength = length
            reconnectDelay = 1
            finish()
        case 0x08 where phase == .ready:
            guard canStream() else {
                deferStart(bytes)
                return
            }
            phase = .opening
            write([0x0C, 0])
            setTimeout(.seconds(3))
        case 0x04 where (phase == .opening || phase == .ready) && bytes.count >= 4:
            openStream(bytes)
        case 0x0A where phase == .streaming:
            transfer?.synchronize(bytes)
        case 0x00 where phase == .streaming || phase == .opening:
            closeStream()
        case 0x00:
            clearPendingStart()
        default: break
        }
    }

    func openStream(_ command: [UInt8]) {
        let identifier = command[3]
        guard canStream() else {
            if phase == .ready {
                deferStart(command)
            } else {
                write([0x0D, identifier])
                finish()
            }
            return
        }
        drain?.cancel()
        let output = output ?? LoopbackOutput()
        guard command[2] == 2 else {
            write([0x0D, identifier])
            finish(message: L10n.tr("遥控器音频格式不受支持。"))
            return
        }
        guard output.start() else {
            write([0x0D, identifier])
            finish(message: L10n.tr("无法向 BlackHole 2ch 输出遥控器音频。"))
            return
        }
        self.output = output
        streamID = identifier
        phase = .streaming
        transfer = RemoteMicrophoneTransfer(frameLength: frameLength, logger: Self.log)
        status = L10n.tr("正在等待遥控器音频…")
        Self.log.notice("ATVV stream opened; waiting for audio frames")
        setTimeout(.seconds(3))
    }

    func closeStream() {
        guard flushAudio() else { return }
        logTransferEnd("remote close")
        finishTransfer()
        drain = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled {
                self?.output?.stop()
            }
        }
    }

    func deferStart(_ command: [UInt8]) {
        // BLE can report the same button before IOHID. Hold only the control
        // packet for a short interval. Audio is accepted only after the HID press.
        if pendingStart != nil {
            if command[0] == 0x04 {
                pendingStart?.command = command
            }
            return
        }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(250))
        pendingStart = (command, deadline)
        pendingStartExpiry = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            if !Task.isCancelled {
                self?.clearPendingStart(stopping: true)
            }
        }
    }

    func clearPendingStart(stopping: Bool = false) {
        if stopping, let command = pendingStart?.command, command[0] == 0x04 {
            write([0x0D, command[3]])
        }
        pendingStart = nil
        pendingStartExpiry?.cancel()
        pendingStartExpiry = nil
    }

    func receiveAudio(_ data: Data) {
        guard let transfer else { return }
        transfer.append(data)
        if transfer.hasBatch {
            flushAudio()
        }
    }

    @discardableResult
    func flushAudio() -> Bool {
        guard let transfer else { return true }
        switch transfer.flush(to: output) {
        case .empty: return true
        case .failed:
            cancelRecording(reason: "loopback write failed")
            status = L10n.tr("无法向 BlackHole 2ch 输出遥控器音频。")
            return false
        case .forwarded: break
        }
        if !isForwardingAudio {
            isForwardingAudio = true
            status = L10n.tr("正在向 BlackHole 2ch 传送遥控器音频…")
            if awaitingAudioForPress {
                setTimeout(.seconds(60))
            }
        }
        return true
    }

    func finishTransfer() {
        let sent = isForwardingAudio
        finish(message: L10n.tr(sent
                ? "上次收音已传送到 BlackHole 2ch。"
                : "未收到遥控器音频，请按住语音键说话。"))
    }

    func logTransferEnd(_ reason: String) {
        transfer?.logEnd(reason, keyHeld: canStream, returnedSamples: output?.completedSamples ?? 0)
    }

    func finish(message: String? = nil) {
        timeout?.cancel()
        streamID = nil
        awaitingAudioForPress = false
        isForwardingAudio = false
        transfer = nil
        phase = .ready
        status = message ?? L10n.tr(BlackHoleDevice.currentID() == nil
            ? "麦克风已连接，但未检测到 BlackHole 2ch。"
            : "遥控器麦克风已就绪 · BlackHole 2ch")
    }

    func setTimeout(_ duration: Duration) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self else { return }
            if phase == .streaming || phase == .opening {
                let sent = isForwardingAudio
                cancelRecording(reason: "stream timeout")
                status = L10n.tr(sent
                    ? "上次收音已传送到 BlackHole 2ch。"
                    : "未收到遥控器音频，请按住语音键说话。")
            } else {
                retryConnection(message: L10n.tr("遥控器麦克风连接超时。"))
            }
        }
    }

    func write(_ bytes: [UInt8]) {
        guard let commandCharacteristic, let peripheral else { return }
        let type: CBCharacteristicWriteType = commandCharacteristic.properties
            .contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(Data(bytes), for: commandCharacteristic, type: type)
    }
}

extension RemoteMicrophone: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central === permissionCentral {
            if CBCentralManager.authorization != .notDetermined {
                permissionCentral = nil
                onBluetoothAuthorizationChanged()
            }
            return
        }
        guard central === self.central, let target else { return }
        switch central.state {
        case .poweredOn:
            guard peripheral == nil else { return }
            guard let match = central.retrievePeripherals(withIdentifiers: [target])
                .first(where: { $0.identifier == target }) else {
                retryConnection(message: L10n.tr("找不到所选遥控器的麦克风。"))
                return
            }
            phase = .connecting
            status = L10n.tr("正在连接遥控器麦克风…")
            peripheral = match
            match.delegate = self
            central.connect(match)
            setTimeout(.seconds(8))
        case .unauthorized:
            disconnect(message: L10n.tr("遥控器麦克风需要蓝牙权限。"), keepCentral: true)
        case .poweredOff, .unsupported, .resetting:
            disconnect(message: L10n.tr("蓝牙暂不可用。"), keepCentral: true)
        default: break
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central, peripheral === self.peripheral else { return }
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error _: Error?) {
        if central === self.central, peripheral === self.peripheral {
            retryConnection(message: L10n.tr("遥控器麦克风连接失败。"))
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error _: Error?
    ) {
        if central === self.central, peripheral === self.peripheral {
            retryConnection(message: L10n.tr("遥控器麦克风已断开。"))
        }
    }
}

extension RemoteMicrophone: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral else { return }
        guard error == nil else {
            retryConnection(message: L10n.tr("遥控器麦克风连接失败。"))
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            disconnect(message: L10n.tr("遥控器没有公开 ATVV 语音服务。"))
            return
        }
        peripheral.discoverCharacteristics([Self.commandID, Self.audioID, Self.controlID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral else { return }
        guard error == nil else {
            retryConnection(message: L10n.tr("遥控器麦克风连接失败。"))
            return
        }
        let characteristics = service.characteristics ?? []
        guard let commandCharacteristic = characteristics.first(where: { $0.uuid == Self.commandID }),
              commandCharacteristic.properties.contains(.write) || commandCharacteristic.properties
                  .contains(.writeWithoutResponse),
              let audio = characteristics.first(where: { $0.uuid == Self.audioID }),
              audio.properties.contains(.notify),
              let control = characteristics.first(where: { $0.uuid == Self.controlID }),
              control.properties.contains(.notify) else {
            disconnect(message: L10n.tr("遥控器语音服务不完整。"))
            return
        }
        self.commandCharacteristic = commandCharacteristic
        audioCharacteristic = audio
        // RC003 can complete negotiation but send silent audio when the audio
        // subscription is installed first. Wait for the control CCCD to succeed.
        peripheral.setNotifyValue(true, for: control)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard peripheral === self.peripheral else { return }
        guard error == nil, characteristic.isNotifying else {
            retryConnection(message: L10n.tr("无法订阅遥控器音频。"))
            return
        }
        guard phase == .connecting else { return }
        if characteristic.uuid == Self.controlID, notificationSetup.confirm(.control),
           let audioCharacteristic {
            Self.log.notice("ATVV control notifications enabled; subscribing to audio")
            peripheral.setNotifyValue(true, for: audioCharacteristic)
        } else if characteristic.uuid == Self.audioID, notificationSetup.confirm(.audio) {
            Self.log.notice("ATVV audio notifications enabled; negotiating audio format")
            phase = .negotiating
            write([0x0A, 1, 0, 0, 3, 3])
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor _: CBCharacteristic, error: Error?) {
        if peripheral === self.peripheral, error != nil {
            retryConnection(message: L10n.tr("遥控器语音命令发送失败。"))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral else { return }
        guard error == nil else {
            retryConnection(message: L10n.tr("无法读取遥控器音频。"))
            return
        }
        guard let data = characteristic.value, !data.isEmpty else { return }
        if characteristic.uuid == Self.controlID {
            receiveControl(Array(data))
        } else if characteristic.uuid == Self.audioID, phase == .streaming {
            receiveAudio(data)
        }
    }
}
