import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct ResourceLibraryView: View {
    let model: RemoteModel
    let library: ResourceLibrary
    let openWorkspace: (String) -> Void
    @State private var query = ""
    @State private var selectedSource = ""
    @State private var importError: String?
    @State private var didLoad = false
    @State private var importing = false
    @State private var recentlyInstalledID: String?
    @FocusState private var searchFocused: Bool

    private var installedVersions: [String: String] {
        Dictionary(uniqueKeysWithValues: model.installedModels.map { ($0.id, $0.manifest.release) })
    }

    private var entries: [(RemoteSubscription, RemoteListing)] {
        library.sources.filter { selectedSource.isEmpty || $0.id == selectedSource }.flatMap { source in
            (source.catalog?.models ?? []).filter { listing in
                query.isEmpty || [
                    listing.name.resolve(),
                    listing.brand?.name.resolve() ?? "",
                    listing.summary.resolve()
                ]
                .contains { $0.localizedStandardContains(query) }
            }.map { (source, $0) }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            catalog(width: geometry.size.width)
        }
        .onChange(of: installedVersions) { previous, current in
            if let id = current.keys.sorted().first(where: { current[$0] != previous[$0] }) {
                recentlyInstalledID = id
            }
        }
        .onChange(of: library.sources.map(\.id)) { _, sourceIDs in
            if sourceIDs.count < 2 || !sourceIDs.contains(selectedSource) {
                selectedSource = ""
            }
        }
        .task {
            guard !didLoad else { return }
            didLoad = true
            for id in library.sources.filter({ $0.catalog == nil }).map(\.id) {
                await library.refresh(id)
            }
        }
    }

    private func catalog(width: CGFloat) -> some View {
        let results = entries
        let minimumGutter: CGFloat = 16
        let columns = max(1, Int((width - minimumGutter) / (ResourceCard.width + minimumGutter)))
        let gutter = max(0, (width - CGFloat(columns) * ResourceCard.width) / CGFloat(columns + 1))
        let gridWidth = CGFloat(columns) * ResourceCard.width + CGFloat(columns - 1) * gutter

        return VStack(alignment: .leading, spacing: 16) {
            libraryActions
            if let id = recentlyInstalledID,
               let definition = model.installedModels.first(where: { $0.id == id }) {
                HStack {
                    Label(L10n.format("已添加型号：%@", definition.manifest.name), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L10n.tr("打开工作台")) { openWorkspace(id) }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.hasConfigurationChanges && model.remoteDefinition.id != id)
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            if importing {
                ProgressView(L10n.tr("正在导入资源包…")).controlSize(.small)
            }
            if let error = importError {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
            if let error = library.storageError {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
            if let error = model.storageError {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
            ForEach(model.resourceLoadIssues, id: \.self) { issue in
                Text(issue).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
            sourceIssues
            ScrollView {
                if results.isEmpty, library.refreshing.isEmpty {
                    emptyResults.frame(maxWidth: .infinity).padding(40)
                }
                LazyVGrid(columns: Array(
                    repeating: GridItem(.fixed(ResourceCard.width), spacing: gutter),
                    count: columns
                ), alignment: .leading, spacing: 16) {
                    ForEach(results.map { LibraryEntry(source: $0.0, listing: $0.1) }) { entry in
                        resourceCard(entry.listing, source: entry.source)
                    }
                }
                .frame(width: gridWidth)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, gutter)
        .padding(.vertical, 24)
    }

    private var libraryActions: some View {
        HStack(spacing: 10) {
            searchField.frame(maxWidth: 270)
            Button { importPackage() } label: {
                Label(L10n.tr("导入 ZIP"), systemImage: "square.and.arrow.down")
            }
            .disabled(importing || !library.installing.isEmpty)
            Button {
                Task { await library.refreshAll() }
            } label: {
                Label(L10n.tr("刷新订阅源"), systemImage: "arrow.clockwise")
            }
            .disabled(library.sources.isEmpty || !library.refreshing.isEmpty)
            ZStack {
                Color.clear.accessibilityHidden(true)
                if !library.refreshing.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(L10n.tr("正在刷新订阅源…"))
                }
            }
            .frame(width: 16, height: 16)
            if library.sources.count > 1 {
                Picker(L10n.tr("筛选订阅源"), selection: $selectedSource) {
                    Text(L10n.tr("全部订阅源")).tag("")
                    ForEach(library.sources) { source in Text(source.title).tag(source.id) }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(L10n.tr("搜索遥控器或品牌"), text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("清除搜索"))
                .help(L10n.tr("清除搜索"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(
                    searchFocused ? Color.accentColor : Color(nsColor: .separatorColor),
                    lineWidth: searchFocused ? 2 : 1
                )
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var sourceIssues: some View {
        let failedSources = library.sources.filter { library.errors[$0.id] != nil }
        if !failedSources.isEmpty {
            DisclosureGroup(L10n.format("%@ 个订阅源刷新失败", failedSources.count.formatted())) {
                ForEach(failedSources) { source in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(source.title).font(.callout.bold())
                        Text(library.errors[source.id] ?? "").font(.caption).textSelection(.enabled)
                        if source.catalog != nil {
                            Text(L10n.tr("正在显示上次成功刷新的目录。")).font(.caption)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                }
            }
        }
    }

    private var emptyResults: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.stack.3d.up").font(.system(size: 34)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if !query.isEmpty {
                Text(L10n.tr("没有匹配的遥控器")).font(.headline)
                Button(L10n.tr("清除搜索")) { query = "" }
            } else if !selectedSource.isEmpty {
                Text(L10n.tr("此订阅源暂无可用资源")).font(.headline)
                Button(L10n.tr("查看全部订阅源")) { selectedSource = "" }
            } else if library.sources.isEmpty {
                Text(L10n.tr("尚未添加订阅源")).font(.headline)
                Text(L10n.tr("在「应用设置」的「订阅源」中添加。"))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if library.sources.allSatisfy({ $0.catalog == nil }) {
                Text(L10n.tr("未能载入资源目录")).font(.headline)
                Button(L10n.tr("刷新")) { Task { await library.refreshAll() } }
            } else {
                Text(L10n.tr("暂无可用资源")).font(.headline)
                Text(L10n.tr("刷新订阅源，或导入本地 ZIP 资源包。"))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
    }

    private func resourceCard(_ listing: RemoteListing, source: RemoteSubscription) -> some View {
        let installed = model.installedModels.first { $0.id == listing.id }
        let key = source.id + ":" + listing.id
        let own = installed == nil || model.installedOwner(of: listing.id) == source.id
        let update = installed
            .map { listing.release.compare($0.manifest.release, options: .numeric) == .orderedDescending } ?? false
        let localArtwork = own ? installed?.artwork : nil
        let localLogo = own && installed?.manifest.brand?.id == listing.brand?.id ? installed?.logo : nil
        return ResourceCard(
            listing: listing, sourceTitle: source.title,
            previewURL: library.previewURL(listing, source: source), localArtwork: localArtwork,
            brandLogoURL: library.brandLogoURL(listing, source: source), localLogo: localLogo,
            isInstalled: installed != nil, ownsInstallation: own, hasUpdate: update,
            isInstalling: library.installing.contains(key),
            canInstall: library.installing.isEmpty && !importing && !model.hasConfigurationChanges,
            canOpen: !model.hasConfigurationChanges || model.remoteDefinition.id == listing.id,
            error: library.errors[key]
        ) {
            Task { await library.install(listing, from: source, into: model) }
        } open: {
            openWorkspace(listing.id)
        }
    }

    private func importPackage() {
        guard !model.hasConfigurationChanges else {
            importError = L10n.tr("请先保存或放弃当前配置更改。")
            return
        }
        let panel = NSOpenPanel()
        panel.title = L10n.tr("导入遥控器资源包")
        panel.message = L10n.tr("选择 ZIP 资源包或已解压的型号文件夹。")
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.zip, .folder]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                try await model.installResourcePackage(from: url)
                importError = nil
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}

private struct ResourceCard: View {
    static let width: CGFloat = 344
    private static let previewHeight: CGFloat = 96
    private static let titleSize: CGFloat = 16
    private static let titleLineHeight: CGFloat = {
        let font = NSFont.systemFont(ofSize: titleSize, weight: .semibold)
        return ceil(font.ascender - font.descender + font.leading)
    }()

    let listing: RemoteListing
    let sourceTitle: String
    let previewURL: URL?
    let localArtwork: NSImage?
    let brandLogoURL: URL?
    let localLogo: NSImage?
    let isInstalled: Bool
    let ownsInstallation: Bool
    let hasUpdate: Bool
    let isInstalling: Bool
    let canInstall: Bool
    let canOpen: Bool
    let error: String?
    let install: () -> Void
    let open: () -> Void

    @State private var showsError = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                CatalogPreview(url: previewURL, fallback: localArtwork)
                    .frame(width: 52, height: Self.previewHeight, alignment: .top)
                VStack(alignment: .leading, spacing: 6) {
                    titleRow
                    Text(listing.summary.resolve())
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .help(listing.summary.resolve())
                    Text(sourceTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(sourceTitle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: Self.previewHeight, alignment: .top)
            .padding(.horizontal, 16)
            .frame(height: 116)
            footer
        }
        .frame(width: Self.width, height: 160)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var titleRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Text(listing.name.resolve())
                    .font(.system(size: Self.titleSize, weight: .semibold))
                    .lineLimit(1)
                    .help(listing.name.resolve())
                if let brand = listing.brand {
                    CatalogBrandMark(
                        url: brandLogoURL,
                        fallback: localLogo,
                        name: brand.name.resolve(),
                        height: Self.titleLineHeight
                    )
                }
            }
            Spacer(minLength: 0)
            Text(listing.release)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: 68, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)
                .help(listing.release)
        }
        .frame(height: Self.titleLineHeight)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if isInstalling {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(L10n.tr("正在添加遥控器…"))
            } else if isInstalled {
                Label {
                    Text(L10n.tr(ownsInstallation ? "已添加" : "已由其他来源安装"))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } icon: {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.green)
                }
                .font(.caption)
            }
            if let error {
                Button { showsError.toggle() } label: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(error)
                .help(error)
                .popover(isPresented: $showsError) {
                    Text(error).textSelection(.enabled).padding(14).frame(width: 280)
                }
            }
            Spacer(minLength: 4)
            if ownsInstallation, !isInstalled || hasUpdate {
                Button(L10n.tr(hasUpdate ? "更新" : "添加遥控器"), action: install)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canInstall)
            }
            if isInstalled {
                Button(action: open) {
                    HStack(spacing: 7) {
                        Text(L10n.tr("打开工作台"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(!canOpen)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.045))
    }
}

private struct LibraryEntry: Identifiable {
    let source: RemoteSubscription
    let listing: RemoteListing
    var id: String {
        source.id + ":" + listing.id
    }
}

struct CatalogPreview: View {
    let url: URL?
    var fallback: NSImage?
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image = image ?? fallback {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "appletvremote.gen4").resizable().scaledToFit().foregroundStyle(.tertiary)
            }
        }
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            let loaded = await CatalogImage.load(url, maxPixelSize: 280)
            if !Task.isCancelled {
                image = loaded
            }
        }
    }
}

private struct CatalogBrandMark: View {
    let url: URL?
    let fallback: NSImage?
    let name: String
    let height: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image = image ?? fallback {
                let aspect = image.size.width / max(image.size.height, 1)
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: min(56, height * aspect), height: height)
                    .fixedSize()
                    .accessibilityLabel(name)
                    .help(name)
            }
        }
        .task(id: url) {
            image = nil
            let loaded = await CatalogImage.load(url, maxPixelSize: 112)
            if !Task.isCancelled {
                image = loaded
            }
        }
    }
}

private enum CatalogImage {
    @MainActor static func load(_ url: URL?, maxPixelSize: Int) async -> NSImage? {
        guard let url,
              let data = try? await ResourceLibrary.fetch(url, limit: 4 * 1024 * 1024, session: .shared),
              !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1 ... 4096).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1 ... 4096).contains(height),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                  kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: bitmap, size: .zero)
    }
}
