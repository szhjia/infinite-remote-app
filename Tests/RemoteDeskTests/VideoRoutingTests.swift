import AppKit
import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

@Test(arguments: [
    (
        "com.bilibili.bilibiliPC",
        "https://bilipc.bilibili.com/index.html#/page/home/recommends",
        "https://www.bilibili.com/video/BV123"
    ),
    ("com.youku.mac", "client://iku.youku.com/ku/webhome", "client://v.youku.com/video?vid=123")
].filter { BuiltinAppMapping.isEnabled(for: $0.0) })
func videoBrowseOnlyOpensKnownTitleLinksAndDisablesPlaybackGestures(
    bundleID: String,
    home: String,
    video: String
) throws {
    let url = try #require(URL(string: home))
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target.bundleID == bundleID })
    let page = try #require(mapping.pages.first { $0.matches(url) })
    #expect(page.actions["menu"] == .videoNavigation(.nextTitle))
    #expect(page.actions["menu-long"] == .appSwitcher)
    #expect(page.actions["ok"] == .videoNavigation(.openTitle))
    #expect(try page.isVideoLink(#require(URL(string: video))))
    #expect(try !page.isVideoLink(#require(URL(string: "https://example.com/video/BV123"))))
    #expect(try !page.isVideoLink(#require(URL(string: "https://www.bilibili.com/account"))))
    let altered = home.replacingOccurrences(of: "/page/home", with: "/page/settings")
        .replacingOccurrences(of: "/ku/webhome", with: "/video")
    if bundleID == BuiltinAppMapping.youkuBundleID {
        // The Youku browse rule is intentionally a host-wide fallback, so a rule-level
        // "does not match" check no longer holds. The player page must win by order
        // so video URLs never resolve to the browse page.
        let playerURL = try #require(URL(string: altered))
        #expect(mapping.pages.first { $0.matches(playerURL) }?.episodeLinkNamePattern != nil)
    } else {
        #expect(try !page.matches(#require(URL(string: altered))))
    }
    for slot in ["ok-long", "right-double", "up-long"] {
        #expect(page.controls(slot))
        #expect(page.actions[slot] == nil)
    }
    #expect(!page.controls("home"))
}

#if DEBUG
    @Test func youkuHomeWindowCanRouteBrowseKeysBeforeItsWebViewAppears() throws {
        let mapping = try #require(BuiltinAppMapping.all.first { $0.target.bundleID == "com.youku.mac" })
        let home = try #require(mapping.pages.first {
            $0.matchesWindowTitle("优酷-热门独播剧集综艺电影在线观看-为好内容全力以赴")
        })
        #expect(home.actions["menu"] == .videoNavigation(.nextTitle))
        #expect(home.actions["ok"] == .videoNavigation(.openTitle))
        #expect(!mapping.pages.contains {
            $0.matchesWindowTitle("谷雨 第1集 01-电视剧-高清完整正版视频在线观看-优酷")
        })
    }
#endif

@Test @MainActor func youkuPresetIsOnlyOfferedInDebugBuilds() {
    let bundleID = "com.youku.mac"
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: bundleID, pid: 12)
    let model = fixture.model(in: folder)
    #if DEBUG
        #expect(model.apps.contains(AppTarget(bundleID: bundleID)))
        #expect(MediaSettings.builtIn.contains { $0.id == bundleID })
        #expect(fixture.keyboardCapture == .full)
    #else
        #expect(!model.apps.contains(AppTarget(bundleID: bundleID)))
        #expect(!MediaSettings.builtIn.contains { $0.id == bundleID })
        #expect(fixture.keyboardCapture == navigationWithVoice)
    #endif
}

