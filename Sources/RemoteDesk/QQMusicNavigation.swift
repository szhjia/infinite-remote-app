import AppKit
import ApplicationServices
import Carbon
import RemoteCore

@MainActor
final class QQMusicNavigation {
    static let bundleID = "com.tencent.QQMusicMac"

    enum Area: Equatable {
        case sidebar, tracks
    }

    enum Failure: LocalizedError {
        case unavailable, noTracks, noSelection

        var errorDescription: String? {
            switch self {
            case .unavailable: L10n.tr("未能定位 QQ 音乐的歌单入口。")
            case .noTracks: L10n.tr("当前歌单没有可浏览的曲目。")
            case .noSelection: L10n.tr("无法定位选中的 QQ 音乐曲目。")
            }
        }
    }

    struct Access {
        var focus: @MainActor (Area, ForegroundContext) throws -> Bool
        var move: @MainActor (Bool, ForegroundContext) throws -> Void
        var playSelection: @MainActor (ForegroundContext) throws -> Void
        var escape: @MainActor (ForegroundContext) throws -> Void
        var selectionFrame: (@MainActor (Area, ForegroundContext) -> CGRect?)?

        static let system = Self(
            focus: QQMusicWindow.focus,
            move: { upward, context in
                try AgentRunner.post(
                    keyCode: UInt16(upward ? kVK_UpArrow : kVK_DownArrow),
                    flags: [],
                    pid: context.pid
                )
            },
            playSelection: QQMusicWindow.playSelection,
            escape: { try AgentRunner.post(AgentProfile.stop, pid: $0.pid) },
            selectionFrame: QQMusicWindow.selectionFrame
        )
    }

    private let access: Access
    private let monitorsUserInput: Bool
    private var owner: ForegroundContext?
    private var area: Area?
    private var canReturnToTracks = false
    private var inputMonitor: Any?
    private var highlight: NSPanel?
    private var highlightTask: Task<Void, Never>?

    init(access: Access = .system, monitorsUserInput: Bool = true) {
        self.access = access
        self.monitorsUserInput = monitorsUserInput
    }

    var hasSession: Bool {
        owner != nil
    }

    func area(in context: ForegroundContext?) -> Area? {
        owner?.matches(context) == true ? area : nil
    }

    func reset() {
        owner = nil
        area = nil
        canReturnToTracks = false
        stopHighlight()
        if let inputMonitor {
            NSEvent.removeMonitor(inputMonitor)
        }
        inputMonitor = nil
    }

    func run(_ command: QQMusicCommand, in context: ForegroundContext) throws {
        guard context.bundleID == Self.bundleID else { return }
        if owner?.matches(context) != true {
            reset()
        }
        let previousArea = area
        defer {
            if previousArea != area {
                stopHighlight()
            }
            refreshHighlight(in: context)
        }
        try navigate(command, in: context)
    }

    private func navigate(_ command: QQMusicCommand, in context: ForegroundContext) throws {
        switch command {
        case .menu:
            if area != nil {
                reset()
            } else {
                try enterSidebar(in: context)
            }
        case .up, .down:
            try moveSelection(upward: command == .up, in: context)
        case .sidebar:
            if area == .tracks {
                try enterSidebar(in: context)
            }
        case .tracks:
            if area == .sidebar {
                try enterTracks(in: context)
            }
        case .playSelection:
            try playSelection(in: context)
        case .back:
            try goBack(in: context)
        }
    }

    private func moveSelection(upward: Bool, in context: ForegroundContext) throws {
        if area != nil {
            try access.move(upward, context)
        } else if try !enter(.tracks, in: context) {
            try enterSidebar(in: context)
        }
    }

    private func playSelection(in context: ForegroundContext) throws {
        if area == .sidebar {
            try enterTracks(in: context)
        } else if area == .tracks {
            stopHighlight()
            try access.playSelection(context)
            area = nil
            canReturnToTracks = true
        }
    }

    private func goBack(in context: ForegroundContext) throws {
        switch area {
        case .tracks: try enterSidebar(in: context)
        case .sidebar: reset()
        case nil where canReturnToTracks: try enterTracks(in: context)
        case nil: try access.escape(context)
        }
    }

