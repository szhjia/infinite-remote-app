import AppKit
import ApplicationServices
import Carbon
import Foundation
import RemoteCore

@MainActor
enum VideoNavigation {
    private static let youkuBrowse = YoukuBrowse()

    static func resetBrowse(unlessIn context: ForegroundContext? = nil) {
        if !youkuBrowse.isActive(in: context) { youkuBrowse.reset() }
    }

    enum Failure: LocalizedError {
        case noTitle, cannotOpenTitle, noFullScreen, noEpisode

        var errorDescription: String? {
            switch self {
            case .noTitle: L10n.tr("当前没有可打开的视频。")
            case .cannotOpenTitle: L10n.tr("无法打开选中的视频。")
            case .noFullScreen: L10n.tr("当前窗口没有可用的全屏操作。")
            case .noEpisode: L10n.tr("当前选集列表没有可操作的相邻剧集。")
            }
        }
    }

    static func page(in context: ForegroundContext?, among pages: [BuiltinAppMapping.Page]) -> BuiltinAppMapping.Page? {
        pageContent(in: context, among: pages)?.page
    }

    private static func pageContent(in context: ForegroundContext?, among pages: [BuiltinAppMapping.Page])
        -> (page: BuiltinAppMapping.Page, webArea: AXUIElement?)? {
        guard !pages.isEmpty, let window = context?.window else { return nil }
        var queue = [window]
        var index = 0
        var hasWebAddress = false
        while index < min(queue.count, 28) {
            let element = queue[index]
            index += 1
            if Accessibility.string(element, kAXRoleAttribute) == "AXWebArea" {
                if let url = url(of: element), url.absoluteString != "about:blank" {
                    hasWebAddress = true
                    if let page = pages.first(where: { $0.matches(url) }) { return (page, element) }
                }
                // Nested frame URLs must not select a window's mapping.
                continue
            }
            queue.append(contentsOf: Accessibility.children(element).prefix(12))
        }
        // Youku's main window sometimes exposes only its title until keyboard
        // focus enters the web view. Never replace a known, unmatched URL.
        guard !hasWebAddress, let title = Accessibility.string(window, kAXTitleAttribute),
              let page = pages.first(where: { $0.matchesWindowTitle(title) }) else { return nil }
        return (page, nil)
    }

