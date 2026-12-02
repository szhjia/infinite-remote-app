import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

/// The explicit environment path exercises a ZIP exported by the independent hub.
/// Standalone app checkouts exercise the explicitly installed legacy test fixture.
@Test @MainActor
func hubPackageUsesExistingModelReaderAndRetainsDefaultKeyContract() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var catalog = RemoteCatalog(directory: directory)
    let path = ProcessInfo.processInfo.environment["REMOTE_HUB_PACKAGE_PATH"]
    let source = path.map { URL(fileURLWithPath: $0) } ?? legacyModelFixtureURL
    let definition = try catalog.install(source, configuredSlotsByModel: [:])
    #expect(definition.id == "xiaomi-2-pro")
    #expect(definition.manifest.devices == [.init(vendor: 0x2717, product: 0x32B8)])
    #expect(Set(definition.layout.keys.map(\.id)) == Set([
        "power", "voice", "up", "down", "left", "right", "ok", "back", "home", "plus", "minus", "menu", "tv"
    ]))
    #expect(definition.layout.width == 724)
    #expect(definition.layout.height == 2172)
    #expect(definition.inputs.count == catalog.builtIn.inputs.count)
    #expect(definition.accepts(actions: AgentProfile.defaults.actions))
}

@Test @MainActor
func updatedHubMicrophoneGuidanceSurvivesInstallationAndUsesLocalReadiness() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let packaged = try #require(Bundle.module.url(
        forResource: "xiaomi-2-pro",
        withExtension: nil,
        subdirectory: "Fixtures/Packages"
    ))
    let exported = ProcessInfo.processInfo.environment["REMOTE_HUB_PACKAGE_PATH"].map { URL(fileURLWithPath: $0) }
    let model = RemoteModel(
        hid: InputFixture(devices: []),
        storeURL: directory.appending(path: "configuration.json"),
        permissions: .init(postEvents: { false }, accessibility: { false }),
        runAction: { _, _ in }
    )
    try model.installModel(from: legacyModelFixtureURL, sourceID: "official")
    model.selectEditingApp(.finder)
    let oldCapability = try #require(model.deviceCapabilities.first { $0.id == "microphone" })
    #expect(oldCapability.description == L10n.tr("机身麦克风使用条件"))
    model.setAction(.volumeUp, for: "ok")
    try #require(model.saveConfigurationChanges(as: "Desk"))
    let savedID = try #require(model.profile?.id)
    try model.installModel(from: exported ?? packaged, sourceID: "official")
    #expect(model.profile?.id == savedID)
    #expect(model.editableActions["ok"] == .volumeUp)
    let declared = try #require(model.remoteDefinition.manifest.capabilities.first { $0.id == "microphone" })
    let presented = try #require(model.deviceCapabilities.first { $0.id == "microphone" })
    #expect(declared.supportedSince == "0.0.2")
    for lang in ["zh", "en"] {
        let locale = Locale(identifier: lang)
        let guidance = declared.localizedDescription.resolve(locale: locale)
        #expect(guidance.contains("BlackHole 2ch"))
        #expect(presented.localizedDescription.resolve(locale: locale) == guidance)
    }
    #expect(presented.description == declared.description)
    #expect(presented.statusText == L10n.tr("遥控器麦克风未连接。"))
    let nfc = try #require(model.remoteDefinition.manifest.capabilities.first { $0.id == "nfc" })
    #expect(model.deviceCapabilities.first { $0.id == "nfc" }?.statusText == nfc.statusText)
}

@Test @MainActor
func hubAndAppEnforceSharedManifestCases() throws {
    let fixture = try #require(Bundle.module.url(
        forResource: "package-contract", withExtension: "json", subdirectory: "Fixtures"
    ))
    let exportedCases = ProcessInfo.processInfo.environment["REMOTE_HUB_CONTRACT_PATH"]
        .map { URL(fileURLWithPath: $0) }
    let fixtureData = try Data(contentsOf: fixture)
    if let exportedCases {
        #expect(try Data(contentsOf: exportedCases) == fixtureData, "Explicitly sync the Hub contract fixture")
    }
    let cases = try #require(JSONSerialization.jsonObject(with: fixtureData) as? [[String: Any]])
    try #require(!cases.isEmpty)
    let directory = try temporaryLibraryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = resourceFixture()
    let candidate = directory.appending(path: source.lastPathComponent)
    try FileManager.default.copyItem(at: source, to: candidate)
    let manifestFile = candidate.appending(path: "manifest.json")
    let original = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestFile)) as? [String: Any])

    for entry in cases {
        let id = try #require(entry["id"] as? String)
        let accepts = try #require(entry["accepts"] as? Bool)
        var manifest = original.merging(entry["manifest"] as? [String: Any] ?? [:]) { _, updated in updated }
        if let symbol = entry["capabilitySymbol"] as? String {
            var capabilities = try #require(manifest["capabilities"] as? [[String: Any]])
            try #require(!capabilities.isEmpty)
            capabilities[0]["symbol"] = symbol
            manifest["capabilities"] = capabilities
        }
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestFile, options: .atomic)
        do {
            _ = try RemoteDefinition.read(candidate)
            #expect(accepts, "Unexpectedly accepted \(id)")
        } catch {
            #expect(!accepts, "Unexpectedly rejected \(id): \(error)")
        }
    }
}
