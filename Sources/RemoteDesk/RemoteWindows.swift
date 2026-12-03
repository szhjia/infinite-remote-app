import AppKit
import Carbon
import Observation
import SwiftUI

@MainActor @Observable
final class RemoteWindows: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = RemoteModel()
    let mediaSettings = MediaSettings()
    private(set) var appUpdater: AppUpdater?
    private let mediaLauncher = MediaLauncher()
    @ObservationIgnored lazy var resourceLibrary = ResourceLibrary(directory: model.libraryDirectory)
    var settingsPane = AppSettingsPane.permissions
    private var setupWindow: NSWindow?
    private var showsSetupKeyboardFocus = false
    private var hasPresentedWorkspace = false
    var isMenuBarItemInserted = false
    private(set) var needsInitialSetup = false
    private(set) var didDeferSetup = false
    private var firstKeyToConfigure: String?
    private(set) var workspacePage: Workspace.Page = .remote {
        didSet {
            if let configuration {
                configuration.title = workspacePage.title
                workspaceTitlebar?.update(for: configuration.frame.width)
            }
        }
    }

    private(set) var isWorkspaceVisible = false
    var isRemoteModelVisible = false
    var isRemoteAlwaysOnTop = UserDefaults.standard.bool(forKey: RemoteWindows.remoteAlwaysOnTopKey) {
        didSet {
            UserDefaults.standard.set(isRemoteAlwaysOnTop, forKey: Self.remoteAlwaysOnTopKey)
            remote?.level = remoteWindowLevel
        }
    }

    var remote: NSWindow?
    private var windowEventMonitor: Any?
    private var foregroundObserver: ForegroundObserver?
    private(set) var configuration: NSWindow?
    @ObservationIgnored private var workspaceTitlebar: WorkspaceTitlebar?
    private let termination = AppTermination()
    private var restartRequested = false
    static let remoteModelVisibilityKey = "RemoteDesk.remoteModelVisible"
    private static let remoteAlwaysOnTopKey = "RemoteDesk.remoteAlwaysOnTop"
    private var buttonTestWindow: NSWindow?

    var remoteWindowLevel: NSWindow.Level {
        isRemoteAlwaysOnTop ? .floating : .normal
    }

    func applicationDidFinishLaunching(_: Notification) {
        NSApp.setActivationPolicy(.regular)
        if let iconName = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
           let iconURL = Bundle.main.url(forResource: iconName, withExtension: nil),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
        model.onModelChanged = { [weak self] in self?.resizeRemoteForModel() }
        model.onShowMedia = { [weak self] in self?.showMedia() }
        model.onSwitchApps = { [weak self] in self?.mediaLauncher.showRunningApps() }
        model.onMediaKey = { [weak self] slot, keyboard in
            self?.mediaLauncher.routeRemoteKey(slot, nativeKeyboard: keyboard) ?? false
        }
        model.onDismissMedia = { [weak self] in self?.mediaLauncher.dismiss() }
        mediaLauncher.onError = { [weak self] message in self?.model.reportError(message) }
        foregroundObserver = ForegroundObserver { [weak self] in
            AgentRunner.finder.reset()
            self?.model.foregroundChanged()
        }
        windowEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            guard let self else { return event }
            if let setupWindow, event.window === setupWindow {
                updateSetupKeyboardFocus(for: event)
            }
            guard event.type == .keyDown || event.type == .keyUp,
                  Int(event.keyCode) == kVK_ContextualMenu,
                  let remote, event.window === remote,
                  model.isEnabled, model.canReadKeys,
                  model.consumesContextMenu else { return event }
            // The package declares native Menu handling through HID. Let that path own the
            // action instead of opening the model's SwiftUI context menu.
            return nil
        }
        model.refreshPermissions()
        let defaults = UserDefaults.standard
        defaults.register(defaults: [Self.remoteModelVisibilityKey: true])
        isRemoteModelVisible = defaults.bool(forKey: Self.remoteModelVisibilityKey)
        needsInitialSetup = SetupStartup.requiresGuide(in: defaults, hasModel: model.hasRemote)
        if needsInitialSetup {
            SetupStartup.begin(in: defaults)
        }
        showWorkspace()
        appUpdater = AppUpdater()
    }

    func applicationDidBecomeActive(_: Notification) {
        model.refreshPermissions()
        foregroundObserver?.observeWindow()
    }

    func applicationDidHide(_: Notification) {
        updateWorkspaceVisibility()
    }

    func applicationDidUnhide(_: Notification) {
        updateWorkspaceVisibility()
    }

    func applicationWillTerminate(_: Notification) {
        model.stopResponding()
        foregroundObserver?.stop()
        AgentRunner.finder.reset()
        if let windowEventMonitor {
            NSEvent.removeMonitor(windowEventMonitor)
        }
        mediaLauncher.dismiss()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        var prepareRestart: (() -> Bool)?
        if restartRequested {
            restartRequested = false
            prepareRestart = { self.scheduleSetupRelaunch() }
        }
        return termination.begin(
            model: model,
            prepareRestart: prepareRestart,
            saveFailed: showQuitSaveFailure,
            reply: { sender.reply(toApplicationShouldTerminate: $0) }
        )
    }

    private func showQuitSaveFailure(_ message: String) {
        workspacePage = .remote
        if setupWindow != nil {
            deferSetup()
        } else {
            showWorkspace()
        }
        let alert = NSAlert()
        alert.messageText = L10n.tr("未能保存按键映射。")
        alert.informativeText = message
        if let configuration {
            alert.beginSheetModal(for: configuration.attachedSheet ?? configuration)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        showWorkspace()
        return false
    }
}

