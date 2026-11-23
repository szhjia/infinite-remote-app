import SwiftUI

enum AppSettingsPane: String, CaseIterable, Identifiable {
    case permissions, sources, media
    var id: Self {
        self
    }

    var title: String {
        switch self {
        case .permissions: L10n.tr("权限与引导")
        case .sources: L10n.tr("订阅源")
        case .media: L10n.tr("多媒体")
        }
    }
}

struct AppSettingsView: View {
    let model: RemoteModel
    let library: ResourceLibrary
    let mediaSettings: MediaSettings
    @Binding var pane: AppSettingsPane
    let showSetup: () -> Void
    let previewMedia: ShowMediaPreview
    @State private var showsVoiceSetup = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Picker(L10n.tr("设置"), selection: $pane) {
                ForEach(AppSettingsPane.allCases) { pane in Text(pane.title).tag(pane) }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            .padding(14)
            Divider()
            switch pane {
            case .sources:
                SubscriptionSourcesView(library: library)
                    .padding(18)
            case .media:
                MediaSettingsView(settings: mediaSettings, preview: previewMedia)
                    .padding(18)
            case .permissions:
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        permissionsPane
                        Text(L10n.tr("语言跟随系统设置，支持中文和英语，其他语言使用英语。"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .sheet(isPresented: $showsVoiceSetup) {
            VStack(alignment: .leading, spacing: 18) {
                Text(L10n.tr("设置遥控器麦克风")).font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                SetupVoiceStep(model: model)
                HStack {
                    Spacer()
                    Button(L10n.tr("完成")) { showsVoiceSetup = false }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 520)
        }
    }

    private var permissionsPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(SetupStage.permissions.title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            PermissionChecklist(model: model)
            if model.shortcutsNeedRestart {
                Label(L10n.tr("请退出并重新打开无限遥控器，以启用快捷键。"), systemImage: "arrow.clockwise")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button(L10n.tr("重新检查"), action: model.refreshPermissions)
                Spacer()
                if model.showsRemoteMicrophoneStatus {
                    Button(L10n.tr("设置遥控器麦克风…")) { showsVoiceSetup = true }
                }
                Button(L10n.tr("重新打开使用引导")) {
                    dismiss()
                    showSetup()
                }
            }
        }
    }
}

private struct SubscriptionSourcesView: View {
    let library: ResourceLibrary
    @State private var selection: RemoteSubscription.ID?
    @State private var editor: SourceEditorRequest?
    @State private var actionError: String?

    private var selected: RemoteSubscription? {
        library.sources.first { $0.id == selection }
    }

    private var canRefresh: Bool {
        guard let selected else { return false }
        return !library.refreshing.contains(selected.id)
    }

    private var canRemove: Bool {
        guard let selected else { return false }
        return !selected.isDefault && canRefresh && library.installing.isEmpty && library.storageError == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Table(library.sources, selection: $selection) {
                TableColumn(L10n.tr("名称")) { source in
                    HStack(spacing: 6) {
                        Text(source.title).lineLimit(1).help(source.title)
                        if source.isDefault {
                            Text(L10n.tr("默认")).font(.caption).foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }
                }
                .width(min: 180, ideal: 210)
                TableColumn(L10n.tr("目录地址")) { source in
                    HStack {
                        Text(source.url.absoluteString)
                            .lineLimit(1).truncationMode(.middle)
                            .help(source.url.absoluteString)
                        Spacer(minLength: 0)
                        if library.refreshing.contains(source.id) {
                            ProgressView().controlSize(.small)
                                .accessibilityLabel(L10n.tr("正在刷新订阅源…"))
                        } else if let message = library.errors[source.id] {
                            Image(systemName: "exclamationmark.circle")
                                .foregroundStyle(.red).help(message).accessibilityLabel(message)
                        }
                    }
                }
                .width(min: 210)
            }
            .accessibilityLabel(L10n.tr("订阅源"))
            HStack {
                Button(L10n.tr("添加订阅源")) { openEditor() }
                    .disabled(library.storageError != nil)
                Button(L10n.tr("编辑…")) {
                    if let selected {
                        openEditor(selected)
                    }
                }
                .disabled(selected == nil || library.storageError != nil)
                Button(L10n.tr("移除"), role: .destructive, action: removeSelected)
                    .disabled(!canRemove)
                Spacer()
                Button(L10n.tr("刷新")) {
                    if let selection {
                        Task { await library.refresh(selection) }
                    }
                }
                .disabled(!canRefresh)
            }
            if let message = actionError ?? library.storageError ?? selection.flatMap({ library.errors[$0] }) {
                Text(message).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .onAppear { selection = library.sources.first?.id }
        .onChange(of: selection) { actionError = nil }
        .sheet(item: $editor) { request in
            SubscriptionSourceEditor(source: request.source) { address, name in
                try saveSource(request.source, address: address, name: name)
            }
        }
    }

    private func openEditor(_ source: RemoteSubscription? = nil) {
        editor = SourceEditorRequest(source: source)
    }

    private func saveSource(_ source: RemoteSubscription?, address: String, name: String) throws {
        let id = try source.map { try library.updateSource($0.id, url: address, name: name) }
            ?? library.addSource(address, name: name)
        actionError = nil
        selection = id
        editor = nil
        if id != source?.id {
            Task { await library.refresh(id) }
        }
    }

    private func removeSelected() {
        guard let selection else { return }
        do {
            try library.removeSource(selection)
            self.selection = library.sources.first?.id
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
    }
}

private struct SourceEditorRequest: Identifiable {
    let id = UUID()
    let source: RemoteSubscription?
}

private struct SubscriptionSourceEditor: View {
    let source: RemoteSubscription?
    let save: (String, String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var address: String
    @State private var error: String?

    init(source: RemoteSubscription?, save: @escaping (String, String) throws -> Void) {
        self.source = source
        self.save = save
        _name = State(initialValue: source?.customName ?? "")
        _address = State(initialValue: source?.url.absoluteString ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr(source == nil ? "添加订阅源" : "编辑订阅源")).font(.headline)
            Form {
                TextField(L10n.tr("名称"), text: $name, prompt: Text(L10n.tr("自动名称")))
                TextField(L10n.tr("目录地址"), text: $address, prompt: Text("https://…/catalog.json"))
                    .disabled(source?.isDefault == true)
            }
            .textFieldStyle(.roundedBorder)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button(L10n.tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("保存")) {
                    do { try save(address, name) } catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 450)
    }
}