@Test(arguments: [
    ("com.iqiyi.player", "https://localwebapp.iqiyi.com/player_mac.html", "https://localwebapp.iqiyi.com/mac.html"),
    ("com.youku.mac", "client://iku.youku.com/video", "client://iku.youku.com/ku/webhome"),
    ("com.bytedance.douyin.desktop", "https://www.douyin.com/?recommend=1", "https://www.douyin.com/jingxuan")
].filter { BuiltinAppMapping.isEnabled(for: $0.0) })
func videoFullScreenIsScopedToThePlayer(bundleID: String, player: String, other: String) throws {
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target.bundleID == bundleID })
    let playerURL = try #require(URL(string: player))
    let otherURL = try #require(URL(string: other))
    let page = try #require(mapping.pages.first { $0.matches(playerURL) })
    #expect(page.actions["ok-long"] == .videoNavigation(.fullScreen))
    #expect(mapping.pages.first { $0.matches(otherURL) }?.actions["ok-long"] == nil)
}

@Test func tencentCloseGestureOnlyAppliesToTheLocalPlayer() throws {
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target.bundleID == "com.tencent.tenvideo" })
    let local = try #require(URL(string: "https://cache.tv.qq.com/mac/localplay.html?ts=1"))
    let online = try #require(URL(string: "https://v.qq.com/x/cover/123.html"))
    let page = try #require(mapping.pages.first { $0.matches(local) })
    #expect(page.actions["back-long"] == .shortcut(.init(keyCode: 13, modifiers: [.command], keyName: "W")))
    #expect(!mapping.pages.contains { $0.matches(online) })
}

@Test(arguments: ["com.iqiyi.player", "com.youku.mac", "com.tencent.tenvideo",
                  "com.bytedance.douyin.desktop", "com.bilibili.bilibiliPC"]
        .filter { BuiltinAppMapping.isEnabled(for: $0) }) @MainActor
func videoAppsRouteShortDoubleAndLongPressesToTheirOwnShortcuts(bundleID: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let app = AppTarget(bundleID: bundleID)
    fixture.focus = .init(bundleID: bundleID, pid: 12)
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target.bundleID == fixture.focus.bundleID })
    let player = try #require(mapping.pages.first { $0.playback == true })
    fixture.focus.videoPage = player
    fixture.focus.pageAddress = fixture.focus.videoPage?.path
    let model = fixture.model(in: folder)
    let playPause = KeyboardShortcut(keyCode: 49, modifiers: [], keyName: "Space")
    let rateUp = KeyboardShortcut(keyCode: 19, modifiers: [.shift], keyName: "2")
    let rateDown = KeyboardShortcut(keyCode: 18, modifiers: [.shift], keyName: "1")
    let isBilibili = bundleID == "com.bilibili.bilibiliPC"
    let defaults = AgentProfile.defaults.actions
    let upAction = try #require(defaults["up"])
    let downAction = try #require(defaults["down"])
    let leftAction = try #require(defaults["left"])
    let rightAction = try #require(defaults["right"])
    let singles: [(Int, AgentAction)] = [
        (0x28, .shortcut(playPause)), (0x50, leftAction), (0x4F, rightAction),
        (0x52, isBilibili ? .shortcut(rateUp) : upAction), (0x51, isBilibili ? .shortcut(rateDown) : downAction)
    ]
    #expect(model.apps.contains(app))
    #expect(fixture.keyboardCapture == .full)
    for (index, (usage, _)) in singles.enumerated() {
        fixture.tap(usage)
        await waitForRouting { fixture.executed.count == index + 1 && !model.isRunning }
    }
    #expect(fixture.executed.map(\.0) == singles.map(\.1))

    let previousEpisode = KeyboardShortcut(keyCode: 123, modifiers: [.option], keyName: "←")
    let nextEpisode = KeyboardShortcut(keyCode: 124, modifiers: [.option], keyName: "→")
    let previousPart = KeyboardShortcut(keyCode: 33, modifiers: [], keyName: "[")
    let nextPart = KeyboardShortcut(keyCode: 30, modifiers: [], keyName: "]")
    let doubles: [(Int, AgentAction)] = switch bundleID {
    case "com.iqiyi.player": [(0x50, .videoNavigation(.previousEpisode)), (0x4F, .videoNavigation(.nextEpisode))]
    case "com.youku.mac": [(0x50, .shortcut(previousEpisode)), (0x4F, .shortcut(nextEpisode))]
    case "com.bilibili.bilibiliPC": [
            (0x50, .shortcut(previousPart)),
            (0x4F, .shortcut(nextPart)),
            (0x52, upAction),
            (0x51, downAction)
        ]
    default: []
    }
    for (index, (usage, _)) in doubles.enumerated() {
        fixture.doubleTap(usage)
        await waitForRouting { fixture.executed.count == singles.count + index + 1 && !model.isRunning }
    }
    #expect(fixture.executed.dropFirst(singles.count).map(\.0) == doubles.map(\.1))
    let holds: [(Int, KeyboardShortcut)] = switch bundleID {
    case "com.bilibili.bilibiliPC": [(0x28, .init(keyCode: 3, modifiers: [], keyName: "F")),
                                     (0xF1, .init(keyCode: 0, modifiers: [], keyName: "A"))]
    case "com.tencent.tenvideo": [(0x28, .init(keyCode: 36, modifiers: [], keyName: "Return"))]
    default: []
    }
    let holdStart = singles.count + doubles.count
    for (index, (usage, _)) in holds.enumerated() {
        fixture.send(usage, down: true)
        await waitForRouting { fixture.executed.count == holdStart + index + 1 && !model.isRunning }
        fixture.send(usage, down: false)
    }
    #expect(fixture.executed.dropFirst(holdStart).map(\.0) == holds.map { .shortcut($0.1) })
    #expect(fixture.executed.allSatisfy { $0.1 == bundleID })
    #expect(fixture.shortcutEdges.isEmpty)
    model.selectEditingApp(app)
    let boundDoubleSlots = model.editableActions.keys.filter { [
        "left-double",
        "right-double",
        "up-double",
        "down-double"
    ].contains($0) }
    #expect(boundDoubleSlots.count == (bundleID == "com.iqiyi.player" ? 1 : doubles.count))
}