    private func enter(_ destination: Area, in context: ForegroundContext) throws -> Bool {
        guard try access.focus(destination, context) else { return false }
        owner = context
        area = destination
        if monitorsUserInput, inputMonitor == nil {
            inputMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
            ) { [weak self] event in
                guard !AgentRunner.isRemoteEvent(event.cgEvent) else { return }
                self?.reset()
            }
        }
        return true
    }

    private func enterSidebar(in context: ForegroundContext) throws {
        guard try enter(.sidebar, in: context) else { throw Failure.unavailable }
    }

    private func enterTracks(in context: ForegroundContext) throws {
        guard try enter(.tracks, in: context) else { throw Failure.noTracks }
    }

    private func stopHighlight() {
        highlightTask?.cancel()
        highlightTask = nil
        highlight?.orderOut(nil)
    }

    private func refreshHighlight(in context: ForegroundContext) {
        highlightTask?.cancel()
        guard let area = area(in: context), let selectionFrame = access.selectionFrame else { return }
        // AX updates after the posted key or click is processed. Follow the
        // app's actual selection, including any scrolling caused by that key.
        highlightTask = Task { [weak self] in
            for delay in [35, 65, 100] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, !Task.isCancelled, self.area(in: context) == area else { return }
                if let frame = selectionFrame(area, context) {
                    showHighlight(at: frame)
                } else {
                    highlight?.orderOut(nil)
                }
            }
        }
    }

    private func showHighlight(at frame: CGRect) {
        guard let primary = NSScreen.screens.first else { return }
        let panel = highlight ?? NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        if highlight == nil {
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
            panel.contentView?.layer?.borderWidth = 3
            panel.contentView?.layer?.cornerRadius = 6
            highlight = panel
        }
        let screenFrame = NSRect(
            x: frame.minX,
            y: primary.frame.maxY - frame.maxY,
            width: frame.width,
            height: frame.height
        )
        if panel.frame != screenFrame {
            panel.setFrame(screenFrame, display: true)
        }
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }
}

@MainActor
private enum QQMusicWindow {
    private enum RowAction: Equatable {
        case focus(QQMusicNavigation.Area)
        case playSelection
    }

    static func selectionFrame(_ area: QQMusicNavigation.Area, in context: ForegroundContext) -> CGRect? {
        guard let (list, viewport) = list(area, in: context),
              let viewportFrame = Accessibility.frame(viewport) else { return nil }
        let visible = visibleRows(in: list)
        guard let row = selection(in: list, rows: visible), visible.contains(where: { CFEqual($0, row) }),
              let rowFrame = Accessibility.frame(row) else { return nil }
        let frame = rowFrame.intersection(viewportFrame)
        guard frame.width >= 8, frame.height >= 8 else { return nil }
        return frame.insetBy(dx: 1, dy: 1)
    }

    static func focus(_ area: QQMusicNavigation.Area, in context: ForegroundContext) throws -> Bool {
        guard let (list, viewport) = list(area, in: context),
              let frame = Accessibility.frame(viewport) else { return false }
        let sidebarRows = area == .sidebar ? Accessibility.children(list).filter { role($0) == kAXRowRole } : []
        let rows = sidebarRows.isEmpty ? visibleRows(in: list) : sidebarRows
        let selected = selection(in: list, rows: rows)
        let candidates: [AXUIElement]
        if area == .sidebar {
            let current = self.list(.tracks, in: context) != nil ? selected : nil
            candidates = [current, rows.first(where: isPlaylistRow)].compactMap(\.self).filter(isPlaylistRow)
        } else {
            candidates = [selected].compactMap(\.self) + rows
        }
        for row in candidates where click(row, list: list, viewport: frame, in: context, action: .focus(area)) {
            return true
        }
        return false
    }

    static func playSelection(in context: ForegroundContext) throws {
        guard let (list, viewport) = list(.tracks, in: context),
              let frame = Accessibility.frame(viewport), let row = selection(in: list, rows: visibleRows(in: list)),
              click(row, list: list, viewport: frame, in: context, action: .playSelection) else {
            throw QQMusicNavigation.Failure.noSelection
        }
    }

    private static func list(
        _ area: QQMusicNavigation.Area,
        in context: ForegroundContext
    ) -> (AXUIElement, AXUIElement)? {
        guard context.matches(.current()), let window = context.window,
              Accessibility.string(window, kAXIdentifierAttribute) == "QQMianWindow" else { return nil }
        let children = Accessibility.children(window)
        if area == .sidebar {
            let outlines = children.filter { role($0) == kAXScrollAreaRole }.flatMap { scroll in
                Accessibility.children(scroll).filter { role($0) == kAXOutlineRole }.map { ($0, scroll) }
            }
            return outlines.count == 1 ? outlines.first : nil
        }
        // The native playlist table is in a panel under the main window. The
        // app's recommendations and search web views are deliberately excluded.
        let tables = children.flatMap { child -> [AXUIElement] in
            if role(child) == kAXTableRole, namesPlaylist(child) {
                return [child]
            }
            guard role(child) != "AXWebArea" else { return [] }
            let playlistPanel = namesPlaylist(child)
            return Accessibility.children(child)
                .filter { role($0) == kAXTableRole && (playlistPanel || namesPlaylist($0)) }
        }
        return tables.count == 1 ? tables.first.map { ($0, window) } : nil
    }