    static func run(_ command: VideoNavigationCommand, in context: ForegroundContext,
                    current: () -> ForegroundContext?) async throws {
        guard context.matches(current()),
              let mapping = BuiltinAppMapping.all.first(where: { $0.target.bundleID == context.bundleID }),
              let content = pageContent(in: context, among: mapping.pages),
              content.page.actions.values.contains(.videoNavigation(command)) else { throw AgentRunner.Failure.focusChanged }
        let page = content.page
        if context.bundleID == BuiltinAppMapping.youkuBundleID, page.videoLinkHost != nil {
            switch command {
            case .nextTitle, .previousTitle, .openTitle:
                var webArea = content.webArea
                if webArea == nil, command != .openTitle {
                    // A cold homepage may need one key before exposing its web view.
                    try AgentRunner.post(keyCode: UInt16(kVK_Tab), flags: [], pid: context.pid)
                    for _ in 0..<5 {
                        try await Task.sleep(for: .milliseconds(60))
                        guard context.matches(current()) else { throw AgentRunner.Failure.focusChanged }
                        webArea = pageContent(in: context, among: mapping.pages)?.webArea
                        if webArea != nil { break }
                    }
                }
                guard let webArea else { throw Failure.noTitle }
                try await youkuBrowse.run(command, page: page, webArea: webArea, context: context, current: current)
                return
            default: break
            }
        }
        switch command {
        case .nextEpisode, .previousEpisode:
            let offset = command == .nextEpisode ? 1 : -1
            guard let webArea = content.webArea else { throw Failure.noEpisode }
            guard let episode = adjacentEpisode(in: webArea, offset: offset) else {
                if command == .nextEpisode {
                    try AgentRunner.post(keyCode: UInt16(kVK_RightArrow), flags: .maskAlternate, pid: context.pid)
                    return
                }
                throw Failure.noEpisode
            }
            guard context.matches(current()),
                  activate(episode, in: webArea) else { throw Failure.noEpisode }
        case .fullScreen:
            guard let window = context.window else { throw Failure.noFullScreen }
            if Accessibility.value(window, "AXFullScreen") as? Bool == true {
                let result = AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
                if result != .success { try AgentRunner.post(keyCode: UInt16(kVK_Escape), flags: [], pid: context.pid) }
            } else if let button = Accessibility.element(window, "AXFullScreenButton"),
                      Accessibility.press(button) {
                return
            } else if AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanTrue) != .success {
                throw Failure.noFullScreen
            }
        case .openTitle:
            let app = AXUIElementCreateApplication(context.pid)
            AXUIElementSetMessagingTimeout(app, 0.15)
            guard focusedTitle(in: app, page: page) != nil else { throw Failure.noTitle }
            try AgentRunner.post(keyCode: UInt16(kVK_Return), flags: [], pid: context.pid)
        case .nextTitle, .previousTitle:
            let app = AXUIElementCreateApplication(context.pid)
            AXUIElementSetMessagingTimeout(app, 0.15)
            let previous = focusedTitle(in: app, page: page)
            let flags: CGEventFlags = command == .previousTitle ? .maskShift : []
            for _ in 0..<16 {
                guard context.matches(current()) else { throw AgentRunner.Failure.focusChanged }
                try AgentRunner.post(keyCode: UInt16(kVK_Tab), flags: flags, pid: context.pid)
                try await Task.sleep(for: .milliseconds(40))
                guard let next = focusedTitle(in: app, page: page) else { continue }
                if let previous, CFEqual(previous, next) { continue }
                return
            }
            throw Failure.noTitle
        }
    }

    private static func adjacentEpisode(in webArea: AXUIElement, offset: Int) -> AXUIElement? {
        let episodePattern = /第\s*([0-9]{1,4})\s*集/
        var pending = Array(Accessibility.children(webArea).prefix(80).reversed())
        var active: Int?
        var foundPanel = false
        var numbers: [Int: AXUIElement] = [:]
        for _ in 0..<180 {
            guard let element = pending.popLast() else { break }
            let role = Accessibility.string(element, kAXRoleAttribute)
            if role != kAXStaticTextRole {
                pending.append(contentsOf: Accessibility.children(element).prefix(80).reversed())
                continue
            }
            let text = label(of: element)
            if active == nil, let match = text.firstMatch(of: episodePattern) {
                active = Int(match.1)
            }
            if text == "选集" {
                foundPanel = true
            } else if foundPanel, let number = Int(text) {
                if let max = numbers.keys.max(), number != max + 1 { break }
                numbers[number] = element
            } else if foundPanel, !numbers.isEmpty {
                break
            }
        }
        guard let active, numbers[active] != nil else { return nil }
        return numbers[active + offset]
    }

    private static func label(of element: AXUIElement) -> String {
        (Accessibility.string(element, kAXValueAttribute)
            ?? Accessibility.string(element, kAXTitleAttribute)
            ?? Accessibility.string(element, kAXDescriptionAttribute) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func activate(_ target: AXUIElement, in webArea: AXUIElement) -> Bool {
        if Accessibility.canPress(target), Accessibility.press(target) { return true }
        guard let frame = Accessibility.frame(target), let viewport = Accessibility.frame(webArea),
              viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return false }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
                == .success else { return false }
        for _ in 0..<6 {
            guard let element = hit else { return false }
            if CFEqual(element, target) {
                guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                         mouseCursorPosition: point, mouseButton: .left),
                      let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp,
                                       mouseCursorPosition: point, mouseButton: .left) else { return false }
                AgentRunner.postRemoteEvent(down, pid: nil)
                AgentRunner.postRemoteEvent(up, pid: nil)
                return true
            }
            hit = Accessibility.element(element, kAXParentAttribute)
        }
        return false
    }

    private static func url(of element: AXUIElement) -> URL? {
        let value = Accessibility.value(element, kAXURLAttribute)
        return (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
    }

    private static func focusedTitle(in app: AXUIElement, page: BuiltinAppMapping.Page) -> AXUIElement? {
        guard let focused = Accessibility.element(app, kAXFocusedUIElementAttribute),
              Accessibility.string(focused, kAXRoleAttribute) == "AXLink",
              let url = url(of: focused), page.isVideoLink(url) else { return nil }
        return focused
    }

    @MainActor
    private final class YoukuBrowse {
        private struct Card {
            let element: AXUIElement
            let frame: CGRect
            let url: URL
            let title: String?
        }

        private var selected: Card?
        private var owner: ForegroundContext?
        private var outline: NSPanel?
        private var inputMonitor: Any?

        func isActive(in context: ForegroundContext?) -> Bool {
            owner?.matches(context) == true
        }

        func reset() {
            selected = nil
            owner = nil
            outline?.orderOut(nil)
            if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
            inputMonitor = nil
        }

        func run(_ command: VideoNavigationCommand, page: BuiltinAppMapping.Page, webArea: AXUIElement,
                 context: ForegroundContext, current: () -> ForegroundContext?) async throws {
            if owner?.matches(context) != true { reset() }
            guard let window = context.window, let windowFrame = Accessibility.frame(window),
                  let webFrame = Accessibility.frame(webArea) else { reset(); throw Failure.noTitle }
            let viewport = windowFrame.intersection(webFrame)
            var cards = visibleTitles(page: page, webArea: webArea, viewport: viewport)
            if cards.isEmpty, command != .openTitle {
                for _ in 0..<2 {
                    guard context.matches(current()) else { reset(); throw AgentRunner.Failure.focusChanged }
                    guard scrollContentDown(in: viewport) else { break }
                    try await Task.sleep(for: .milliseconds(260))
                    cards = visibleTitles(page: page, webArea: webArea, viewport: viewport)
                    if !cards.isEmpty { break }
                }
            }
            guard context.matches(current()) else { reset(); throw AgentRunner.Failure.focusChanged }
            let active = selected.flatMap { selection in
                cards.firstIndex { CFEqual($0.element, selection.element) }
                    ?? cards.firstIndex { card in
                        selection.title != nil && card.title == selection.title && card.url == selection.url
                    }
            }
            if command == .openTitle {
                guard let active else { reset(); throw Failure.noTitle }
                let element = cards[active].element
                reset()
                guard Accessibility.press(element) || VideoNavigation.activate(element, in: webArea)
                else { throw Failure.cannotOpenTitle }
                return
            }
            guard !cards.isEmpty else { reset(); throw Failure.noTitle }
            let forward = command == .nextTitle
            let index = active.map { ($0 + (forward ? 1 : cards.count - 1)) % cards.count }
                ?? (forward ? 0 : cards.count - 1)
            let card = cards[index]
            selected = card
            owner = context
            showOutline(around: card.frame)
            if inputMonitor == nil {
                inputMonitor = NSEvent.addGlobalMonitorForEvents(
                    matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
                ) { [weak self] event in
                    guard !AgentRunner.isRemoteEvent(event.cgEvent) else { return }
                    self?.reset()
                }
            }
        }

        private func visibleTitles(page: BuiltinAppMapping.Page, webArea: AXUIElement, viewport: CGRect)
            -> [Card] {
            var pending = Accessibility.children(webArea).prefix(100).reversed().map {
                (element: $0, inVideoList: false)
            }
            var cards: [Card] = []
            for _ in 0..<420 {
                guard let (element, inVideoList) = pending.popLast() else { break }
                let role = Accessibility.string(element, kAXRoleAttribute)
                if inVideoList, role == "AXLink", let url = VideoNavigation.url(of: element), page.isVideoLink(url),
                   let frame = Accessibility.frame(element), viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                    let visible = frame.intersection(viewport)
                    if visible.width >= 24, visible.height >= 16,
                       !cards.contains(where: { $0.frame == visible }) {
                        cards.append(Card(element: element, frame: visible, url: url,
                                          title: Accessibility.string(element, kAXDescriptionAttribute)))
                    }
                    continue
                }
                guard role != kAXStaticTextRole, role != kAXImageRole, role != "AXLink", role != "AXHeading" else { continue }
                // Youku's carousel also links to videos. Its cards sit outside the
                // titled lists, whose heading and card container are siblings.
                var afterHeading = inVideoList
                let children = Accessibility.children(element).prefix(100).compactMap { child in
                    if Accessibility.string(child, kAXRoleAttribute) == "AXHeading" {
                        afterHeading = true
                        return nil as (element: AXUIElement, inVideoList: Bool)?
                    }
                    return (element: child, inVideoList: afterHeading)
                }
                pending.append(contentsOf: children.reversed())
            }
            return cards
        }

        private func scrollContentDown(in viewport: CGRect) -> Bool {
            guard !viewport.isEmpty, viewport.height.isFinite,
                  let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: -Int32(min(viewport.height * 0.65, 800)), wheel2: 0, wheel3: 0)
            else { return false }
            event.location = CGPoint(x: viewport.midX, y: viewport.midY)
            AgentRunner.postRemoteEvent(event, pid: nil)
            return true
        }

        private func showOutline(around frame: CGRect) {
            guard let primary = NSScreen.screens.first else { return }
            let panel = outline ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                           backing: .buffered, defer: true)
            if outline == nil {
                panel.isReleasedWhenClosed = false
                panel.hidesOnDeactivate = false
                panel.ignoresMouseEvents = true
                panel.isExcludedFromWindowsMenu = true
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.level = .floating
                panel.hasShadow = false
                panel.setAccessibilityElement(false)
                panel.contentView?.wantsLayer = true
                panel.contentView?.layer?.borderColor = NSColor.systemBlue.cgColor
                panel.contentView?.layer?.borderWidth = 4
                panel.contentView?.layer?.cornerRadius = 6
                outline = panel
            }
            panel.setFrame(CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY,
                                  width: frame.width, height: frame.height), display: true)
            panel.orderFrontRegardless()
        }
    }
}
