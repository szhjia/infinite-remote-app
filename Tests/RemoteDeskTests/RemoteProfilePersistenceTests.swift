import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

@Test(arguments: [false, true]) @MainActor
func upgradesOldCodexPresetWithoutChangingLearnedKeysOrCustomizedActions(customized: Bool) throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米蓝牙语音遥控器")
    let enter = InputCode(
        collectionPage: 1,
        collectionUsage: 6,
        page: 7,
        usage: Int(UInt32.max),
        report: 1,
        value: 0x28
    )
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appending(path: "configuration.json")

    var old = Configuration()
    old.version = 1
    old.selectDevice(device, layout: .xiaomi2Pro)
    old.updateRemote { $0.learn(enter, as: "ok") }
    let custom = KeyboardShortcut(keyCode: 0, modifiers: [.command, .shift], keyName: "A")
    old.activeAgentID = "chatgpt"
    old.agents = [
        .init(
            id: "chatgpt",
            name: "ChatGPT",
            target: .init(bundleID: "com.openai.chat"),
            actions: ["ok": .openLink("https://chatgpt.com/")]
        ),
        .init(
            id: "codex",
            name: "Codex",
            target: .init(bundleID: "com.openai.codex"),
            actions: ["ok": customized ? .shortcut(custom) : .openApp, "menu": .nextAgent, "key1": .openApp]
        )
    ]
    let original = try JSONEncoder().encode(old)
    try original.write(to: storeURL)

    let model = fixtureRemoteModel(hid: InputFixture(devices: [device]), storeURL: storeURL, runAction: { _, _ in })
    let saved = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: storeURL))
    #expect(saved == model.config)
    #expect(saved.version == Configuration.currentVersion)
    #expect(saved.activeAgentID == "codex")
    #expect(saved.remotes == old.remotes)
    #expect(saved.agents.count == 1)
    #expect(saved.agents.allSatisfy { $0.modelID == RemoteDefinition.xiaomiID })
    #expect(try Data(contentsOf: storeURL.appendingPathExtension("v1.backup")) == original)

    let codex = try #require(saved.activeAgent)
    #expect(codex.name == "ChatGPT")
    #expect(codex.actions["menu"] == .appleMenu)
    #expect(codex.actions["power"] == .toggleDisplays)
    #expect(codex.actions["power-long"] == .lockScreen)
    #expect(codex.actions["voice"] == .dictation)
    #expect(codex.actions["ok"] == .shortcut(customized ? custom : AgentProfile.sendDraft))
    #expect(codex.actions["home"] == (customized ? nil : .shortcut(AgentProfile.newChat)))
    #expect(codex.actions["back"] == (customized ? nil : .shortcut(AgentProfile.stop)))
}

@Test @MainActor
func restoresLastSavedProfileAndUpdatesOnlyTheOldChatGPTPreset() throws {
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appending(path: "configuration.json")
    func openModel() -> RemoteModel {
        fixtureRemoteModel(hid: InputFixture(devices: []), storeURL: storeURL, runAction: { _, _ in })
    }

    #expect(openModel().profile == legacyModelProfile(.defaults))

    var previousPreset = AgentProfile.chatGPT
    previousPreset.actions["power"] = .displaySleep
    previousPreset.actions.removeValue(forKey: "power-long")
    let custom = AgentProfile(name: "自定义", target: previousPreset.target, actions: previousPreset.actions)
    var previous = Configuration()
    previous.version = 4
    previous.agents = [previousPreset, custom]
    previous.activeAgentID = custom.id
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let original = try JSONEncoder().encode(previous)
    try original.write(to: storeURL)

    let migrated = openModel()
    #expect(try Data(contentsOf: storeURL.appendingPathExtension("v4.backup")) == original)
    #expect(migrated.profile == legacyModelProfile(custom))
    #expect(migrated.profiles.contains(legacyModelProfile(.chatGPT)))
    #expect(migrated.selectProfile(AgentProfile.chatGPT.id))
    #expect(openModel().editableActions["power-long"] == .lockScreen)

    migrated.setAction(nil, for: "power-long")
    #expect(migrated.saveConfigurationChanges())
    var editedPreset = AgentProfile.chatGPT
    editedPreset.actions.removeValue(forKey: "power-long")
    #expect(openModel().profile == legacyModelProfile(editedPreset))
}

