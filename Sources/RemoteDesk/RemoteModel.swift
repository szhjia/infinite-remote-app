import Foundation
import Observation
import RemoteCore

@MainActor @Observable
final class RemoteModel {
    private(set) var config = Configuration()
    private(set) var storageError: String?
    private(set) var canSave = true
    let connection: ConnectionState
    let hardware = HardwareState()
    let edits = EditingState()
    let execution = ExecutionState()
    let messages = Messages()
    private(set) var activity: [Activity] = []
    var feedback: String? {
        messages.feedback
    }

    var error: String? {
        messages.error
    }

    var requestedPermission: PermissionKind?
    var slot = "ok"
    let remoteMicrophone = RemoteMicrophone()
    var microphoneBlock: MicrophoneBlock? = .disconnected
    private(set) var activeBundleID: String?
    private(set) var contextGeneration = 0
    var editingBundleID: String?

    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            if !isEnabled {
                cancelPendingAction()
                cancelLearning()
                cancelDictation()
                cancelGestures()
                onDismissMedia?()
            }
            updateCapture()
        }
    }

    let dictation: DictationController
    var dictationInput: ButtonInput?

    let hid: any RemoteInputSource
    let storeURL: URL
    let permissionAccess: PermissionAccess
    let microphoneRequirements: RemoteMicrophone.Requirements
    private(set) var catalog: RemoteCatalog
    var onModelChanged: (() -> Void)?

    typealias VideoExecutor = @MainActor (
        VideoNavigationCommand,
        ForegroundContext,
        @MainActor () -> ForegroundContext?
    ) async throws -> Void
    let runVideo: VideoExecutor
    let runAction: @MainActor (AgentAction, AppTarget?) async throws -> Void
    let foreground: @MainActor () -> ForegroundContext?
    let isChatGPTEnabled: Bool
    let finderSupportsNavigation: @MainActor (ForegroundContext) -> Bool
    let startSystemDictation: @MainActor (ForegroundContext) throws -> SystemDictation.Outcome
    let postVoice: @MainActor (KeyboardShortcut, Bool) throws -> Void
    let postShortcutEdge: @MainActor (KeyboardShortcut, Bool, pid_t) throws -> Void
    let qqMusic: QQMusicNavigation
    let codexAccess: CodexConversationControl.Access
    let codexDraft = CodexDraftConfirmation()
    var codexVoice: CodexVoicePress?
    var codexDraftTask: Task<Void, Never>?
    var codexScroll: (button: ButtonInput, task: Task<Void, Never>)?
    var heldVoice: (button: ButtonInput, shortcut: KeyboardShortcut)?
    var microphonePress: (button: ButtonInput, context: ForegroundContext)?

    let powerHoldDelay: Duration
    let doubleClickDelay: Duration
    let gestureNow: @MainActor () -> ContinuousClock.Instant
    var gestures: [String: GesturePress] = [:]
    var pendingTaps: [String: PendingTap] = [:]

    var aliasedPresses: [String: AliasedPress] = [:]
    var onShowMedia: (() -> Void)?
    var onSwitchApps: (() -> Void)?
    var onMediaKey: ((String, Bool) -> Bool)?
    var onDismissMedia: (() -> Void)?

    convenience init() {
        let directory = ProcessInfo.processInfo.environment["INFINITE_REMOTE_DATA_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? URL.applicationSupportDirectory.appending(path: "RemoteDesk", directoryHint: .isDirectory)
        self.init(
            hid: HIDMonitor(recoveryURL: directory.appending(path: "keyboard-capture.json")),
            storeURL: directory.appending(path: "configuration.json"),
            foreground: ForegroundContext.current,
            currentWindow: ForegroundContext.currentWindow,
            finderSupportsNavigation: AgentRunner.finder.supports,
            postVoice: AgentRunner.postVoiceEdge,
            runAction: AgentRunner.run
        )
    }

    init(
        hid: any RemoteInputSource,
        storeURL: URL,
        dictation: DictationController = DictationController(),
        permissions: PermissionAccess = .system,
        powerHoldDelay: Duration = .milliseconds(600),
        doubleClickDelay: Duration = .milliseconds(300),
        gestureNow: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        foreground: @escaping @MainActor () -> ForegroundContext? = ForegroundContext.current,
        currentWindow: (@MainActor () -> ForegroundContext?)? = nil,
        isChatGPTEnabled: Bool = AgentRunner.isChatGPTEnabled,
        finderSupportsNavigation: @escaping @MainActor (ForegroundContext) -> Bool = { _ in true },
        startSystemDictation: @escaping @MainActor (ForegroundContext) throws -> SystemDictation
            .Outcome = SystemDictation.start,
        postVoice: @escaping @MainActor (KeyboardShortcut, Bool) throws -> Void = AgentRunner.postVoiceEdge,
        postShortcutEdge: @escaping @MainActor (KeyboardShortcut, Bool, pid_t) throws -> Void = AgentRunner
            .postShortcutEdge,
        qqMusic: QQMusicNavigation = QQMusicNavigation(),
        microphoneRequirements: RemoteMicrophone.Requirements = .system,
        codexAccess: CodexConversationControl.Access = .system,
        runVideo: @escaping VideoExecutor = VideoNavigation.run,
        runAction: @escaping @MainActor (AgentAction, AppTarget?) async throws -> Void
    ) {
        self.dictation = dictation
        permissionAccess = permissions
        self.microphoneRequirements = microphoneRequirements
        connection = ConnectionState(permissions: permissions)
        self.hid = hid
        self.storeURL = storeURL
        catalog = RemoteCatalog(directory: storeURL.deletingLastPathComponent()
            .appending(path: "RemoteModels", directoryHint: .isDirectory))
        self.runVideo = runVideo
        self.runAction = runAction
        self.foreground = foreground
        self.isChatGPTEnabled = isChatGPTEnabled
        self.finderSupportsNavigation = finderSupportsNavigation
        self.startSystemDictation = startSystemDictation
        self.postVoice = postVoice
        self.postShortcutEdge = postShortcutEdge
        self.qqMusic = qqMusic
        self.codexAccess = codexAccess
        activeBundleID = foreground()?.bundleID
        self.powerHoldDelay = powerHoldDelay
        self.doubleClickDelay = doubleClickDelay
        self.gestureNow = gestureNow
        var didUpgrade = false
        do {
            let original = try Data(contentsOf: storeURL)
            let decoded = try JSONDecoder().decode(Configuration.self, from: original)
            if decoded.version == Configuration.currentVersion {
                config = decoded
            } else if (1 ..< Configuration.currentVersion).contains(decoded.version) {
                config = decoded
                config.upgradeLegacy(installedModelIDs: Set(catalog.models.map(\.id)))
                do {
                    try Self.backUp(original, version: decoded.version, at: storeURL)
                    didUpgrade = true
                } catch {
                    canSave = false
                    storageError = L10n.tr("无法备份旧配置，本次更改不会覆盖原文件。")
                }
            } else {
                canSave = false
                storageError = L10n.tr("配置来自其他版本，本次更改不会覆盖原文件。")
            }
        } catch let failure as CocoaError where failure.code == .fileReadNoSuchFile {
            // The initial configuration is saved after the first edit.
        } catch {
            canSave = false
            storageError = L10n.tr("无法读取配置，本次更改不会覆盖原文件。")
        }
        hid.selectedDevice = config.selectedDevice.flatMap { catalog.model(for: $0) == nil ? nil : $0 }
        resetSlot()
        hid.onDevices = { [weak self] devices in self?.updateDevices(devices) }
        hid.onAmbiguousDevices = { [weak self] devices in self?.updateAmbiguity(devices) }
        hid.onMonitorState = { [weak self] state in self?.updateMonitorState(state) }
        hid.onEvent = { [weak self] device, event in self?.receive(device, event) }
        hid.onKeyboardCapture = { [weak self] capture in self?.keyboardCaptureChanged(capture) }
        let microphoneWindow = currentWindow ?? foreground
        remoteMicrophone.canStream = { [weak self] in
            guard let self, microphoneBlock == nil, let press = microphonePress else { return false }
            return press.context.matches(microphoneWindow())
        }
        remoteMicrophone.onBluetoothAuthorizationChanged = { [weak self] in self?.updateMicrophoneConnection() }
        if didUpgrade {
            save()
        }
    }
}

