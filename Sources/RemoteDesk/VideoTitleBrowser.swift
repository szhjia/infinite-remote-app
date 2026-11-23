import AppKit
import ApplicationServices
import RemoteCore

@MainActor
final class VideoTitleBrowser {
    private struct Card {
        let element: AXUIElement
        let frame: CGRect
        let url: URL?
        let name: String
    }

    private var selected: Card?
    private var owner: ForegroundContext?
    private var outline: NSPanel?
    private var inputMonitor: Any?

    func isActive(in context: ForegroundContext?) -> Bool {
        owner?.sameRoute(as: context) == true
    }

    func reset() {
        selected = nil
        owner = nil
        outline?.orderOut(nil)
        if let inputMonitor {
            NSEvent.removeMonitor(inputMonitor)
        }
        inputMonitor = nil
    }

    func run(
        _ command: VideoNavigationCommand,
        page: BuiltinAppMapping.Page,
        webArea: AXUIElement,
        context: ForegroundContext,
        current: () -> ForegroundContext?
    ) async throws {
        if owner?.sameRoute(as: context) != true {
            reset()
        }
        guard let window = context.window, let windowFrame = Accessibility.frame(window),
              let webFrame = Accessibility.frame(webArea) else {
            reset()
            throw VideoNavigation.Failure.noTitle
        }
        let viewport = windowFrame.intersection(webFrame)
        var cards = visibleTitles(page: page, webArea: webArea, viewport: viewport)
        if cards.isEmpty, command != .openTitle {
            for _ in 0 ..< 2 {
                guard context.sameRoute(as: current()) else {
                    reset()
                    throw AgentRunner.Failure.focusChanged
                }
                guard scrollContentDown(in: viewport) else { break }
                try await Task.sleep(for: .milliseconds(260))
                cards = visibleTitles(page: page, webArea: webArea, viewport: viewport)
                if !cards.isEmpty {
                    break
                }
            }
        }
        guard context.sameRoute(as: current()) else {
            reset()
            throw AgentRunner.Failure.focusChanged
        }
        try updateSelection(for: command, among: cards, in: webArea, context: context)
    }

    private func updateSelection(
        for command: VideoNavigationCommand,
        among cards: [Card],
        in webArea: AXUIElement,
        context: ForegroundContext
    ) throws {
        // Track the selection by name first: carousel rotation replaces the AX elements
        // of an unchanged card, so element identity alone loses the selection.
        let active = selected.flatMap { selection in
            cards.firstIndex { $0.name == selection.name && $0.url == selection.url }
                ?? cards.firstIndex { CFEqual($0.element, selection.element) }
        }
        if command == .openTitle {
            guard let active else {
                reset()
                throw VideoNavigation.Failure.noTitle
            }
            let element = cards[active].element
            reset()
            guard VideoNavigation.activate(element, in: webArea) else { throw VideoNavigation.Failure.cannotOpenTitle }
            return
        }
        guard !cards.isEmpty else {
            reset()
            throw VideoNavigation.Failure.noTitle
        }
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
        if let include = page.videoLinkNamePattern {
            return semanticVisibleTitles(
                include: include,
                exclude: page.videoLinkExcludePattern,
                webArea: webArea,
                viewport: viewport
            )
        }
        return linkedTitles(page: page, webArea: webArea, viewport: viewport)
    }

    /// Discovers cards through the semantic names Chromium already exposes
    /// ("独播 剧・30集全 嫁金钗", "广告 …"), ignoring DOM shape and URL shape.
    private func semanticVisibleTitles(
        include: String,
        exclude: String?,
        webArea: AXUIElement,
        viewport: CGRect
    ) -> [Card] {
        var pending = Array(Accessibility.children(webArea).prefix(100).reversed())
        var cards: [Card] = []
        var seen: Set<String> = []
        for _ in 0 ..< 420 {
            guard let element = pending.popLast() else { break }
            let role = Accessibility.string(element, kAXRoleAttribute)
            if role == "AXLink" {
                let name = VideoNavigation.label(of: element)
                guard !name.isEmpty,
                      CardCatalog.isCard(name: name, include: include, exclude: exclude),
                      let frame = Accessibility.frame(element),
                      viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
                let visible = frame.intersection(viewport)
                guard visible.width >= 24, visible.height >= 16 else { continue }
                let url = VideoNavigation.url(of: element)
                guard seen.insert(CardCatalog.dedupKey(name: name, url: url)).inserted else { continue }
                cards.append(Card(element: element, frame: visible, url: url, name: name))
                continue
            }
            guard role != kAXStaticTextRole, role != kAXImageRole, role != "AXHeading" else { continue }
            pending.append(contentsOf: Accessibility.children(element).prefix(100).reversed())
        }
        return cards
    }

    private func linkedTitles(page: BuiltinAppMapping.Page, webArea: AXUIElement, viewport: CGRect)
        -> [Card] {
        var pending = Accessibility.children(webArea).prefix(100).reversed().map {
            (element: $0, inVideoList: page.videoLinkHost != "v.youku.com")
        }
        var cards: [Card] = []
        for _ in 0 ..< 420 {
            guard let (element, inVideoList) = pending.popLast() else { break }
            let role = Accessibility.string(element, kAXRoleAttribute)
            if inVideoList, role == "AXLink", let url = VideoNavigation.url(of: element), page.isVideoLink(url),
               let frame = Accessibility.frame(element), viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                let visible = frame.intersection(viewport)
                if visible.width >= 24, visible.height >= 16,
                   !cards.contains(where: { $0.frame == visible || $0.url == url }) {
                    cards.append(Card(
                        element: element,
                        frame: visible,
                        url: url,
                        name: Accessibility.string(element, kAXDescriptionAttribute) ?? ""
                    ))
                }
                continue
            }
            guard role != kAXStaticTextRole, role != kAXImageRole, role != "AXLink",
                  role != "AXHeading" else { continue }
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
              let event = CGEvent(
                  scrollWheelEvent2Source: nil,
                  units: .pixel,
                  wheelCount: 1,
                  wheel1: -Int32(min(viewport.height * 0.65, 800)),
                  wheel2: 0,
                  wheel3: 0
              ) else { return false }
        event.location = CGPoint(x: viewport.midX, y: viewport.midY)
        AgentRunner.postRemoteEvent(event, pid: nil)
        return true
    }

    private func showOutline(around frame: CGRect) {
        guard let primary = NSScreen.screens.first else { return }
        let panel = outline ?? NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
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
        panel.setFrame(CGRect(
            x: frame.minX,
            y: primary.frame.maxY - frame.maxY,
            width: frame.width,
            height: frame.height
        ), display: true)
        panel.orderFrontRegardless()
    }
}