@Test @MainActor
func selectedRemoteLearnsOnceAndRunsTheChatGPTActionAfterRestart() async throws {
    let xiaomi = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米蓝牙语音遥控器")
    let other = DeviceID(vendor: 1, product: 2, name: "另一个遥控器")
    // IOKit reports this remote's keyboard array usage in the value field.
    let enter = InputCode(
        collectionPage: 1,
        collectionUsage: 6,
        page: 7,
        usage: Int(UInt32.max),
        report: 1,
        value: 0x28
    )
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appending(path: "configuration.json")

    var dispatched: [(AgentAction, AppTarget?)] = []
    // Version 3 users keep their existing active ChatGPT preset and mappings.
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var old = Configuration()
    old.version = 3
    old.agents = [.chatGPT]
    old.activeAgentID = AgentProfile.chatGPT.id
    let original = try JSONEncoder().encode(old)
    try original.write(to: storeURL)

    let runAction: @MainActor (AgentAction, AppTarget?) async throws -> Void = { action, target in
        dispatched.append((action, target))
    }
    let input = InputFixture(devices: [xiaomi, other])
    let model = fixtureRemoteModel(hid: input, storeURL: storeURL, runAction: runAction)
    #expect(try Data(contentsOf: storeURL.appendingPathExtension("v3.backup")) == original)
    #expect(model.profiles.first == legacyModelProfile(.defaults))

    model.refreshPermissions()
    model.selectDevice(xiaomi)
    #expect(model.connected)
    #expect(input.selectedDevice == xiaomi)
    #expect(model.devices == [xiaomi])
    model.startLearning()
    #expect(model.learning == nil)

    input.state = .listening
    model.refreshPermissions()
    model.startLearning()
    input.press(other, enter)
    #expect(model.learning == "ok")
    input.press(xiaomi, enter)
    #expect(model.learning == nil)
    #expect(model.editableRemote?.keys.count == 1)
    #expect(!model.isRunning)

    let customShortcut = RemoteCore.KeyboardShortcut(keyCode: 45, modifiers: [.command], keyName: "N")
    model.setAction(.shortcut(customShortcut), for: "ok")
    #expect(model.hasConfigurationChanges)
    #expect(model.profile?.actions["ok"] == .shortcut(AgentProfile.sendDraft))
    #expect(model.config.activeRemote?.input(for: "ok") == nil)
    model.pressVirtualKey("ok")
    try await waitForAction(on: model)
    #expect(dispatched.map(\.0) == [.shortcut(AgentProfile.sendDraft)])
    model.saveConfigurationChanges()
    #expect(!model.hasConfigurationChanges)

    let reopenedInput = InputFixture(devices: [xiaomi, other])
    let reopened = fixtureRemoteModel(hid: reopenedInput, storeURL: storeURL, runAction: runAction)
    #expect(reopenedInput.selectedDevice == xiaomi)
    #expect(reopened.editableRemote?.keys.count == 1)

    reopened.refreshPermissions()
    reopenedInput.press(xiaomi, enter)
    #expect(!reopened.isRunning)

    reopenedInput.state = .listening
    reopened.refreshPermissions()
    reopened.isEnabled = false
    reopenedInput.press(xiaomi, enter)
    #expect(!reopened.isRunning)

    reopened.isEnabled = true
    reopenedInput.capturesKeyboard = true
    reopenedInput.press(xiaomi, enter)
    try await waitForAction(on: reopened)
    try #require(dispatched.count == 2)
    #expect(dispatched[1].0 == .shortcut(customShortcut))
    #expect(dispatched[1].1?.bundleID == "com.openai.codex")

    reopenedInput.press(other, enter)
    #expect(!reopened.isRunning)
    #expect(dispatched.count == 2)
}

