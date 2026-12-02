import AppKit
import Foundation
@testable import RemoteDesk
import Testing

@Test(arguments: [false, true]) @MainActor
func ZIPInstallationRejectsARootThatDoesNotMatchItsModel(downloaded: Bool) async throws {
    let directory = try temporaryLibraryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appending(path: "unexpected-model")
    try FileManager.default.moveItem(at: copyResourceFixture(to: directory), to: source)
    let definition = try RemoteDefinition.read(source)
    #expect(source.lastPathComponent != definition.id)
    let archive = try await Task.detached { try libraryArchive(directory, from: source) }.value
    let model = RemoteModel(
        hid: LibraryInputSource(), storeURL: directory.appending(path: "configuration.json"), runAction: { _, _ in }
    )
    await #expect(throws: RemotePackageError.self) {
        if downloaded {
            try await model.installResourcePackage(
                .download(archive, modelID: definition.id, release: definition.manifest.release),
                sourceID: "test-source"
            )
        } else {
            try await model.installResourcePackage(from: directory.appending(path: "fixture.zip"))
        }
    }
    #expect(model.installedModels.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: model.catalog.directory.path).isEmpty)
}

@Test @MainActor
func discardingTheAuthoringFolderDoesNotAffectThePreparedInstallation() throws {
    let directory = try temporaryLibraryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try copyResourceFixture(to: directory)
    let target = directory.appending(path: "RemoteModels")
    var catalog = RemoteCatalog(directory: target)
    let prepared = try RemoteCatalog.prepare(.local(source), in: target, sourceID: "test-source")
    try FileManager.default.removeItem(at: source)

    let installed = try catalog.install(prepared, configuredSlotsByModel: [:])
    prepared.discard()
    #expect(installed.front.deletingLastPathComponent().lastPathComponent == installed.id)
    #expect(FileManager.default.fileExists(atPath: installed.front.path))
    #expect(installed.artwork.isValid)
    #expect(installed.logo?.isValid == true)
    let reopened = RemoteCatalog(directory: target)
    #expect(reopened.owner(of: installed.id) == "test-source")
    #expect(reopened.models.first?.manifest.release == installed.manifest.release)
}

@Test @MainActor
func cancellingImportBeforePreparationLeavesNoInstalledModel() async throws {
    let directory = try temporaryLibraryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = RemoteModel(
        hid: LibraryInputSource(), storeURL: directory.appending(path: "configuration.json"), runAction: { _, _ in }
    )
    let task = Task {
        try await model.installResourcePackage(from: resourceFixture())
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(model.installedModels.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: model.catalog.directory.path))
}
