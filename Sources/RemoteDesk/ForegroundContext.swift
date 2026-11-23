import AppKit
import ApplicationServices

@MainActor
struct ForegroundContext {
    let bundleID: String
    let pid: pid_t
    var window: AXUIElement?

    var textFocus = TextInputFocus.Result()
    var videoPage: BuiltinAppMapping.Page?
    var pageAddress: String?
    var nativePlayback = false

    func sameRoute(as other: Self?) -> Bool {
        guard matches(other), let other,
              nativePlayback == other.nativePlayback, textFocus.kind == other.textFocus.kind else { return false }
        if pageAddress != other.pageAddress {
            // A cold Youku homepage may first expose a window title, then its URL.
            guard bundleID == BuiltinAppMapping.youkuBundleID, let page = videoPage, page.browsesContent,
                  let next = other.videoPage, next.host == page.host, next.path == page.path,
                  let before = pageAddress, let after = other.pageAddress,
                  page.matchesWindowTitle(before), URL(string: after).map(page.matches) == true else { return false }
        }
        switch (textFocus.element, other.textFocus.element) {
        case let (lhs?, rhs?): return CFEqual(lhs, rhs)
        case (nil, nil): return true
        default: return false
        }
    }

    static func currentWindow() -> Self? {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.15)
        let window: AXUIElement?
        if AXIsProcessTrusted() {
            let browsesYouku = id == BuiltinAppMapping.youkuBundleID && BuiltinAppMapping.isEnabled(for: id)
            window = Accessibility.element(element, kAXFocusedWindowAttribute)
                ?? (id == "com.apple.finder" || id == QQMusicNavigation.bundleID || browsesYouku
                    ? Accessibility.element(element, kAXMainWindowAttribute) : nil)
                ?? (browsesYouku ? soleYoukuHomeWindow(in: element) : nil)
        } else {
            window = nil
        }
        return Self(bundleID: id, pid: app.processIdentifier, window: window)
    }

    static func current() -> Self? {
        guard var context = currentWindow() else { return nil }
        let id = context.bundleID
        let element = AXUIElementCreateApplication(context.pid)
        AXUIElementSetMessagingTimeout(element, 0.1)
        guard AXIsProcessTrusted() else { return context }
        context.textFocus = TextInputFocus.inspect(element)
        if context.textFocus.kind == .other, let window = context.window {
            if let mapping = BuiltinAppMapping.all.first(where: { $0.target.bundleID == id }), !mapping.pages.isEmpty {
                let content = VideoNavigation.pageContent(in: context, among: mapping.pages)
                context.videoPage = content?.page
                context.pageAddress = content?.address
            } else if NativePlayer.bundleIDs.contains(id) {
                context.nativePlayback = NativePlayer.hasPlaybackSurface(in: window, bundleID: id)
            }
        }
        return context
    }

    private static func soleYoukuHomeWindow(in app: AXUIElement) -> AXUIElement? {
        let windows = (Accessibility.value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter {
            Accessibility.value($0, kAXMinimizedAttribute) as? Bool != true
        }
        guard windows.count == 1, let window = windows.first,
              let title = Accessibility.string(window, kAXTitleAttribute),
              let mapping = BuiltinAppMapping.all
                  .first(where: { $0.target.bundleID == BuiltinAppMapping.youkuBundleID }),
              mapping.pages.contains(where: { $0.matchesWindowTitle(title) }) else { return nil }
        return window
    }

    func matches(_ other: Self?) -> Bool {
        guard let other, pid == other.pid, bundleID == other.bundleID else { return false }
        switch (window, other.window) {
        case let (lhs?, rhs?): return CFEqual(lhs, rhs)
        case (nil, nil): return true
        default: return false
        }
    }
}

/// The runtime also rechecks the current window before delivering deferred input.
@MainActor
final class ForegroundObserver {
    private var activation: NSObjectProtocol?
    private var preparedPID: pid_t?
    private var windowObserver: AXObserver?
    private let changed: @MainActor () -> Void

    init(changed: @escaping @MainActor () -> Void) {
        self.changed = changed
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applicationChanged() }
        }
        observeWindow()
    }

    func observeWindow() {
        if let windowObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(windowObserver), .commonModes)
        }
        windowObserver = nil
        guard AXIsProcessTrusted(), let current = NSWorkspace.shared.frontmostApplication else { return }
        // Youku's Electron client has crashed while publishing AX notifications
        // during playback window transitions. Resolve its window on key input.
        guard current.bundleIdentifier != BuiltinAppMapping.youkuBundleID else { return }
        if preparedPID != current.processIdentifier {
            preparedPID = current.processIdentifier
            TextInputFocus.prepare(in: AXUIElementCreateApplication(current.processIdentifier))
        }
        var observer: AXObserver?
        let result = AXObserverCreate(current.processIdentifier, { _, _, _, pointer in
            guard let pointer else { return }
            let owner = Unmanaged<ForegroundObserver>.fromOpaque(pointer).takeUnretainedValue()
            MainActor.assumeIsolated { owner.changed() }
        }, &observer)
        guard result == .success, let observer,
              AXObserverAddNotification(
                  observer,
                  AXUIElementCreateApplication(current.processIdentifier),
                  kAXFocusedWindowChangedNotification as CFString,
                  Unmanaged.passUnretained(self).toOpaque()
              ) == .success else { return }
        windowObserver = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private func applicationChanged() {
        changed()
        observeWindow()
    }

    func stop() {
        if let activation {
            NSWorkspace.shared.notificationCenter.removeObserver(activation)
        }
        activation = nil
        if let windowObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(windowObserver), .commonModes)
        }
        windowObserver = nil
    }
}
