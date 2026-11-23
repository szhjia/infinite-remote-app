import AppKit
import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

@Test @MainActor
func systemDictationHonorsCaptureAndPermissionAndDoesNotFallBackToKeyEvents() {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    fixture.captured = false
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets.isEmpty)
    fixture.captured = true
    fixture.accessibilityAllowed = false
    model.refreshPermissions()
    // Losing accessibility also collapses key capture, so the physical voice key
    // keeps its native F5 delivery instead of dictation or key events. The
    // permission prompt itself is covered by permissionsAreRequestedOnUse.
    #expect(fixture.keyboardCapture == .off)
    fixture.tap(0x3E)
    #expect(model.feedback == L10n.tr("当前设备无法可靠改绑，已保留原生按键。"))
    #expect(fixture.systemDictationTargets.isEmpty)
    fixture.accessibilityAllowed = true
    model.refreshPermissions()
    fixture.systemDictationFailure = .unavailable
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets == [11])
    #expect(model.error == SystemDictation.Failure.unavailable.localizedDescription)
    #expect(fixture.voice.isEmpty)
}

@Test @MainActor
func explicitSystemDictationBindingSurvivesDisabledDefaultAndReopen() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    try #require(model.setDefaultVoice(nil))
    model.selectEditingApp(.chatGPT)
    model.setAction(.systemDictation, for: "voice")
    try #require(model.saveConfigurationChanges(as: "System Dictation"))

    let reopened = fixture.model(in: folder)
    #expect(reopened.defaultVoice == nil)
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets.isEmpty)
    fixture.focus = .init(bundleID: AppTarget.chatGPT.bundleID, pid: 14)
    reopened.foregroundChanged()
    #expect(!fixture.preservesNativeF5)
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets == [14])
    #expect(fixture.voice.isEmpty)
}

@Test @MainActor
func legacyClearedDefaultRemainsOffUntilSystemDictationIsSelected() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: "configuration.json")
    var legacy = Configuration()
    legacy.version = 11
    legacy.defaultVoiceByModel = [:]
    let original = try JSONEncoder().encode(legacy)
    try original.write(to: url)

    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    #expect(model.defaultVoice == nil)
    #expect(try Data(contentsOf: url.appendingPathExtension("v11.backup")) == original)
    try #require(model.setDefaultVoice(.systemDictation))
    let reopened = fixture.model(in: folder)
    #expect(reopened.defaultVoice == .systemDictation)
    fixture.tap(0x3E)
    #expect(fixture.systemDictationTargets == [11])
    #expect(fixture.voice.isEmpty)
}

@Test @MainActor
func replacingDictationShortcutsKeepsDefaultAndAppBindingsIndependent() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    fixture.focus.textFocus.kind = .editable
    let model = fixture.model(in: folder)
    let original = KeyboardShortcut(keyCode: 8, modifiers: [.control, .option], keyName: "C")
    let revisedDefault = KeyboardShortcut(keyCode: 40, modifiers: [.control, .option], keyName: "K")
    let revisedFinder = KeyboardShortcut(keyCode: 37, modifiers: [.control, .option], keyName: "L")
    try #require(model.setDefaultVoice(.voiceShortcut(.macOS, original)))
    model.setAction(.voiceShortcut(.macOS, original), for: "voice")
    try #require(model.saveConfigurationChanges(as: "Finder Dictation"))

    try #require(model.setDefaultVoice(.voiceShortcut(.macOS, revisedDefault)))
    #expect(model.editableActions["voice"] == .voiceShortcut(.macOS, original))
    model.setAction(.voiceShortcut(.macOS, revisedFinder), for: "voice")
    try #require(model.saveConfigurationChanges())

    let reopened = fixture.model(in: folder)
    #expect(reopened.defaultVoice == .voiceShortcut(.macOS, revisedDefault))
    #expect(reopened.editableActions["voice"] == .voiceShortcut(.macOS, revisedFinder))
    fixture.tap(0x3E)
    let editor = AppTarget(bundleID: "example.editor")
    try #require(reopened.addApp(editor))
    fixture.focus = .init(bundleID: editor.bundleID, pid: 12)
    fixture.focus.textFocus.kind = .editable
    reopened.foregroundChanged()
    fixture.tap(0x3E)
    #expect(fixture.voice.map(\.0) == [revisedFinder, revisedFinder, revisedDefault, revisedDefault])
}