@Test @MainActor
func namedProfilesAndImportsCannotOverwriteTheBuiltInOrLoseDrafts() throws {
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appending(path: "configuration.json")
    let model = fixtureRemoteModel(hid: InputFixture(devices: []), storeURL: storeURL, runAction: { _, _ in })
    model.setAction(.appleMenu, for: "back")
    #expect(!model.saveConfigurationChanges())
    #expect(!model.saveConfigurationChanges(as: " \(L10n.tr("默认配置")) "))
    #expect(!model.saveConfigurationChanges(as: L10n.tr("Codex 续聊（实验）")))
    #expect(model.profile == legacyModelProfile(.defaults))
    #expect(model.saveConfigurationChanges(as: " Café "))
    let saved = try #require(model.profile)
    #expect(saved.modelID == RemoteDefinition.xiaomiID)
    let file = directory.appending(path: "profile.json")
    try ProfileArchive(saved).write(to: file)
    let archive = try ProfileArchive.read(from: file)
    #expect(archive.target == .chatGPT)
    #expect(!model.importProfile(archive, as: "cafe\u{301}", discardingDraft: false))
    model.restoreDefaultActions()
    #expect(!model.selectProfile(AgentProfile.defaults.id))
    #expect(!model.importProfile(archive, as: "备份", discardingDraft: false))
    #expect(model.hasConfigurationChanges)
    #expect(model.importProfile(archive, as: "备份", discardingDraft: true))
    let reopened = fixtureRemoteModel(hid: InputFixture(devices: []), storeURL: storeURL, runAction: { _, _ in })
    #expect(reopened.profiles.map(\.name) == [L10n.tr("默认配置"), L10n.tr("Codex 续聊（实验）"), "Café", "备份"])
    #expect(reopened.profile?.actions["back"] == .appleMenu)
    #expect(reopened.profiles.allSatisfy { $0.modelID == RemoteDefinition.xiaomiID })
    #expect(reopened.profiles.first == legacyModelProfile(.defaults))
}

@Test @MainActor
func xiaomiVolumeGesturesRetireOnlyWhenSavedProfilesDoNotUseThem() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: directory) }
    let package = try #require(Bundle.module.resourceURL?.appending(path: "Fixtures/Packages/xiaomi-2-pro"))
    let oldPackage = directory.appending(path: "old")
    try files.copyItem(at: package, to: oldPackage)
    let oldManifest = oldPackage.appending(path: "manifest.json")
    var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: oldManifest)) as? [String: Any])
    manifest["release"] = "0.0.1"
    manifest["retiredGestureSlots"] = nil
    try JSONSerialization.data(withJSONObject: manifest).write(to: oldManifest)
    let oldLayout = oldPackage.appending(path: "layout.json")
    var layout = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: oldLayout)) as? [String: Any])
    var keys = try #require(layout["keys"] as? [[String: Any]])
    let volumeUp = try #require(keys.firstIndex { $0["id"] as? String == "plus" })
    keys[volumeUp]["doublePress"] = true
    keys[volumeUp]["longPress"] = true
    layout["keys"] = keys
    try JSONSerialization.data(withJSONObject: layout).write(to: oldLayout)

    let model = RemoteModel(
        hid: InputFixture(devices: []),
        storeURL: directory.appending(path: "configuration.json"),
        runAction: { _, _ in }
    )
    try model.installModel(from: oldPackage)
    model.setAction(.showDesktop, for: "plus-double")
    #expect(model.saveConfigurationChanges(as: "Volume gesture"))
    let customProfile = try #require(model.profile?.id)
    #expect(model.selectProfile(AgentProfile.defaults.id))
    #expect(throws: RemotePackageError.self) { try model.installModel(from: package) }
    #expect(model.remoteDefinition.manifest.release == "0.0.1")
    #expect(model.selectProfile(customProfile))
    #expect(model.editableActions["plus-double"] == .showDesktop)
    model.setAction(nil, for: "plus-double")
    #expect(model.saveConfigurationChanges())
    try model.installModel(from: package)
    #expect(model.selectProfile(AgentProfile.defaults.id))
    for (id, action) in [("plus", AgentAction.volumeUp), ("minus", .volumeDown)] {
        let key = try #require(model.keys.first { $0.id == id })
        #expect(key.actionSlots == [id])
        #expect(model.editableActions[id] == action)
    }
}