@Test(arguments: ["release", "focus", "replacement", "endpoint closed", "pause", "capture lost",
                  "disconnect", "uncaptured"]) @MainActor
func bilibiliRightHoldEndsAtTheOriginalReceiver(_ interruption: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: "com.bilibili.bilibiliPC", pid: 12)
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target.bundleID == fixture.focus.bundleID })
    let player = try #require(mapping.pages.first { $0.playback == true })
    fixture.focus.videoPage = player
    fixture.focus.pageAddress = fixture.focus.videoPage?.path
    let model = fixture.model(in: folder)
    let right = KeyboardShortcut(keyCode: 124, modifiers: [], keyName: "→")
    if interruption == "uncaptured" {
        fixture.captured = false
    }
    fixture.send(0x4F, down: true)
    if interruption == "uncaptured" {
        // The native right arrow owns the entire press when capture is unavailable.
        #expect(model.feedback == L10n.tr("当前设备无法可靠改绑，已保留原生按键。"))
        try await Task.sleep(for: .milliseconds(80))
        fixture.send(0x4F, down: false)
        #expect(fixture.shortcutEdges.isEmpty)
        #expect(fixture.executed.isEmpty)
        return
    }
    await waitForRouting(timeout: .seconds(10)) { fixture.shortcutEdges.count == 1 }
    try #require(fixture.shortcutEdges.map(\.down) == [true])
    #expect(fixture.shortcutEdges.first?.shortcut == right)
    #expect(fixture.executed.isEmpty)

    switch interruption {
    case "release": fixture.send(0x4F, down: false)
    case "focus":
        fixture.focus = .init(bundleID: "com.bilibili.bilibiliPC", pid: 23)
        model.foregroundChanged()
    case "replacement":
        let input = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: 0x4F, report: 1, value: 1)
        fixture.onEvent(fixture.device, .replaced(input, origin: fixture.origin))
    case "endpoint closed": fixture.onEvent(fixture.device, .endpointClosed(fixture.origin.endpoint))
    case "pause": model.isEnabled = false
    case "capture lost": fixture.onKeyboardCapture(false)
    case "disconnect": fixture.onDevices([])
    default: Issue.record("Missing interruption")
    }
    fixture.send(0x4F, down: false)
    #expect(fixture.shortcutEdges.map(\.down) == [true, false])
    #expect(fixture.shortcutEdges.map(\.shortcut) == [right, right])
    #expect(fixture.shortcutEdges.map(\.pid) == [12, 12])
    #expect(fixture.executed.isEmpty)
}