    private static func namesPlaylist(_ element: AXUIElement) -> Bool {
        [kAXTitleAttribute, kAXDescriptionAttribute].contains { attribute in
            let text = Accessibility.string(element, attribute) ?? ""
            return text.hasPrefix("歌单列表") || text.hasPrefix("歌單列表")
        }
    }

    private static func visibleRows(in list: AXUIElement) -> [AXUIElement] {
        if let visible = Accessibility.value(list, kAXVisibleRowsAttribute) as? [AXUIElement], !visible.isEmpty {
            return visible
        }
        return Accessibility.value(list, kAXRowsAttribute) as? [AXUIElement]
            ?? Accessibility.children(list).filter { role($0) == kAXRowRole }
    }

    private static func selection(in list: AXUIElement, rows: [AXUIElement]) -> AXUIElement? {
        if let selected = Accessibility.value(list, kAXSelectedRowsAttribute) as? [AXUIElement], !selected.isEmpty {
            return selected.count == 1 ? selected.first : nil
        }
        let selected = rows.filter { Accessibility.value($0, kAXSelectedAttribute) as? Bool == true }
        return selected.count == 1 ? selected.first : nil
    }

    private static func role(_ element: AXUIElement) -> String {
        Accessibility.string(element, kAXRoleAttribute) ?? ""
    }

    private static func isPlaylistRow(_ row: AXUIElement) -> Bool {
        // The native outline exposes library lists as child rows. Top-level
        // groups include recommendation tiles and are never entry points.
        let depth = Accessibility.value(row, "AXDisclosureLevel") as? Int ?? 0
        return depth > 0 && !isSidebarHeading(row)
    }

    private static func isSidebarHeading(_ row: AXUIElement) -> Bool {
        if Accessibility.value(row, kAXDisclosingAttribute) as? Bool == true {
            return true
        }
        var actions: CFArray?
        guard AXUIElementCopyActionNames(row, &actions) == .success,
              let names = actions as? [String] else { return false }
        return names.contains("AXExpand") || names.contains("AXCollapse")
    }

    private static func click(
        _ row: AXUIElement,
        list: AXUIElement,
        viewport: CGRect,
        in context: ForegroundContext,
        action: RowAction
    ) -> Bool {
        let sidebar = action == .focus(.sidebar)
        let cell = sidebar ? row : Accessibility.children(row).first { role($0) == kAXCellRole } ?? row
        guard let cellFrame = Accessibility.frame(cell) else { return false }
        let visible = cellFrame.intersection(viewport)
        guard !visible.isEmpty else { return false }
        // Avoid artwork and controls in the first cell; hit-test against the
        // current accessibility row before posting a selection or activation.
        for offset in [0.50, 0.40, 0.60] {
            let point = CGPoint(x: visible.minX + visible.width * offset, y: visible.midY)
            guard hitsContent(of: row, list: list, at: point, sidebar: sidebar) else { continue }
            guard context.matches(.current()) else { return false }
            var events: [CGEvent] = []
            for count in 1 ... (action == .playSelection ? 2 : 1) {
                for type: CGEventType in [.leftMouseDown, .leftMouseUp] {
                    guard let event = CGEvent(
                        mouseEventSource: nil,
                        mouseType: type,
                        mouseCursorPosition: point,
                        mouseButton: .left
                    ) else { return false }
                    event.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                    events.append(event)
                }
            }
            for event in events {
                AgentRunner.postRemoteEvent(event, pid: nil)
            }
            return true
        }
        return false
    }

    private static func hitsContent(of row: AXUIElement, list: AXUIElement, at point: CGPoint, sidebar: Bool) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) ==
            .success else { return false }
        if let hit, CFEqual(hit, list) {
            return true
        }
        for _ in 0 ..< 8 {
            guard let current = hit else { return false }
            if CFEqual(current, row) {
                return true
            }
            if !sidebar,
               [kAXButtonRole, "AXLink", kAXCheckBoxRole, kAXTextFieldRole].contains(role(current)) {
                return false
            }
            hit = Accessibility.element(current, kAXParentAttribute)
        }
        return false
    }
}
