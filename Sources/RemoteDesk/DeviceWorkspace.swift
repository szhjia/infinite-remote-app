import AppKit
import RemoteCore
import SwiftUI

struct DeviceWorkspace: View {
    let model: RemoteModel
    let layout: WorkspaceLayout
    let availableSize: CGSize
    let columns: WorkspaceLayout.Columns
    @Binding var showsDeviceGuide: Bool
    @Binding var guideSelection: DeviceGuideTarget?
    @Binding var shortcutPicker: KeyMappingEditor.SystemShortcutPicker?
    @Binding var firstKeyToConfigure: String?
    let showPermissions: () -> Void
    let onSelectApp: (AppTarget) -> Void
    let onAddApp: () -> Void
    let onEditorCommand: (KeyMappingEditor.Command) -> Void

    @State private var chatGPTURL: URL?

    private var chatGPTIsMissing: Bool {
        model.editingApp.bundleID == AppTarget.chatGPT.bundleID && chatGPTURL == nil
    }

    var body: some View {
        HStack(spacing: 0) {
            if columns.showsDevice {
                deviceStage(width: layout.deviceContentWidth)
                Divider().frame(width: WorkspaceLayout.dividerWidth)
            }
            appMapping.frame(width: columns.showsDevice ? layout.appMappingWidth : nil)
        }
        .sheet(isPresented: $showsDeviceGuide) {
            let width = min(max(360, layout.deviceContentWidth), availableSize.width - 40, 600)
            VStack(spacing: 0) {
                deviceStage(width: width)
                Divider()
                Button(L10n.tr("关闭")) { showsDeviceGuide = false }
                    .keyboardShortcut(.cancelAction)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(10)
            }
            .frame(width: width, height: min(640, max(420, availableSize.height - 40)))
        }
        .onAppear(perform: refreshChatGPTInstallation)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshChatGPTInstallation()
        }
    }

    private func deviceStage(width: CGFloat) -> some View {
        DeviceStage(
            model: model,
            selection: $guideSelection,
            contentWidth: width,
            onLocateKey: locateKey,
            showPermissions: showPermissions
        )
    }

    private var appMapping: some View {
        VStack(spacing: 0) {
            if chatGPTIsMissing {
                chatGPTMissingNotice
                Divider()
            }
            HStack(spacing: 0) {
                AppRail(
                    apps: model.apps,
                    selectedBundleID: model.editingApp.bundleID,
                    activeBundleID: model.activeBundleID,
                    chatGPTURL: chatGPTURL,
                    onSelect: onSelectApp,
                    onAdd: onAddApp
                )
                .frame(width: layout.railWidth(in: columns.showsDevice ? layout.appMappingWidth : availableSize.width))
                Divider().opacity(0.5).frame(width: WorkspaceLayout.dividerWidth)
                KeyMappingEditor(
                    model: model,
                    chatGPTIsMissing: chatGPTIsMissing,
                    guideSelection: $guideSelection,
                    shortcutPicker: $shortcutPicker,
                    firstKeyToConfigure: $firstKeyToConfigure,
                    onLocateKey: locateKey,
                    onShowKeyOnDevice: { key in
                        locateKey(key)
                        if !columns.showsDevice {
                            showsDeviceGuide = true
                        }
                    },
                    onCommand: onEditorCommand
                )
                .frame(maxWidth: .infinity)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), ignoresSafeAreaEdges: .top)
    }

    private var chatGPTMissingNotice: some View {
        Label(L10n.tr("未安装"), systemImage: "app.dashed")
            .font(.callout.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func refreshChatGPTInstallation() {
        chatGPTURL = AgentRunner.appURL(.chatGPT)
    }

    private func locateKey(_ id: String) {
        model.selectSlot(id)
        guideSelection = .key(id)
    }
}
