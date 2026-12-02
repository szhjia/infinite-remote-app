import Foundation
@testable import RemoteDesk
import Testing

@Test @MainActor
func staleInstallWaitsForAnInFlightCatalogRefresh() async throws {
    let directory = try temporaryLibraryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let archive = try await Task.detached { try libraryArchive(directory) }.value
    let session = librarySession()
    defer { session.invalidateAndCancel() }
    let library = ResourceLibrary(directory: directory.appending(path: "Library"), session: session)
    let url = try #require(URL(string: "https://fixtures.example/\(UUID().uuidString)/catalog.json"))
    let id = try library.addSource(url.absoluteString)
    try LibraryURLProtocol.register(url, .init(status: 200, data: sourceCatalog(Data(), release: "0.0.0")))
    await library.refresh(id)
    let stale = try #require(library.sources.first { $0.id == id })
    let listing = try #require(stale.catalog?.models.first)

    let release = try RemoteDefinition.read(resourceFixture()).manifest.release
    let package = "packages/xiaomi-2-pro-\(release).zip"
    let base = url.deletingLastPathComponent()
    let obsoleteURL = base.appending(path: listing.package)
    let currentURL = base.appending(path: package)
    let gate = LibraryURLProtocol.ResponseGate()
    defer { gate.open() }
    try LibraryURLProtocol.register(
        url, .init(status: 200, data: sourceCatalog(archive, release: release, package: package), gate: gate)
    )
    LibraryURLProtocol.register(obsoleteURL, .init(status: 200, data: Data("changed".utf8)))
    LibraryURLProtocol.register(currentURL, .init(status: 200, data: archive))

    let refresh = Task { await library.refresh(id) }
    try await waitUntil { LibraryURLProtocol.requestCount(for: url) == 2 }
    #expect(library.refreshing.contains(id))
    let model = RemoteModel(
        hid: LibraryInputSource(),
        storeURL: directory.appending(path: "configuration.json"),
        runAction: { _, _ in }
    )
    let installation = Task { await library.install(listing, from: stale, into: model) }
    try await waitUntil { LibraryURLProtocol.requestCount(for: obsoleteURL) == 1 }
    var joined = false
    var returned = false
    let duplicate = Task {
        joined = true
        await library.refresh(id)
        returned = true
    }
    try await waitUntil { joined }
    #expect(!returned)
    #expect(library.installing.contains(id + ":" + listing.id))
    #expect(LibraryURLProtocol.requestCount(for: currentURL) == 0)

    gate.open()
    await refresh.value
    await duplicate.value
    await installation.value
    #expect(LibraryURLProtocol.requestCount(for: url) == 2)
    #expect(LibraryURLProtocol.requestCount(for: currentURL) == 1)
    #expect(model.remoteDefinition.manifest.release == release)
    #expect(model.installedOwner(of: listing.id) == id)
    #expect(library.errors[id + ":" + listing.id] == nil)
    #expect(library.refreshing.isEmpty)
}

@Test @MainActor
func officialRefreshAndInstallationWorkWhenSettingsAreUnreadable() async throws {
    let directory = try temporaryLibraryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = directory.appending(path: "subscriptions.json")
    let original = Data("unreadable subscriptions".utf8)
    try original.write(to: settings)
    let archive = try await Task.detached { try libraryArchive(directory) }.value
    let packageURL = try #require(URL(string: "https://fixtures.example/\(UUID().uuidString)/remote.zip"))
    let session = librarySession()
    defer { session.invalidateAndCancel() }
    let library = ResourceLibrary(directory: directory, session: session)
    let official = try #require(library.sources.first)
    try LibraryURLProtocol.register(official.url, .init(
        status: 200,
        data: sourceCatalog(archive, package: packageURL.absoluteString)
    ))
    LibraryURLProtocol.register(packageURL, .init(status: 200, data: archive))
    await library.refresh(official.id)

    let source = try #require(library.sources.first)
    let listing = try #require(source.catalog?.models.first)
    #expect(library.errors[source.id] == nil)
    #expect(library.storageError != nil)
    let model = RemoteModel(
        hid: LibraryInputSource(),
        storeURL: directory.appending(path: "configuration.json"),
        runAction: { _, _ in }
    )
    await library.install(listing, from: source, into: model)
    #expect(model.installedOwner(of: listing.id) == official.id)
    #expect(try Data(contentsOf: settings) == original)
}