extension RemoteModel {
    private static func backUp(_ original: Data, version: Int, at storeURL: URL) throws {
        let backup = storeURL.appendingPathExtension("v\(version).backup")
        if FileManager.default.fileExists(atPath: backup.path) {
            if (try? Data(contentsOf: backup)) == original {
                return
            }
            try original.write(to: backup.appendingPathExtension(UUID().uuidString), options: .atomic)
        } else {
            try original.write(to: backup, options: .atomic)
        }
    }

    func installModel(from url: URL, sourceID: String? = nil) throws {
        try requireNoInstallDraft()
        let prepared = try RemoteCatalog.prepare(.local(url), in: catalog.directory, sourceID: sourceID)
        defer { prepared.discard() }
        try finishInstallation(prepared)
    }

    func installResourcePackage(from url: URL, sourceID: String? = nil) async throws {
        try await installResourcePackage(.local(url), sourceID: sourceID)
    }

    func installResourcePackage(_ input: RemoteCatalog.InstallInput, sourceID: String?) async throws {
        try Task.checkCancellation()
        try requireNoInstallDraft()
        let directory = catalog.directory
        let preparation = Task.detached(priority: .userInitiated) {
            try RemoteCatalog.prepare(input, in: directory, sourceID: sourceID)
        }
        let prepared = try await withTaskCancellationHandler {
            try await preparation.value
        } onCancel: {
            preparation.cancel()
        }
        defer { prepared.discard() }
        try Task.checkCancellation()
        try finishInstallation(prepared)
    }