@Test @MainActor
func upgradeRemovesOnlyWeTypeBindingsAndKeepsOriginalConfigAsBackup() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let shortcut = KeyboardShortcut(keyCode: 40, modifiers: [.control, .option], keyName: "K")
    let modelID = "xiaomi-2-pro"
    let profile = AgentProfile(
        name: "Finder",
        target: .finder,
        actions: ["voice": .voiceShortcut(.weType, shortcut), "ok": .finder(.open)],
        modelID: modelID
    )
    var legacy = Configuration()
    legacy.version = 10
    legacy.selectedModelID = modelID
    legacy.agents = [profile]
    legacy.defaultVoiceByModel = [modelID: .voiceShortcut(.weType, shortcut),
                                  "other-model": .voiceShortcut(.macOS, shortcut)]
    legacy.selectProfile(profile.id, modelID: modelID, bundleID: AppTarget.finder.bundleID)
    let original = try JSONEncoder().encode(legacy)
    let url = folder.appending(path: "configuration.json")
    try original.write(to: url)
    let model = RoutingFixture().model(in: folder)
    #expect(model.config.version == Configuration.currentVersion)
    #expect(model.config.agents.first?.actions == ["ok": .finder(.open)])
    #expect(model.config.activeProfileID(modelID: modelID, bundleID: AppTarget.finder.bundleID) == profile.id)
    #expect(model.config.defaultVoiceByModel == ["other-model": .voiceShortcut(.macOS, shortcut)])
    #expect(try Data(contentsOf: url.appendingPathExtension("v10.backup")) == original)
    let persisted = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: url))
    #expect(persisted == model.config)
}

@MainActor @Test func dictationMenuRecognizesActiveSessionsAndIgnoresUnrelatedCommands() {
    typealias Command = SystemDictation.MenuCommand
    #expect(Command(identifier: "stopDictation:", localizedTitle: nil) == .stop)
    #expect(Command(identifier: nil, localizedTitle: "Stop Dictation…") == .stop)
    #expect(Command(identifier: "", localizedTitle: "停止听写") == .stop)
    #expect(Command(identifier: nil, localizedTitle: "開始聽寫…") == .start)
    #expect(Command(identifier: "other:", localizedTitle: "开始听写") == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IR_TEST_TEXTEDIT_DICTATION"] == "1"))
@MainActor func textEditCanReuseAnActiveDictationSession() async throws {
    let context = try #require(ForegroundContext.current())
    try #require(context.bundleID == "com.apple.TextEdit")
    let window = try #require(context.window)
    try #require(Accessibility.string(window, kAXTitleAttribute)?.hasPrefix("ir-dictation-acceptance") == true)
    let app = AXUIElementCreateApplication(context.pid)
    try #require(SystemDictation.dictationItem(in: app)?.0 == .start)
    try #require(try SystemDictation.start(in: context) == .requested)
    defer {
        if context.matches(ForegroundContext.currentWindow()),
           let (command, item) = SystemDictation.dictationItem(in: app),
           command == .stop {
            _ = Accessibility.press(item)
        }
    }
    await waitForRouting(timeout: .seconds(8)) { SystemDictation.dictationItem(in: app)?.0 == .stop }
    try #require(try SystemDictation.start(in: context) == .alreadyActive)
    #expect(SystemDictation.dictationItem(in: app)?.0 == .stop)
}

@MainActor @Test func coldDictationRequiresAnEnabledMatchingShortcut() {
    typealias Shortcut = SystemDictation.DictationShortcut
    let modifiers = CGEventFlags([.maskAlternate, .maskControl])
    let preference: [String: Any] = ["virtualKey": 38, "modifiers": NSNumber(value: modifiers.rawValue)]
    var registered: [String: Any] = [
        "kHISymbolicHotKeyCode": 38,
        "kHISymbolicHotKeyModifiers": 6144,
        "kHISymbolicHotKeyEnabled": true
    ]
    #expect(Shortcut(preference: preference, registrations: [registered])?.flags == modifiers)
    #expect(Shortcut(preference: preference, registrations: []) == nil)
    registered["kHISymbolicHotKeyEnabled"] = false
    #expect(Shortcut(preference: preference, registrations: [registered]) == nil)
    registered["kHISymbolicHotKeyEnabled"] = true
    registered["kHISymbolicHotKeyCode"] = 37
    #expect(Shortcut(preference: preference, registrations: [registered]) == nil)
    #expect(Shortcut(preference: ["virtualKey": 37, "modifiers": 0], registrations: [registered]) == nil)
}

/// Opt in with mono, 16 kHz, signed 16-bit little-endian PCM of “今天我们测试语音输入”.
/// Exercise the same output queue as the remote. Only the disposable front document may receive text.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["IR_TEST_DICTATION_PCM"] != nil))
func dictationInsertsSpokenChineseIntoTextEdit() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["IR_TEST_DICTATION_PCM"])
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    try #require(data.count >= 32000 && data.count <= 320_000 && data.count.isMultiple(of: 2))
    let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    let file = FileManager.default.temporaryDirectory
        .appending(path: "ir-dictation-acceptance-\(UUID().uuidString).txt")
    try "听写验收\n".write(to: file, atomically: true, encoding: .utf8)
    let editor = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit"))
    _ = try await NSWorkspace.shared.open(
        [file],
        withApplicationAt: editor,
        configuration: NSWorkspace.OpenConfiguration()
    )
    await waitForRouting(timeout: .seconds(5)) {
        guard let context = ForegroundContext.current(), context.bundleID == "com.apple.TextEdit",
              let window = context.window,
              let document = Accessibility.string(window, kAXDocumentAttribute) else { return false }
        return URL(string: document)?.lastPathComponent == file.lastPathComponent
    }
    let context = try #require(ForegroundContext.current())
    let window = try #require(context.window)
    try #require(context.bundleID == "com.apple.TextEdit")
    let document = try #require(Accessibility.string(window, kAXDocumentAttribute))
    try #require(URL(string: document)?.lastPathComponent == file.lastPathComponent)
    let field = try #require(context.textFocus.element)
    let text = try #require(Accessibility.string(field, kAXValueAttribute))
    let phrase = "今天我们测试语音输入"
    try #require(!text.contains(phrase))
    let app = AXUIElementCreateApplication(context.pid)
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    fixture.focus = context
    model.foregroundChanged()
    var outcome: SystemDictation.Outcome?
    fixture.dictationHandler = {
        let result = try SystemDictation.start(in: $0)
        outcome = result
        return result
    }
    let array = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: Int(UInt32.max), report: 1, value: 62)
    let arrayOrigin = RemoteInputOrigin(endpoint: fixture.origin.endpoint, cookie: 5)
    fixture.additionalCapturedOrigins.insert(arrayOrigin)
    fixture.onEvent(fixture.device, .pressed(array, origin: arrayOrigin))
    try await Task.sleep(for: .milliseconds(30))
    fixture.send(62, down: true)
    defer {
        fixture.onEvent(fixture.device, .released(array, origin: arrayOrigin))
        fixture.send(62, down: false)
        if outcome == .requested, context.matches(ForegroundContext.currentWindow()),
           let (command, item) = SystemDictation.dictationItem(in: app),
           command == .stop {
            _ = Accessibility.press(item)
        }
    }
    try #require(fixture.systemDictationTargets == [context.pid])
    try #require(model.error == nil && outcome != nil)
    try await Task.sleep(for: .seconds(2))
    let output = LoopbackOutput()
    try #require(output.start())
    defer { output.stop() }
    for start in stride(from: 0, to: samples.count, by: 960) {
        try #require(context.sameRoute(as: ForegroundContext.current()))
        try #require(output.write(Array(samples[start ..< min(start + 960, samples.count)])))
        try await Task.sleep(for: .milliseconds(60))
    }
    await waitForRouting(timeout: .seconds(10)) {
        Accessibility.string(field, kAXValueAttribute)?.contains(phrase) == true
    }
    #expect(Accessibility.string(field, kAXValueAttribute)?.contains(phrase) == true)
}