@Test(arguments: ["type", "schema", "URL"]) @MainActor
func invalidStoredCatalogIsIgnoredWithoutLosingSourceSettings(_ damage: String) throws {
    let directory = try temporaryLibraryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = try #require(URL(string: "https://fixtures.example/local-catalog/catalog.json"))
    let id = ResourceLibrary.sourceID(for: url)
    let goodURL = try #require(URL(string: "https://fixtures.example/intact/catalog.json"))
    let goodID = ResourceLibrary.sourceID(for: goodURL)
    let data = try sourceCatalog(Data())
    let intact = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var damaged = intact
    if damage == "schema" {
        damaged["formatVersion"] = 1
    }
    if damage == "URL" {
        var models = try #require(damaged["models"] as? [[String: Any]])
        models[0]["package"] = "http://example.com/remote.zip"
        damaged["models"] = models
    }
    let settings: [[String: Any]] = [
        ["id": id, "url": url.absoluteString, "customName": "My library",
         "catalog": damage == "type" ? "unreadable catalogue" as Any : damaged, "refreshedAt": 10],
        ["id": goodID, "url": goodURL.absoluteString, "catalog": intact, "refreshedAt": 20]
    ]
    try JSONSerialization.data(withJSONObject: settings).write(to: directory.appending(path: "subscriptions.json"))

    let library = ResourceLibrary(directory: directory)
    #expect(library.storageError == nil)
    let source = try #require(library.sources.first { $0.id == id })
    #expect(source.title == "My library")
    #expect(source.catalog == nil)
    #expect(source.refreshedAt == nil)
    #expect(library.sources.first { $0.id == goodID }?.catalog != nil)
    #expect(library.sources.first { $0.id == goodID }?.refreshedAt != nil)

    #expect(try library.updateSource(id, url: url.absoluteString, name: "Renamed") == id)
    let restored = ResourceLibrary(directory: directory)
    #expect(restored.sources.first { $0.id == id }?.title == "Renamed")
    #expect(restored.sources.first { $0.id == goodID }?.catalog != nil)
}

@Test @MainActor
func offlineCacheBudgetKeepsRecentCatalogsAndAllSettingsWhileRefreshSucceeds() async throws {
    let directory = try temporaryLibraryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let session = librarySession()
    defer { session.invalidateAndCancel() }
    let library = ResourceLibrary(directory: directory, session: session)
    let large = String(repeating: "A", count: 3800)
    let models: [[String: Any]] = (0 ..< 220).map { index in
        ["id": "model-\(index)", "release": "1.0.0", "name": ["en": large], "summary": ["en": large],
         "package": "remote.zip", "packageSHA256": String(repeating: "0", count: 64)]
    }
    let data = try JSONSerialization.data(withJSONObject: [
        "formatVersion": 2, "id": "large-source", "name": ["en": "Large source"], "models": models
    ])
    #expect(data.count < 2 * 1024 * 1024)
    var ids: [String] = []
    for _ in 0 ..< 5 {
        let url = try #require(URL(string: "https://fixtures.example/\(UUID().uuidString)/catalog.json"))
        let id = try library.addSource(url.absoluteString)
        ids.append(id)
        LibraryURLProtocol.register(url, .init(status: 200, data: data))
        await library.refresh(id)
        #expect(library.errors[id] == nil)
    }
    #expect(library.sources.filter { $0.catalog != nil }.map(\.id) == ids)
    let saved = try Data(contentsOf: directory.appending(path: "subscriptions.json"))
    #expect(saved.count <= 8 * 1024 * 1024)
    let restored = ResourceLibrary(directory: directory, session: session)
    #expect(restored.storageError == nil)
    #expect(restored.sources.map(\.id) == library.sources.map(\.id))
    #expect(restored.sources.filter { $0.catalog != nil }.map(\.id) == Array(ids.dropFirst()))
    #expect((try? restored.addSource("https://fixtures.example/after-reload/catalog.json")) != nil)
}
