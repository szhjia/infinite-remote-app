import AppKit
import ApplicationServices
import Carbon
import Foundation
import RemoteCore

@MainActor
enum VideoNavigation {
    private static let titleBrowser = VideoTitleBrowser()

    struct PageContent {
        let page: BuiltinAppMapping.Page
        let webArea: AXUIElement?
        let address: String
    }

    static func resetBrowse(unlessIn context: ForegroundContext? = nil) {
        if !titleBrowser.isActive(in: context) {
            titleBrowser.reset()
        }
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

    static func pageContent(in context: ForegroundContext?, among pages: [BuiltinAppMapping.Page]) -> PageContent? {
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
                    if let page = pages.first(where: { $0.matches(url) }) {
                        return PageContent(page: page, webArea: element, address: url.absoluteString)
                    }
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
        return PageContent(page: page, webArea: nil, address: title)
    }

    static func run(
        _ command: VideoNavigationCommand,
        in context: ForegroundContext,
        current: () -> ForegroundContext?
    ) async throws {
        guard context.sameRoute(as: current()),
              let mapping = BuiltinAppMapping.all.first(where: { $0.target.bundleID == context.bundleID }),
              let content = pageContent(in: context, among: mapping.pages),
              content.page.actions.values.contains(.videoNavigation(command)) else {
            throw AgentRunner.Failure.focusChanged
        }
        switch command {
        case .openTitle, .nextTitle, .previousTitle:
            guard content.page.browsesContent else { throw Failure.noTitle }
            let webArea = try await titleWebArea(
                for: command,
                content: content,
                pages: mapping.pages,
                context: context,
                current: current
            )
            try await titleBrowser.run(
                command,
                page: content.page,
                webArea: webArea,
                context: context,
                current: current
            )
        case .nextEpisode, .previousEpisode:
            try switchEpisode(offset: command == .nextEpisode ? 1 : -1, content: content, in: context, current: current)
        case .fullScreen:
            try toggleFullScreen(in: context)
        }
    }

    private static func titleWebArea(
        for command: VideoNavigationCommand,
        content: PageContent,
        pages: [BuiltinAppMapping.Page],
        context: ForegroundContext,
        current: () -> ForegroundContext?
    ) async throws -> AXUIElement {
        if let webArea = content.webArea {
            return webArea
        }
        guard context.bundleID == BuiltinAppMapping.youkuBundleID, command != .openTitle else { throw Failure.noTitle }
        // A cold homepage may need one key before exposing its web view.
        try AgentRunner.post(keyCode: UInt16(kVK_Tab), flags: [], pid: context.pid)
        for _ in 0 ..< 5 {
            try await Task.sleep(for: .milliseconds(60))
            guard context.sameRoute(as: current()) else { throw AgentRunner.Failure.focusChanged }
            if let webArea = pageContent(in: context, among: pages)?.webArea {
                return webArea
            }
        }
        throw Failure.noTitle
    }

    private static func switchEpisode(
        offset: Int,
        content: PageContent,
        in context: ForegroundContext,
        current: () -> ForegroundContext?
    ) throws {
        guard let webArea = content.webArea else { throw Failure.noEpisode }
        if let pattern = content.page.episodeLinkNamePattern {
            try switchEpisode(byName: pattern, offset: offset, in: context, webArea: webArea, current: current)
            return
        }
        guard let episode = adjacentEpisode(in: webArea, offset: offset) else {
            guard offset > 0 else { throw Failure.noEpisode }
            try AgentRunner.post(keyCode: UInt16(kVK_RightArrow), flags: .maskAlternate, pid: context.pid)
            return
        }
        guard context.sameRoute(as: current()), activate(episode, in: webArea) else { throw Failure.noEpisode }
    }

    private static func toggleFullScreen(in context: ForegroundContext) throws {
        guard let window = context.window else { throw Failure.noFullScreen }
        if Accessibility.value(window, "AXFullScreen") as? Bool == true {
            let result = AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
            if result != .success {
                try AgentRunner.post(keyCode: UInt16(kVK_Escape), flags: [], pid: context.pid)
            }
        } else if let button = Accessibility.element(window, "AXFullScreenButton"), Accessibility.press(button) {
            return
        } else if AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanTrue) != .success {
            throw Failure.noFullScreen
        }
    }

