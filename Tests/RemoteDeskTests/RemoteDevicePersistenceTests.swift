import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

@Test(arguments: [true, false]) @MainActor
func deviceSelectionIsAppliedOnlyAfterSavingAndCanRetry(manual: Bool) throws {
    let original = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Original remote")
    let replacement = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Replacement remote")
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "configuration.json")
    let backup = directory.appending(path: "saved.json")
    let input = InputFixture(devices: manual ? [original, replacement] : [original])
    input.state = .listening
    let model = fixtureRemoteModel(hid: input, storeURL: file, runAction: { _, _ in })
    model.refreshPermissions()
    model.selectDevice(original)
    try #require(model.connectedDevice == original)
    try #require(input.selectedDevice == original)
    let saved = model.config

    model.slot = "back"
    model.record("Existing activity")
    var dismissals = 0
    model.onDismissMedia = { dismissals += 1 }
    try FileManager.default.moveItem(at: file, to: backup)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    func attemptSelection() {
        if manual {
            model.selectDevice(replacement)
        } else {
            input.onDevices([replacement])
        }
    }

    attemptSelection()
    #expect(model.storageError != nil)
    #expect(model.config == saved)
    #expect(input.selectedDevice == original)
    #expect(model.connectedDevice == (manual ? original : nil))
    if manual {
        // A rejected choice must not tear down the still-connected remote.
        #expect(model.slot == "back")
        #expect(model.activity.count == 1)
        #expect(dismissals == 0)
    }

    try FileManager.default.removeItem(at: file)
    try FileManager.default.moveItem(at: backup, to: file)
    attemptSelection()
    #expect(model.storageError == nil)
    #expect(model.connectedDevice == replacement)
    #expect(input.selectedDevice == replacement)
    #expect(model.config.activeRemote?.device == replacement)
    let reopenedInput = InputFixture(devices: [original, replacement])
    let reopened = fixtureRemoteModel(hid: reopenedInput, storeURL: file, runAction: { _, _ in })
    reopened.refreshPermissions()
    #expect(reopened.connectedDevice == replacement)
    #expect(reopenedInput.selectedDevice == replacement)
}

@Test @MainActor
func protectedLegacyConfigurationKeepsItsSavedDevice() throws {
    let original = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Original remote")
    let replacement = DeviceID(vendor: 0x2717, product: 0x32B8, name: "Replacement remote")
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try? FileManager.default.removeItem(at: directory)
    }
    let file = directory.appending(path: "configuration.json")
    var legacy = Configuration()
    legacy.version = 6
    legacy.selectDevice(original)
    let bytes = try JSONEncoder().encode(legacy)
    try bytes.write(to: file)
    seedInstalledLegacyModel(in: directory.appending(path: "RemoteModels"))
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
    let input = InputFixture(devices: [original, replacement])
    input.state = .listening
    let model = fixtureRemoteModel(hid: input, storeURL: file, runAction: { _, _ in })
    model.refreshPermissions()
    try #require(!model.canSave)
    let originalError = try #require(model.storageError)
    #expect(model.connectedDevice == original)
    #expect(model.canReadKeys)

    model.selectDevice(replacement)
    #expect(model.storageError == originalError)
    #expect(model.connectedDevice == original)
    #expect(input.selectedDevice == original)
    #expect(try Data(contentsOf: file) == bytes)
}