@Test @MainActor
func importsOfflineModelAndRoutesItsHardwareWithoutSharingXiaomiActions() async throws {
    let xiaomi = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米")
    let device = DeviceID(vendor: 0x1234, product: 0x5678, name: "Test Remote")
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let package = directory.appending(path: "Fixture")
    let storeURL = directory.appending(path: "configuration.json")
    let input = InputFixture(devices: [])
    let model = fixtureRemoteModel(hid: input, storeURL: storeURL, runAction: { _, _ in })
    try writeFixturePackage(package, image: model.remoteDefinition.front)
    try model.installModel(from: package)

    #expect(model.remoteDefinition.id == "test-remote")
    #expect(model.keys.map(\.id) == ["play", "stop"])
    #expect(model.profile?.actions.isEmpty == true)
    model.setAction(.showDesktop, for: "play")
    #expect(model.saveConfigurationChanges(as: "自定义"))
    model.previewModel(RemoteDefinition.xiaomiID)
    #expect(model.profile?.actions["power"] == .toggleDisplays)
    #expect(!model.profiles.contains { $0.name == "自定义" })

    try FileManager.default.removeItem(at: package)
    let secondInput = InputFixture(devices: [device, xiaomi])
    secondInput.state = .listening
    var dispatched: [AgentAction] = []
    let reloaded = fixtureRemoteModel(hid: secondInput, storeURL: storeURL) { action, _ in dispatched.append(action) }
    reloaded.refreshPermissions()
    reloaded.selectDevice(device)
    #expect(reloaded.connectedDevice == device)
    #expect(reloaded.profile?.name == "自定义")
    #expect(reloaded.profile?.modelID == "test-remote")

    let signal = InputCode(collectionPage: 12, collectionUsage: 1, page: 12, usage: 205, report: 2, value: 1)
    secondInput.press(xiaomi, signal)
    #expect(!reloaded.isRunning)
    secondInput.press(device, signal)
    try await waitForAction(on: reloaded)
    #expect(dispatched == [.showDesktop])
    secondInput.onEvent(device, .released(signal))

    reloaded.selectSlot("stop")
    reloaded.startLearning()
    secondInput.press(device, signal)
    #expect(reloaded.calibrationConflict?.previous == "play")
    #expect(reloaded.editableRemote?.slot(for: signal) == nil)
    #expect(!reloaded.saveConfigurationChanges())
    reloaded.resolveCalibrationConflict(transfer: false)
    #expect(reloaded.editableRemote?.slot(for: signal) == nil)
    reloaded.startLearning()
    secondInput.onEvent(device, .released(signal))
    secondInput.press(device, signal)
    reloaded.resolveCalibrationConflict(transfer: true)
    #expect(reloaded.editableRemote?.slot(for: signal) == "stop")
    #expect(reloaded.saveConfigurationChanges())
    secondInput.onEvent(device, .released(signal))
    secondInput.press(device, signal)
    #expect(reloaded.hardwarePress?.key == "stop")
    #expect(dispatched == [.showDesktop])
}

