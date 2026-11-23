import Foundation
@testable import RemoteDesk
import Testing

@Test
func layoutFileControlsTheInitialColumnsAndCompactRail() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: WorkspaceLayout.filename)

    let defaults = WorkspaceLayout.load(from: directory)
    #expect(defaults.initialSize.width == 1311)
    #expect(defaults.minimumSize.width == 689)
    #expect(try JSONDecoder().decode(WorkspaceLayout.self, from: Data(contentsOf: file)) == defaults)

    let edited = Data("""
    {"sidebarWidth": 210, "deviceContentWidth": 450, "appRailWidth": 96, "keyMappingWidth": 620}
    """.utf8)
    try edited.write(to: file)
    let layout = WorkspaceLayout.load(from: directory)
    #expect(layout.deviceContentWidth == 450)
    #expect(layout.initialSize.width == 1379)
    #expect(layout.minimumSize.width == 717)
    #expect(layout.columns(for: 1379) == .all)
    #expect(layout.columns(for: 1168) == .deviceAndMapping)
    #expect(layout.columns(for: 1024) == .mapping)
    #expect(layout.railWidth(in: 1024) == 96)
    #expect(try Data(contentsOf: file) == edited)
}

@Test
func sidebarCollapsesBeforeTheDeviceMovesOffTheMainWorkspace() {
    let layout = WorkspaceLayout.defaults
    #expect(layout.columns(for: 1311) == .all)
    #expect(layout.columns(for: 1310) == .deviceAndMapping)
    #expect(layout.columns(for: 1110) == .deviceAndMapping)
    #expect(layout.columns(for: 1109) == .mapping)
    #expect(layout.columns(for: 1024) == .mapping)
    #expect(layout.columns(for: layout.minimumSize.width) == .mapping)
    #expect(1024 - layout.railWidth(in: 1024) - WorkspaceLayout.dividerWidth >= layout.keyMappingWidth)
}

@Test
func largeUserConfiguredColumnsStillLeaveRoomForTheEditorAt1024Points() {
    let layout = WorkspaceLayout(sidebarWidth: 450, deviceContentWidth: 600, appRailWidth: 750, keyMappingWidth: 800)
    #expect(layout.initialSize.width == 2603)
    #expect(layout.minimumSize.width == 1024)
    #expect(layout.columns(for: 1024) == .mapping)
    #expect(1024 - layout.railWidth(in: 1024) - WorkspaceLayout.dividerWidth == WorkspaceLayout.defaults
        .keyMappingWidth)
    #expect(layout.railWidth(in: layout.appMappingWidth) == layout.appRailWidth)
}

@Test
func invalidLayoutUsesDefaultsAndLeavesTheFileAvailableToFix() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: WorkspaceLayout.filename)
    let invalid = Data("""
    {"sidebarWidth": 200, "deviceContentWidth": -420, "appRailWidth": 88, "keyMappingWidth": 600}
    """.utf8)
    try invalid.write(to: file)

    #expect(WorkspaceLayout.load(from: directory) == .defaults)
    #expect(try Data(contentsOf: file) == invalid)
}