@Test @MainActor func editedProfileKeepsHomeNavigationAndSerializesOpen() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let app = AppTarget(bundleID: "com.bilibili.bilibiliPC")
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target == app })
    fixture.focus = .init(bundleID: app.bundleID, pid: 27)
    let home = try #require(mapping.pages.first { $0.browsesContent })
    fixture.focus.videoPage = home
    fixture.focus.pageAddress = "home"
    let model = fixture.model(in: folder)
    model.selectEditingApp(app)
    model.setAction(.volumeDown, for: "plus")
    try #require(model.saveConfigurationChanges(as: "Quiet"))
    #expect(model.profile?.overriddenSlots == ["plus"])
    let url = folder.appending(path: "export.json")
    try ProfileArchive(#require(model.profile)).write(to: url)
    try #require(try model.importProfile(ProfileArchive.read(from: url), as: "Imported", discardingDraft: false))
    fixture.tap(0x4F)
    fixture.tap(0x4F)
    fixture.tap(0x28)
    await waitForRouting(timeout: .seconds(10)) { fixture.executed.count == 3 }
    #expect(fixture.executed.map(\.0) == [
        .videoNavigation(.nextTitle),
        .videoNavigation(.nextTitle),
        .videoNavigation(.openTitle)
    ])
    fixture.tap(0x4F)
    fixture.tap(0x28)
    fixture.focus.textFocus.kind = .editable
    try await Task.sleep(for: .milliseconds(30))
    #expect(fixture.executed.count == 3)
    fixture.tap(0x28)
    await waitForRouting(timeout: .seconds(10)) { fixture.executed.count == 4 }
    #expect(fixture.executed.last?.0 == AgentProfile.defaults.actions["ok"])
    model.setAction(nil, for: "ok")
    try #require(model.saveConfigurationChanges())
    fixture.focus.textFocus.kind = .other
    fixture.tap(0x28)
    #expect(!model.isRunning)
    #expect(model.profile?.overriddenSlots == ["plus", "ok"])
}

@Test(arguments: ["com.colliderli.iina", "com.apple.QuickTimePlayerX", "com.apple.TV"])
@MainActor func nativePlayerConfirmFollowsWindowAndTextFocus(bundleID: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: bundleID, pid: 94)
    let model = fixture.model(in: folder)
    for state in [false, true, true] {
        fixture.focus.nativePlayback = state
        if fixture.executed.count == 2 {
            fixture.focus.textFocus.kind = .editable
        }
        fixture.tap(0x28)
        await waitForRouting(timeout: .seconds(10)) { !model.isRunning }
    }
    let space = AgentAction.foregroundKey(.init(keyCode: 49, modifiers: [], keyName: "Space"))
    let enter = try #require(AgentProfile.defaults.actions["ok"])
    #expect(fixture.executed.map(\.0) == [enter, space, enter])
    #expect(fixture.executed.allSatisfy { $0.1 == bundleID })
}