extension RemoteWindows {
    func showWorkspace() {
        if setupWindow != nil || (needsInitialSetup && !didDeferSetup) {
            showSetup()
            return
        }
        let window = configurationWindow()
        if NSApp.isHidden {
            NSApp.unhide(nil)
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        present(window)
        updateWorkspaceVisibility()
        if isWorkspaceVisible, !hasPresentedWorkspace {
            hasPresentedWorkspace = true
            isMenuBarItemInserted = true
        }
        updateRemoteAttachment()
    }

    func toggleWorkspace() {
        updateWorkspaceVisibility()
        if isWorkspaceVisible {
            configuration?.close()
        } else {
            showWorkspace()
        }
    }

    private func updateWorkspaceVisibility() {
        isWorkspaceVisible = configuration?.isVisible == true && configuration?.isMiniaturized == false && !NSApp
            .isHidden
    }

    private func showMedia() {
        model.cancelGestures()
        mediaLauncher.show(mediaSettings.selection())
    }

    func showMediaPreview(_ apps: [MediaSettings.LaunchItem], didClose: @escaping () -> Void) {
        mediaLauncher.show(apps, previewCompletion: didClose)
    }

    private func configurationWindow() -> NSWindow {
        if let configuration {
            return configuration
        }
        let layout = WorkspaceLayout.load(from: model.dataDirectory)
        let available = NSScreen.main?.visibleFrame.size ?? layout.initialSize
        let size = NSSize(
            width: min(layout.initialSize.width, available.width),
            height: min(layout.initialSize.height, available.height)
        )
        let window = titledWindow(
            workspacePage.title,
            size: size,
            extraStyle: .fullSizeContentView,
            content: Workspace(
                model: model,
                library: resourceLibrary,
                page: Binding(
                    get: { [weak self] in self?.workspacePage ?? .remote },
                    set: { [weak self] in self?.workspacePage = $0 }
                ),
                showSettings: { [weak self] in self?.showSettings($0) },
                layout: layout,
                firstKeyToConfigure: Binding(
                    get: { [weak self] in self?.firstKeyToConfigure },
                    set: { [weak self] in self?.firstKeyToConfigure = $0 }
                )
            )
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.titleVisibility = .hidden
        workspaceTitlebar = WorkspaceTitlebar(window: window, windows: self, layout: layout)
        window.collectionBehavior.insert(.fullScreenNone)
        window.contentMinSize = layout.minimumSize
        configuration = window
        return window
    }

    func startSetupFromSettings() {
        if setupWindow == nil, !needsInitialSetup {
            SetupStartup.begin(in: .standard)
            SetupStartup.save(.remote, in: .standard)
            needsInitialSetup = true
            didDeferSetup = false
        }
        showSetup()
    }

    func showSetup() {
        if setupWindow == nil {
            showsSetupKeyboardFocus = false
            let window = titledWindow(
                L10n.tr("遥控器使用引导"),
                size: SetupGuide.windowSize,
                resizable: false,
                content: SetupGuide(
                    model: model, library: resourceLibrary,
                    stage: SetupStartup.stage(in: .standard),
                    showsKeyboardFocus: { [weak self] in self?.showsSetupKeyboardFocus ?? false },
                    saveStage: { SetupStartup.save($0, in: .standard) },
                    deferSetup: { [weak self] in self?.deferSetup() },
                    finish: { [weak self] in self?.finishSetup() },
                    restart: { [weak self] in self?.restartForSetup() }
                )
            )
            window.collectionBehavior.insert(.fullScreenNone)
            setupWindow = window
        }
        if NSApp.isHidden {
            NSApp.unhide(nil)
        }
        if setupWindow?.isMiniaturized == true {
            setupWindow?.deminiaturize(nil)
        }
        present(setupWindow)
    }

    private func updateSetupKeyboardFocus(for event: NSEvent) {
        switch event.type {
        case .keyDown:
            let shortcutModifiers: NSEvent.ModifierFlags = [.command, .control, .option]
            if !showsSetupKeyboardFocus, Int(event.keyCode) == kVK_Tab,
               event.modifierFlags.isDisjoint(with: shortcutModifiers) {
                showsSetupKeyboardFocus = true
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            if showsSetupKeyboardFocus {
                showsSetupKeyboardFocus = false
            }
        default:
            break
        }
    }

    private func deferSetup() {
        setupWindow?.close()
        didDeferSetup = needsInitialSetup
        showWorkspace()
    }

    private func restartForSetup() {
        guard !termination.inProgress, model.shortcutsNeedRestart else { return }
        restartRequested = true
        NSApp.terminate(nil)
    }

    private func scheduleSetupRelaunch() -> Bool {
        do {
            try AppRelaunch.schedule(
                after: ProcessInfo.processInfo.processIdentifier,
                bundleURL: Bundle.main.bundleURL,
                executableURL: Bundle.main.executableURL
            )
            SetupStartup.save(.permissions, in: .standard)
            return true
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = L10n.tr("无法重新启动无限遥控器")
            alert.informativeText = L10n.tr("请退出并重新打开无限遥控器，以启用快捷键。")
            if let setupWindow {
                alert.beginSheetModal(for: setupWindow)
            }
            return false
        }
    }

    private func finishSetup() {
        guard SetupReadiness(model: model).canFinish,
              let key = model.keys.first(where: { $0.id == model.diagnosticKeyID })
              ?? model.keys.first(where: { $0.id == model.slot }) ?? model.keys.first else { return }
        SetupStartup.finish(in: .standard)
        needsInitialSetup = false
        didDeferSetup = false
        setupWindow?.close()
        workspacePage = .remote
        model.selectSlot(key.id)
        firstKeyToConfigure = key.id
        showWorkspace()
    }

    func showSettings(_ pane: AppSettingsPane? = nil) {
        if let pane {
            settingsPane = pane
        }
        // AppKit-hosted workbench views are outside the SwiftUI scene environment.
        // Invoke the Settings scene's existing application menu command.
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let index = menu.items.firstIndex(where: {
                  $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command
              }) else { return }
        menu.performActionForItem(at: index)
    }

    func showButtonTest() {
        if buttonTestWindow == nil {
            buttonTestWindow = titledWindow(
                L10n.tr("测试按键"),
                size: NSSize(width: 540, height: 320),
                content: ButtonTestView(model: model, showPermissions: { [weak self] in
                    self?.showSettings(.permissions)
                }, showWorkspace: { [weak self] in
                    self?.showWorkspace()
                }, close: { [weak self] in self?.buttonTestWindow?.close() })
            )
        }
        model.setDiagnosing(true)
        present(buttonTestWindow)
    }
}

extension RemoteWindows {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === setupWindow, needsInitialSetup else { return true }
        // The red close button quits the first-run app so reopening can apply new grants.
        // The guide's own actions call close() directly and continue into the workbench.
        NSApp.terminate(nil)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === setupWindow {
            model.setDiagnosing(false, for: .setup)
            setupWindow = nil
        }
        if notification.object as? NSWindow === buttonTestWindow {
            model.setDiagnosing(false)
            buttonTestWindow = nil
        }
        if notification.object as? NSWindow === configuration, !termination.inProgress {
            model.cancelLearning()
            isWorkspaceVisible = false
            updateRemoteAttachment()
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        guard notification.object as? NSWindow === configuration else { return }
        updateWorkspaceVisibility()
        updateRemoteAttachment()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard notification.object as? NSWindow === configuration else { return }
        updateWorkspaceVisibility()
        updateRemoteAttachment()
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard let configuration, notification.object as? NSWindow === configuration,
              remote?.parent === configuration else { return }
        layoutRemote(nextTo: configuration)
    }

    func windowDidResize(_ notification: Notification) {
        guard let configuration, notification.object as? NSWindow === configuration else { return }
        workspaceTitlebar?.update(for: configuration.frame.width)
        if remote?.parent === configuration {
            layoutRemote(nextTo: configuration)
        }
    }

    private func titledWindow(
        _ title: String,
        size: NSSize,
        extraStyle: NSWindow.StyleMask = [],
        resizable: Bool = true,
        content: some View
    ) -> NSWindow {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if resizable {
            style.insert(.resizable)
        }
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: style.union(extraStyle),
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.delegate = self
        window.isReleasedWhenClosed = false
        if extraStyle.contains(.fullSizeContentView) {
            window.contentView = WorkspaceHostingView(rootView: content)
        } else {
            window.contentViewController = NSHostingController(rootView: content)
        }
        window.setContentSize(size)
        window.center()
        return window
    }

    private func present(_ window: NSWindow?) {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