@Test(arguments: [false, true]) @MainActor
func mirroredVoiceReportsStartDictationOncePerPhysicalHold(arrayFirst: Bool) {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = RoutingFixture()
    let model = fixture.model(in: folder)
    fixture.focus = .init(bundleID: "com.apple.TextEdit", pid: 42)
    model.foregroundChanged()
    let arrayOrigin = RemoteInputOrigin(endpoint: fixture.origin.endpoint, cookie: 5)
    fixture.additionalCapturedOrigins.insert(arrayOrigin)
    let array = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: Int(UInt32.max), report: 1, value: 62)
    let direct = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: 62, report: 1, value: 1)
    let first = arrayFirst ? (array, arrayOrigin) : (direct, fixture.origin)
    let second = arrayFirst ? (direct, fixture.origin) : (array, arrayOrigin)
    for press in 1 ... 2 {
        fixture.onEvent(fixture.device, .pressed(first.0, origin: first.1))
        fixture.onEvent(fixture.device, .pressed(second.0, origin: second.1))
        #expect(fixture.systemDictationTargets == Array(repeating: 42, count: press))
        fixture.onEvent(fixture.device, .released(first.0, origin: first.1))
        #expect(model.pressedHardwareKey == "voice")
        fixture.onEvent(fixture.device, .released(second.0, origin: second.1))
        #expect(model.pressedHardwareKey == nil)
    }
}