    /// Youku exposes its episode list as links named "剧名 第N集" (with VIP/限免 badges),
    /// and the active episode only in the window title. Switching means activating the
    /// link with the adjacent number, which survives layout churn that breaks the
    /// legacy 选集-panel text parsing below.
    private static func switchEpisode(
        byName pattern: String,
        offset: Int,
        in context: ForegroundContext,
        webArea: AXUIElement,
        current: () -> ForegroundContext?
    ) throws {
        guard let window = context.window,
              let title = Accessibility.string(window, kAXTitleAttribute),
              let active = EpisodePicker.episodeNumber(in: title, pattern: pattern) else { throw Failure.noEpisode }
        let target = active + offset
        guard target > 0 else { throw Failure.noEpisode }
        var pending = Array(Accessibility.children(webArea).prefix(80).reversed())
        var seen: Set<Int> = []
        var targetElement: AXUIElement?
        for _ in 0 ..< 420 {
            guard let element = pending.popLast() else { break }
            let role = Accessibility.string(element, kAXRoleAttribute)
            if role == "AXLink" {
                let name = label(of: element)
                if let number = EpisodePicker.episodeNumber(in: name, pattern: pattern),
                   seen.insert(number).inserted, number == target {
                    targetElement = element
                    break
                }
                continue
            }
            guard role != kAXStaticTextRole, role != kAXImageRole, role != "AXHeading" else { continue }
            pending.append(contentsOf: Accessibility.children(element).prefix(80).reversed())
        }
        guard let targetElement, context.sameRoute(as: current()),
              activate(targetElement, in: webArea) else { throw Failure.noEpisode }
    }

    private static func adjacentEpisode(in webArea: AXUIElement, offset: Int) -> AXUIElement? {
        let episodePattern = /第\s*([0-9]{1,4})\s*集/
        var pending = Array(Accessibility.children(webArea).prefix(80).reversed())
        var active: Int?
        var foundPanel = false
        var numbers: [Int: AXUIElement] = [:]
        for _ in 0 ..< 180 {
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
                if let max = numbers.keys.max(), number != max + 1 {
                    break
                }
                numbers[number] = element
            } else if foundPanel, !numbers.isEmpty {
                break
            }
        }
        guard let active, numbers[active] != nil else { return nil }
        return numbers[active + offset]
    }

    static func label(of element: AXUIElement) -> String {
        (Accessibility.string(element, kAXValueAttribute)
            ?? Accessibility.string(element, kAXTitleAttribute)
            ?? Accessibility.string(element, kAXDescriptionAttribute) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func activate(_ target: AXUIElement, in webArea: AXUIElement) -> Bool {
        let result = AXUIElementPerformAction(target, kAXPressAction as CFString)
        if result == .success {
            return true
        }
        // A timed-out press may already have opened the video.
        guard result == .actionUnsupported || result == .notImplemented,
              let frame = Accessibility.frame(target), let viewport = Accessibility.frame(webArea),
              viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return false }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
            == .success else { return false }
        for _ in 0 ..< 6 {
            guard let element = hit else { return false }
            if CFEqual(element, target) {
                guard let mouseDown = CGEvent(
                          mouseEventSource: nil,
                          mouseType: .leftMouseDown,
                          mouseCursorPosition: point,
                          mouseButton: .left
                      ),
                      let mouseUp = CGEvent(
                          mouseEventSource: nil,
                          mouseType: .leftMouseUp,
                          mouseCursorPosition: point,
                          mouseButton: .left
                      ) else { return false }
                AgentRunner.postRemoteEvent(mouseDown, pid: nil)
                AgentRunner.postRemoteEvent(mouseUp, pid: nil)
                return true
            }
            hit = Accessibility.element(element, kAXParentAttribute)
        }
        return false
    }

    static func url(of element: AXUIElement) -> URL? {
        let value = Accessibility.value(element, kAXURLAttribute)
        return (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
    }
}