/// Opt-in desktop acceptance. Only post to the named player when its focused
/// window contains the disposable test movie; ordinary test runs never send keys.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IR_TEST_PLAYER"] != nil))
@MainActor func foregroundPlayerReceivesRemoteConfirm() async throws {
    let bundleID = try #require(ProcessInfo.processInfo.environment["IR_TEST_PLAYER"])
    try #require(NativePlayer.bundleIDs.contains(bundleID))
    let media = try #require(ProcessInfo.processInfo.environment["IR_TEST_MOVIE"])
    let file = URL(fileURLWithPath: media).standardizedFileURL
    try #require(file.lastPathComponent == "ir-player-acceptance.mp4" && FileManager.default
        .fileExists(atPath: file.path))
    let app = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID))
    _ = try await NSWorkspace.shared.open(
        [file],
        withApplicationAt: app,
        configuration: NSWorkspace.OpenConfiguration()
    )
    await waitForRouting(timeout: .seconds(8)) {
        guard let current = ForegroundContext.current(), current.bundleID == bundleID,
              let window = current.window else { return false }
        return (Accessibility.string(window, "AXDocument") ?? "").contains(file.lastPathComponent)
            || (Accessibility.string(window, "AXTitle") ?? "").contains("ir-player-acceptance")
    }
    let context = try #require(ForegroundContext.current())
    try #require(context.bundleID == bundleID)
    let window = try #require(context.window)
    let doc = Accessibility.string(window, "AXDocument") ?? ""
    let title = Accessibility.string(window, "AXTitle") ?? ""
    try #require(URL(string: doc)?.deletingPathExtension()
        .lastPathComponent == "ir-player-acceptance" || title == "ir-player-acceptance" || title ==
        "ir-player-acceptance.mp4")
    try #require(context.nativePlayback && context.textFocus.kind == .other)
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    seedInstalledLegacyModel(in: folder.appending(path: "RemoteModels"))
    var sent: [AgentAction] = []
    let model = RemoteModel(
        hid: fixture,
        storeURL: folder.appending(path: "configuration.json"),
        permissions: .init(postEvents: { true }, accessibility: { true }),
        runAction: { action, target in
            try #require(target?.bundleID == bundleID && context
                .sameRoute(as: ForegroundContext.current()))
            try await AgentRunner.run(action, target: target)
            sent.append(action)
        }
    )
    model.refreshPermissions()
    fixture.tap(0x28)
    await waitForRouting(timeout: .seconds(10)) { !sent.isEmpty }
    #expect(sent == [.foregroundKey(.init(keyCode: 49, modifiers: [], keyName: "Space"))])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IR_TEST_BILIBILI_HOME"] == "1"))
@MainActor func liveBilibiliHomeResolvesTwoMovesBeforeOpening() async throws {
    let target = AppTarget(bundleID: "com.bilibili.bilibiliPC")
    let url = try #require(AgentRunner.appURL(target))
    let app = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    let element = AXUIElementCreateApplication(app.processIdentifier)
    TextInputFocus.prepare(in: element)
    let mapping = try #require(BuiltinAppMapping.all.first { $0.target == target })
    let windows = Accessibility.value(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
    for window in windows {
        let candidate = ForegroundContext(bundleID: target.bundleID, pid: app.processIdentifier, window: window)
        if VideoNavigation.page(in: candidate, among: mapping.pages)?.browsesContent == true {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            break
        }
    }
    // A previous test may have left the empty homepage search field focused.
    // Move out of that field without modifying an existing search or activating a link.
    if let initial = ForegroundContext.current(), initial.bundleID == target.bundleID,
       initial.textFocus.kind == .editable, let field = initial.textFocus.element,
       Accessibility.string(field, "AXValue")?.isEmpty == true,
       VideoNavigation.page(in: initial, among: mapping.pages)?.browsesContent == true {
        try AgentRunner.post(keyCode: 48, flags: [], pid: initial.pid)
    }
    await waitForRouting(timeout: .seconds(10)) { ForegroundContext.current()?.videoPage?.browsesContent == true }
    let home = try #require(ForegroundContext.current())
    try #require(home.bundleID == target.bundleID && home.videoPage?.browsesContent == true)
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    seedInstalledLegacyModel(in: folder.appending(path: "RemoteModels"))
    var completed: [VideoNavigationCommand] = []
    let model = RemoteModel(
        hid: fixture,
        storeURL: folder.appending(path: "configuration.json"),
        runVideo: { command, context, current in
            try await VideoNavigation.run(command, in: context, current: current)
            completed.append(command)
        },
        runAction: AgentRunner.run
    )
    model.refreshPermissions()
    fixture.tap(0x4F)
    fixture.tap(0x4F)
    fixture.tap(0x28)
    await waitForRouting(timeout: .seconds(15)) { !model.isRunning }
    try #require(model.error == nil)
    #expect(completed == [.nextTitle, .nextTitle, .openTitle])
    await waitForRouting(timeout: .seconds(8)) { ForegroundContext.current()?.videoPage?.playback == true }
    #expect(ForegroundContext.current()?.videoPage?.playback == true)
}
