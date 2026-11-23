import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import IOKit.hid
import Observation
import RemoteCore

struct PermissionAccess {
    var postEvents: () -> Bool
    var accessibility: () -> Bool
    var listenEvents: (() -> Bool)?
    static var system: Self {
        Self(
            postEvents: CGPreflightPostEventAccess,
            accessibility: AXIsProcessTrusted,
            listenEvents: CGPreflightListenEventAccess
        )
    }
}

enum RemoteReadiness: Equatable {
    case noModel, unpaired, chooseDevice, ambiguous, needsInputMonitoring, monitorUnavailable
    case listening, paused, diagnosing, calibrating

    var title: String {
        switch self {
        case .noModel: L10n.tr("尚未添加遥控器")
        case .unpaired: L10n.tr("未连接")
        case .chooseDevice: L10n.tr("请选择已配对的遥控器")
        case .ambiguous: L10n.tr("已连接 · 设备无法区分")
        case .needsInputMonitoring: L10n.tr("已连接 · 缺少输入监控")
        case .monitorUnavailable: L10n.tr("已连接 · 监听未启动")
        case .listening: L10n.tr("已连接 · 正在监听")
        case .paused: L10n.tr("已暂停响应 · 仍可测试按键")
        case .diagnosing: L10n.tr("正在测试按键 · 动作暂停")
        case .calibrating: L10n.tr("校准中 · 动作暂停")
        }
    }
}

extension RemoteModel {
    @MainActor @Observable
    final class ConnectionState {
        fileprivate var discoveredDevices: [DeviceID] = []
        fileprivate var discoveredAmbiguities: Set<DeviceID> = []
        fileprivate var devices: [DeviceID] = []
        fileprivate var ambiguousDevices: Set<DeviceID> = []
        fileprivate var monitorState: InputMonitorState = .permission
        fileprivate var canListen: Bool
        fileprivate var canPost: Bool
        fileprivate var canUseAccessibility: Bool
        fileprivate var capturesKeyboard = false

        init(permissions: PermissionAccess) {
            canListen = permissions.listenEvents?() ?? false
            canPost = permissions.postEvents()
            canUseAccessibility = permissions.accessibility()
        }
    }

    var devices: [DeviceID] {
        connection.devices
    }

    var ambiguousDevices: Set<DeviceID> {
        connection.ambiguousDevices
    }

    var monitorState: InputMonitorState {
        connection.monitorState
    }

    var canListen: Bool {
        connection.canListen
    }

    var canPost: Bool {
        connection.canPost
    }

    var canUseAccessibility: Bool {
        connection.canUseAccessibility
    }

    var capturesKeyboard: Bool {
        connection.capturesKeyboard
    }

    var shortcutsNeedRestart: Bool {
        canUseAccessibility && !canPost
    }

    var connectedDevice: DeviceID? {
        config.selectedDevice.flatMap { device in
            guard devices.contains(device), catalog.model(for: device)?.id == remoteDefinition.id else { return nil }
            return device
        }
    }

    var connected: Bool {
        connectedDevice != nil
    }

    var selectedAmbiguousDevices: Set<DeviceID> {
        Set(ambiguousDevices.filter { catalog.model(for: $0)?.id == remoteDefinition.id })
    }

    var dataDirectory: URL {
        storeURL.deletingLastPathComponent()
    }

    var libraryDirectory: URL {
        dataDirectory.appending(path: "ResourceLibrary")
    }

    var resourceLoadIssues: [String] {
        catalog.loadIssues
    }

    var installedModels: [RemoteDefinition] {
        catalog.models
    }

    var hasRemote: Bool {
        !remoteDefinition.id.isEmpty
    }

    var remoteDefinition: RemoteDefinition {
        if let id = config.selectedModelID,
           let selected = installedModels.first(where: { $0.id == id }) {
            return selected
        }
        return config.selectedDevice.flatMap(catalog.model(for:)) ?? installedModels.first ?? .empty
    }

    var keys: [RemoteKey] {
        remoteDefinition.layout.keys
    }

