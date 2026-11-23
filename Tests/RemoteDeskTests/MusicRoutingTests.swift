import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

@Test(arguments: ["com.apple.Music", "com.netease.163music", "com.tencent.QQMusicMac"]) @MainActor
func musicAppsUseBundledShortcutsAndKeepSavedOverrides(bundleID: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let music = AppTarget(bundleID: bundleID)
    fixture.focus = .init(bundleID: music.bundleID, pid: 12)
    let model = fixture.model(in: folder)
    let playPause = KeyboardShortcut(keyCode: 49, modifiers: [], keyName: "Space")
    let previous = KeyboardShortcut(keyCode: 123, modifiers: [.command], keyName: "←")
    let next = KeyboardShortcut(keyCode: 124, modifiers: [.command], keyName: "→")
    let seekModifiers: Set<KeyboardShortcut.Modifier> = switch bundleID {
    case "com.apple.Music": [.option, .command]
    case "com.tencent.QQMusicMac": [.shift, .command]
    default: [.command]
    }
    let rewind = KeyboardShortcut(keyCode: 123, modifiers: seekModifiers, keyName: "←")
    let advance = KeyboardShortcut(keyCode: 124, modifiers: seekModifiers, keyName: "→")
    let louder = KeyboardShortcut(keyCode: 126, modifiers: [.command], keyName: "↑")
    let quieter = KeyboardShortcut(keyCode: 125, modifiers: [.command], keyName: "↓")
    #expect(model.apps.contains(music))
    #expect(model.config.addedAppsByModel == nil)
    #expect(fixture.keyboardCapture == .full)

    var taps: [(Int, AgentAction)] = [
        (0x28, .shortcut(playPause)),
        (0x50, .shortcut(rewind)),
        (0x4F, .shortcut(advance))
    ]
    if bundleID == "com.netease.163music" {
        let upAction = try #require(AgentProfile.defaults.actions["up"])
        let downAction = try #require(AgentProfile.defaults.actions["down"])
        taps += [(0x52, upAction), (0x51, downAction)]
    } else if bundleID == "com.apple.Music" {
        taps += [(0x52, .shortcut(louder)), (0x51, .shortcut(quieter))]
    }
    for (index, (usage, _)) in taps.enumerated() {
        fixture.tap(usage)
        await waitForRouting { fixture.executed.count == index + 1 && !model.isRunning }
    }
    #expect(fixture.executed.map(\.0) == taps.map(\.1))
    if bundleID != "com.netease.163music" {
        fixture.doubleTap(0x50)
        await waitForRouting { fixture.executed.count == taps.count + 1 && !model.isRunning }
        fixture.doubleTap(0x4F)
        await waitForRouting { fixture.executed.count == taps.count + 2 && !model.isRunning }
        #expect(fixture.executed.dropFirst(taps.count).map(\.0) == [.shortcut(previous), .shortcut(next)])
    }
    if bundleID == "com.apple.Music" {
        let album = KeyboardShortcut(keyCode: 124, modifiers: [.option], keyName: "→")
        fixture.doubleTap(0x52)
        await waitForRouting { fixture.executed.count == 8 && !model.isRunning }
        #expect(fixture.executed.last?.0 == .shortcut(album))
        let chapter = KeyboardShortcut(keyCode: 124, modifiers: [.shift, .command], keyName: "→")
        fixture.send(0x4F, down: true)
        await waitForRouting { fixture.executed.count == 9 && !model.isRunning }
        fixture.send(0x4F, down: false)
        #expect(fixture.executed.last?.0 == .shortcut(chapter))
        let minimum = KeyboardShortcut(keyCode: 125, modifiers: [.shift, .command], keyName: "↓")
        fixture.send(0x51, down: true)
        await waitForRouting { fixture.executed.count == 10 && !model.isRunning }
        fixture.send(0x51, down: false)
        #expect(fixture.executed.last?.0 == .shortcut(minimum))
        let locateTrack = KeyboardShortcut(keyCode: 37, modifiers: [.command], keyName: "L")
        fixture.send(0x28, down: true)
        await waitForRouting { fixture.executed.count == 11 && !model.isRunning }
        fixture.send(0x28, down: false)
        #expect(fixture.executed.dropFirst(10).map(\.0) == [.shortcut(locateTrack)])
        #expect(fixture.shortcutEdges.isEmpty)
    }
    #expect(fixture.executed.allSatisfy { $0.1 == music.bundleID })

    let expectedCount = fixture.executed.count
    fixture.captured = false
    fixture.tap(0x28)
    #expect(!model.isRunning)
    #expect(fixture.executed.count == expectedCount)
    fixture.captured = true

    let custom = KeyboardShortcut(keyCode: 15, modifiers: [.command], keyName: "R")
    model.selectEditingApp(music)
    #expect(model.editableActions["ok"] == .shortcut(playPause))
    model.setAction(.shortcut(custom), for: "ok")
    try #require(model.saveConfigurationChanges(as: "My Player"))
    let reopened = fixture.model(in: folder)
    fixture.tap(0x28)
    await waitForRouting { fixture.executed.count == expectedCount + 1 && !reopened.isRunning }
    #expect(fixture.executed.last?.0 == .shortcut(custom))

    fixture.focus = .init(bundleID: "com.tencent.qq", pid: 13)
    reopened.foregroundChanged()
    #expect(fixture.keyboardCapture == navigationWithVoice)
    fixture.tap(0x28)
    #expect(!reopened.isRunning)
    #expect(fixture.executed.count == expectedCount + 1)
}