    private func requireNoInstallDraft() throws {
        guard !hasConfigurationChanges else {
            throw RemotePackageError.invalid(L10n.tr("请先保存或放弃当前配置更改。"))
        }
    }

    private func finishInstallation(_ prepared: RemoteCatalog.PreparedInstallation) throws {
        try requireNoInstallDraft()
        let previousID = remoteDefinition.id
        let configuredSlots = config.agents.reduce(into: [String: Set<String>]()) { slotsByModel, profile in
            guard let modelID = profile.modelID else { return }
            slotsByModel[modelID, default: []].formUnion(profile.actions.keys)
        }
        let definition = try catalog.install(
            prepared,
            configuredSlotsByModel: storageError == nil ? configuredSlots : nil
        )
        cancelPendingAction()
        cancelLearning()
        cancelDictation()
        cancelGestures()
        clearHardwarePress()
        aliasedPresses.removeAll()
        onDismissMedia?()
        if previousID.isEmpty {
            config.selectedModelID = definition.id
            save()
        }
        refreshDiscoveredDevices()
        if !connected {
            previewModel(definition.id)
        }
        resetSlot()
        onModelChanged?()
        messages.error = nil
        messages.feedback = L10n.format("已导入型号：%@", definition.manifest.name)
    }

    func setRemoteMicrophoneEnabled(_ enabled: Bool) {
        guard supportsRemoteMicrophone, usesRemoteMicrophone != enabled else { return }
        var updated = config
        var choices = updated.remoteMicrophoneEnabledByModel ?? [:]
        choices[remoteDefinition.id] = enabled
        updated.remoteMicrophoneEnabledByModel = choices
        if !save(updated), !enabled {
            // Turning off capture takes effect now even if the preference cannot be written.
            config.remoteMicrophoneEnabledByModel = choices
            updateMicrophoneConnection()
        }
    }

    func foregroundChanged() {
        contextGeneration &+= 1
        let current = foreground()
        activeBundleID = current?.bundleID
        cancelGestures(preservingVideoBrowseIn: current)
        cancelDictation(preserveMicrophone: microphonePress?.context.matches(current) == true)
        updateCapture()
    }

    func stopResponding() {
        isEnabled = false
    }

    func selectDevice(_ id: DeviceID) {
        guard let definition = catalog.model(for: id), devices.contains(id), !ambiguousDevices.contains(id),
              config.selectedDevice != id || config.selectedModelID != definition.id,
              definition.id == remoteDefinition.id || !hasConfigurationChanges else { return }
        let previousModelID = remoteDefinition.id
        var updated = config
        updated.selectedModelID = definition.id
        updated.selectDevice(id, layout: .generic)
        guard writeConfiguration(updated) else { return }
        cancelPendingAction()
        clearCalibrationConflict()
        aliasedPresses.removeAll()
        cancelLearning()
        cancelDictation()
        clearHardwarePress()
        cancelGestures()
        onDismissMedia?()
        config = updated
        hid.selectedDevice = id
        resetSlot()
        if previousModelID != definition.id {
            onModelChanged?()
        }
        messages.feedback = nil
        messages.error = nil
        activity = []
        updateCapture()
    }

    func clearActivity() {
        activity.removeAll(keepingCapacity: true)
    }

    func reportError(_ message: String) {
        messages.error = message
    }

    func record(_ signal: String) {
        activity.insert(Activity(time: .now, text: signal), at: 0)
        if activity.count > 20 {
            activity.removeLast()
        }
    }

    @discardableResult
    func save(_ updated: Configuration? = nil) -> Bool {
        guard writeConfiguration(updated ?? config) else { return false }
        if let updated {
            config = updated
        }
        updateCapture()
        return true
    }

    private func writeConfiguration(_ value: Configuration) -> Bool {
        guard canSave else { return false }
        do {
            try FileManager.default.createDirectory(
                at: storeURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(value).write(to: storeURL, options: .atomic)
            storageError = nil
            return true
        } catch {
            storageError = L10n.format("配置保存失败：%@", String(describing: error.localizedDescription))
            return false
        }
    }
}

extension RemoteModel {
    @MainActor @Observable
    final class Messages {
        var feedback: String?
        var error: String?
    }
}