    var hasVoiceKey: Bool {
        remoteDefinition.actionSlots.contains("voice")
    }

    var consumesContextMenu: Bool {
        remoteDefinition.manifest.behavior.consumesContextMenu
    }

    func installedOwner(of id: String) -> String? {
        catalog.owner(of: id)
    }

    /// Keep ZIP decompression and integrity scans off the UI actor.
    func installResourcePackage(from url: URL, sourceID: String? = nil) async throws {
        let directory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        if directory {
            try installModel(from: url, sourceID: sourceID)
            return
        }
        let temporary = FileManager.default.temporaryDirectory.appending(path: "remote-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let folder = try await Task.detached(priority: .userInitiated) {
            try PackageArchive.extract(url, to: temporary)
        }.value
        try Task.checkCancellation()
        try installModel(from: folder, sourceID: sourceID)
    }

    /// Select an installed remote independently of its hardware connection.
    func previewModel(_ id: String) {
        guard !hasConfigurationChanges, installedModels.contains(where: { $0.id == id }) else { return }
        if remoteDefinition.id != id || config.selectedModelID == nil {
            var updated = config
            updated.selectedModelID = id
            guard save(updated) else { return }
            clearCalibrationConflict()
            cancelLearning()
            cancelDictation()
            cancelGestures()
            clearHardwarePress()
            aliasedPresses.removeAll()
            onDismissMedia?()
        }
        let matching = selectableDevices.filter { catalog.model(for: $0)?.id == id }
        if matching.count == 1, let device = matching.first {
            selectDevice(device)
        } else {
            // Keep persisted hardware mapping, but never listen to another model.
            hid.selectedDevice = connectedDevice
        }
        // Config may already select this physical device after switching back
        // from an offline preview; reattach HID even when selectDevice is a no-op.
        hid.selectedDevice = connectedDevice
        resetSlot()
        onModelChanged?()
    }

    func resetSlot() {
        slot = keys.contains { $0.id == "ok" } ? "ok" : (keys.first?.id ?? "")
    }

    var canReadKeys: Bool {
        canListen && connected && monitorState == .listening &&
            !(connectedDevice.map(ambiguousDevices.contains) ?? false)
    }

    var selectableDevices: [DeviceID] {
        devices.filter { !ambiguousDevices.contains($0) }
    }

    var devicesForSelectedModel: [DeviceID] {
        selectableDevices.filter { catalog.model(for: $0)?.id == remoteDefinition.id }
    }

    var readiness: RemoteReadiness {
        guard hasRemote else { return .noModel }
        if monitorState == .ambiguous ||
            (connectedDevice.map(ambiguousDevices.contains) ?? !selectedAmbiguousDevices.isEmpty) {
            return .ambiguous
        }
        guard connected else { return devicesForSelectedModel.isEmpty ? .unpaired : .chooseDevice }
        guard canListen else { return .needsInputMonitoring }
        guard canReadKeys else { return .monitorUnavailable }
        if isDiagnosing {
            return .diagnosing
        }
        if learning != nil {
            return .calibrating
        }
        return isEnabled ? .listening : .paused
    }

    var connectionStatus: String {
        readiness.title
    }

    func refreshPermissions() {
        updateMonitorState(hid.refresh())
        connection.canPost = permissionAccess.postEvents()
        connection.canUseAccessibility = permissionAccess.accessibility()
        if !canUseAccessibility {
            cancelDictation()
        }
        updateCapture()
    }

    func updateCapture() {
        hid.keyboardCapture = keyboardCapture(in: foreground())
        updateMicrophoneConnection()
    }