@Test @MainActor
func qqMusicMenuBrowsesPlaylistsAndBackReturnsToTheTrackBeforeLeaving() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: QQMusicNavigation.bundleID, pid: 12)
    var steps: [String] = []
    var highlightedAreas: [QQMusicNavigation.Area] = []
    var chooser = 0
    let navigation = QQMusicNavigation(access: .init(focus: { area, _ in
        steps.append(area == .sidebar ? "sidebar" : "tracks")
        return true
    }, move: { movesUp, _ in
        steps.append(movesUp ? "up" : "down")
    }, playSelection: { _ in
        steps.append("play")
    }, escape: { _ in
        steps.append("escape")
    }, selectionFrame: { area, _ in
        highlightedAreas.append(area)
        return nil
    }), monitorsUserInput: false)
    let model = fixture.model(in: folder, qqMusic: navigation)
    model.onSwitchApps = { chooser += 1 }
    model.selectEditingApp(.init(bundleID: QQMusicNavigation.bundleID))
    #expect(model.editableActions["menu"] == .qqMusic(.menu))
    #expect(model.editableActions["menu-long"] == .appSwitcher)

    fixture.tap(0x4F) // A pending playback seek must be dropped on entering the sidebar.
    fixture.tap(0x65)
    #expect(navigation.area(in: fixture.focus) == .sidebar)
    #expect(chooser == 0)
    fixture.tap(0x51)
    fixture.tap(0x28)
    #expect(navigation.area(in: fixture.focus) == .tracks)
    fixture.doubleTap(0x4F)
    fixture.send(0x51, down: true)
    await waitForRouting(timeout: .seconds(10)) { steps.filter { $0 == "down" }.count >= 3 }
    fixture.send(0x51, down: false)
    let releasedSteps = steps
    try await Task.sleep(for: .milliseconds(180))
    await waitForRouting { highlightedAreas.last == .tracks }
    #expect(steps == releasedSteps)
    #expect(steps.prefix(3) == ["sidebar", "down", "tracks"])
    #expect(steps.filter { $0 == "down" }.count >= 3)
    #expect(highlightedAreas.last == .tracks)
    #expect(fixture.executed.isEmpty)

    fixture.tap(0x28)
    #expect(steps.last == "play")
    #expect(navigation.area(in: fixture.focus) == nil)
    fixture.tap(0xF1)
    fixture.tap(0xF1)
    fixture.tap(0xF1)
    #expect(steps.suffix(3) == ["play", "tracks", "sidebar"])
    #expect(!navigation.hasSession)
    fixture.tap(0x28)
    await waitForRouting { fixture.executed.count == 1 && !model.isRunning }
    #expect(fixture.executed.last?.0 == .shortcut(.init(keyCode: 49, modifiers: [], keyName: "Space")))

    fixture.send(0x65, down: true)
    await waitForRouting(timeout: .seconds(10)) { chooser == 1 }
    fixture.send(0x65, down: false)
    #expect(chooser == 1)
    #expect(!navigation.hasSession)

    fixture.tap(0x65)
    fixture.tap(0x4A)
    await waitForRouting { fixture.executed.count == 2 && !model.isRunning }
    #expect(fixture.executed.last?.0 == .openFinder)
    #expect(!navigation.hasSession)

    fixture.tap(0x65)
    fixture.focus = .init(bundleID: AppTarget.finder.bundleID, pid: 11)
    model.foregroundChanged()
    #expect(!navigation.hasSession)
    fixture.tap(0x65)
    #expect(chooser == 2)
}

@Test @MainActor
func qqMusicNavigationHandlesEmptyPlaylistAndCaptureLoss() {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus = .init(bundleID: QQMusicNavigation.bundleID, pid: 12)
    var sidebarAvailable = false
    let navigation = QQMusicNavigation(access: .init(
        focus: { area, _ in area == .sidebar && sidebarAvailable },
        move: { _, _ in },
        playSelection: { _ in
            Issue
                .record(
                    "An empty playlist must not play a different selection"
                )
        },
        escape: { _ in }
    ), monitorsUserInput: false)
    let model = fixture.model(in: folder, qqMusic: navigation)
    fixture.tap(0x65)
    #expect(model.error == QQMusicNavigation.Failure.unavailable.localizedDescription)
    #expect(!navigation.hasSession)
    #expect(fixture.executed.isEmpty)
    sidebarAvailable = true
    fixture.tap(0x52)
    #expect(navigation.area(in: fixture.focus) == .sidebar)
    fixture.tap(0x4F)
    #expect(model.error == QQMusicNavigation.Failure.noTracks.localizedDescription)
    #expect(navigation.area(in: fixture.focus) == .sidebar)
    fixture.captured = false
    fixture.onKeyboardCapture(false)
    fixture.tap(0x65)
    #expect(!navigation.hasSession)
    #expect(fixture.executed.isEmpty)
}