@Test @MainActor
func invalidOrConflictingModelDoesNotReplaceInstalledPackage() throws {
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    var catalog = fixtureCatalog(directory: directory.appending(path: "Installed"))
    let package = directory.appending(path: "Fixture")
    try writeFixturePackage(package, image: catalog.builtIn.front, inputKey: "missing")
    #expect(throws: RemotePackageError.self) { try catalog.install(package) }
    #expect(catalog.models.count == 1)

    try writeFixturePackage(package, image: catalog.builtIn.front, vendor: 0x2717, product: 0x32B8)
    #expect(throws: RemotePackageError.self) { try catalog.install(package) }
    #expect(catalog.models.count == 1)

    try writeFixturePackage(package, image: catalog.builtIn.front)
    _ = try catalog.install(package)
    #expect(throws: RemotePackageError.self) { try catalog.install(package) }
    #expect(catalog.models.map(\.id).sorted() == ["test-remote", RemoteDefinition.xiaomiID])
}

private func writeFixturePackage(
    _ package: URL,
    image: URL,
    vendor: Int = 0x1234,
    product: Int = 0x5678,
    inputKey: String = "play"
) throws {
    let files = FileManager.default
    try files.createDirectory(at: package, withIntermediateDirectories: true)
    let front = package.appending(path: "front.png")
    if !files.fileExists(atPath: front.path) {
        try files.copyItem(at: image, to: front)
    }
    let manifest = """
    {"version":1,"id":"test-remote","name":"双键测试遥控器","devices":[{"vendor":\(vendor),"product":\(product)}],
     "front":"front.png","capabilities":[]}
    """
    let layout = """
    {"width":724,"height":2172,"visible":{"x":100,"y":106,"width":525,"height":700},
     "keys":[{"id":"play","name":"播放","symbol":"play",
              "shape":{"kind":"rectangle","x":0.31,"y":0.18,"width":0.24,"height":0.12}},
             {"id":"stop","name":"停止","symbol":"stop",
              "shape":{"kind":"ellipse","x":0.67,"y":0.25,"width":0.20,"height":0.08}}],"anchors":[]}
    """
    let inputs = """
    [{"key":"\(inputKey)","collectionPage":12,"collectionUsage":1,"page":12,"usage":205,"report":2}]
    """
    for (name, content) in [("manifest", manifest), ("layout", layout), ("inputs", inputs)] {
        try Data(content.utf8).write(to: package.appending(path: "\(name).json"))
    }
}

@Test @MainActor
func versionSixConfigurationPreservesSelectedXiaomiAndItsCalibratedProfile() throws {
    let device = DeviceID(vendor: 0x2717, product: 0x32B8, name: "小米")
    let directory = FileManager.default.temporaryDirectory.appending(
        path: UUID().uuidString,
        directoryHint: .isDirectory
    )
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appending(path: "configuration.json")
    let signal = InputCode(collectionPage: 1, collectionUsage: 6, page: 7, usage: 0x28, report: 1, value: 1)
    var previous = Configuration()
    previous.version = 6
    previous.selectDevice(device)
    previous.updateRemote { $0.learn(signal, as: "back") }
    let profile = AgentProfile(name: "工作", target: nil, actions: ["back": .showDesktop])
    previous.agents = [profile]
    previous.activeAgentID = profile.id
    let original = try JSONEncoder().encode(previous)
    try original.write(to: storeURL)

    let model = fixtureRemoteModel(hid: InputFixture(devices: [device]), storeURL: storeURL, runAction: { _, _ in })
    #expect(model.unassignedProfiles == [legacyModelProfile(profile)])
    #expect(model.profile?.id == AgentProfile.defaults.id)
    #expect(model.config.selectedDevice == device)
    #expect(model.config.activeRemote?.slot(for: signal) == "back")
    #expect(model.config.version == Configuration.currentVersion)
    #expect(try Data(contentsOf: storeURL.appendingPathExtension("v6.backup")) == original)
    #expect(model.assignProfile(profile.id))
    #expect(model.profile?.target == .chatGPT)
    #expect(model.profile?.actions == profile.actions)
}