    private func keyboardCapture(in context: ForegroundContext?) -> RemoteKeyboardCapture {
        guard isEnabled, !isDiagnosing, canPost, canUseAccessibility else { return .off }
        guard usesConfiguredRouting(in: context) else {
            var physicalKeys = Set(GenericNavigation.arrows + ["home", "power"])
            if isGlobalSlot("tv") {
                physicalKeys.insert("tv")
            }
            if defaultVoice?.isVoiceTrigger == true,
               remoteDefinition.manifest.behavior.nativeDictationKeys.contains("voice") {
                physicalKeys.insert("voice")
            }
            let usages = remoteDefinition.inputs.compactMap { input -> UInt64? in
                guard physicalKeys.contains(input.key), input.collectionPage == 1,
                      input.collectionUsage == 6, input.page == 7 else { return nil }
                return UInt64(exactly: input.usage)
            }
            return .navigation(Set(usages).sorted())
        }
        let preservesNativeF5 = context?.bundleID == AppTarget.chatGPT.bundleID
            && remoteDefinition.manifest.behavior.nativeDictationKeys.contains { key in
                let remapped = config.activeRemote?.keys.contains { $0.input.isKeyboardF5 && $0.slot != key }
                guard remapped != true else { return false }
                let action = runtimeAction(key, context: context)
                return action == .chatGPTDraft || action == .dictation
            }
        return preservesNativeF5 ? .exceptF5 : .full
    }

    func keyboardCaptureChanged(_ captured: Bool) {
        connection.capturesKeyboard = captured
        guard !captured else { return }
        cancelCodexDraft()
        cancelCodexScroll()
        if qqMusic.hasSession || gestures.values.contains(where: { $0.heldShortcut != nil }) {
            cancelGestures()
        }
        if isEnabled, !isDiagnosing, usesCodexPreset(in: foreground()) {
            messages.feedback = L10n.tr(Self.codexCaptureUnavailable)
        }
    }

    func updateMonitorState(_ state: InputMonitorState) {
        connection.monitorState = state
        // Read authorization independently: ambiguity and permission can coexist.
        connection.canListen = permissionAccess.listenEvents?() ?? (state != .permission)
        if !canReadKeys {
            aliasedPresses.removeAll()
            cancelLearning()
            cancelDictation()
            clearHardwarePress()
            cancelGestures()
            onDismissMedia?()
        }
        updateMicrophoneConnection()
    }

    func updateDevices(_ devices: [DeviceID]) {
        connection.discoveredDevices = devices
        connection.devices = devices.filter { catalog.model(for: $0) != nil }
        updateSelection()
    }

    func updateAmbiguity(_ devices: Set<DeviceID>) {
        connection.discoveredAmbiguities = devices
        connection.ambiguousDevices = devices.filter { catalog.model(for: $0) != nil }
        if !canReadKeys {
            aliasedPresses.removeAll()
            cancelLearning()
            cancelDictation()
            clearHardwarePress()
            cancelGestures()
            onDismissMedia?()
        }
        updateMicrophoneConnection()
    }

    private func updateSelection() {
        if connectedDevice == nil || connectedDevice.map(ambiguousDevices.contains) == true,
           selectableDevices.filter({ catalog.model(for: $0)?.id == remoteDefinition.id }).count == 1,
           let device = selectableDevices.first(where: { catalog.model(for: $0)?.id == remoteDefinition.id }) {
            selectDevice(device)
        }
        if !canReadKeys {
            aliasedPresses.removeAll()
            cancelLearning()
            cancelDictation()
            clearHardwarePress()
            cancelGestures()
            onDismissMedia?()
        }
        updateMicrophoneConnection()
    }

    func requestListen() {
        if !IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) {
            openPrivacy("Privacy_ListenEvent")
        }
        refreshPermissions()
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        if !AXIsProcessTrustedWithOptions(options as CFDictionary) {
            openPrivacy("Privacy_Accessibility")
        }
        refreshPermissions()
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    func openBluetooth() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestVoiceBluetooth() {
        if microphoneRequirements.bluetoothAuthorized() {
            updateMicrophoneConnection()
            return
        }
        if !remoteMicrophone.requestBluetoothAuthorization() {
            openPrivacy("Privacy_Bluetooth")
        }
    }

    func refreshDiscoveredDevices() {
        updateAmbiguity(connection.discoveredAmbiguities)
        updateDevices(connection.discoveredDevices)
    }
}
