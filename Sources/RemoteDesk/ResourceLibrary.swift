import CryptoKit
import Foundation
import Observation

struct RemoteListing: Codable, Identifiable {
    let id: String
    let release: String
    let name: LocalizedText
    let summary: LocalizedText
    let brand: RemoteBrand?
    let preview: String?
    let package: String
    let packageSHA256: String
}

struct SubscriptionCatalog: Codable {
    let formatVersion: Int
    let id: String
    let name: LocalizedText
    let models: [RemoteListing]

    func validate(from url: URL) throws {
        guard formatVersion == 2, Self.validID(id), name.isValid, !name.isLegacy, models.count <= 1000,
              Set(models.map(\.id)).count == models.count else {
            throw RemotePackageError.invalid(L10n.tr("订阅源目录格式无效。"))
        }
        for model in models {
            guard Self.validID(model.id), Self.validRelease(model.release), model.name.isValid,
                  model.summary.isValid, !model.name.isLegacy, !model.summary.isLegacy, !model.package.isEmpty,
                  model.packageSHA256.range(of: "^[a-fA-F0-9]{64}$", options: .regularExpression) != nil,
                  model.brand.map({ Self.validID($0.id) && $0.name.isValid && !$0.name.isLegacy }) ?? true else {
                throw RemotePackageError.invalid(L10n.tr("订阅源中的遥控器信息无效。"))
            }
            _ = try ResourceLibrary.resolve(model.package, against: url)
            if let preview = model.preview {
                _ = try ResourceLibrary.resolve(preview, against: url)
            }
            if let logo = model.brand?.logo {
                _ = try ResourceLibrary.resolve(logo, against: url)
            }
        }
    }

    static func validID(_ value: String) -> Bool {
        value.range(of: "^[a-z0-9][a-z0-9-]{0,62}$", options: .regularExpression) != nil
    }

    static func validRelease(_ value: String) -> Bool {
        (try? PackageVersion(value)) != nil
    }
}

struct RemoteSubscription: Codable, Identifiable {
    let id: String
    var url: URL
    var catalog: SubscriptionCatalog?
    var refreshedAt: Date?
    var customName: String?
    var title: String {
        customName ?? (isDefault ? L10n.tr("官方资源库") : catalog?.name.resolve() ?? url.host ?? url.absoluteString)
    }

    var isDefault: Bool {
        url == ResourceLibrary.officialURL
    }

    private enum CodingKeys: String, CodingKey {
        case id, url, catalog, refreshedAt, customName
    }
}

extension RemoteSubscription {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        url = try container.decode(URL.self, forKey: .url)
        customName = try container.decodeIfPresent(String.self, forKey: .customName)
        // Catalogs are replaceable. A malformed cached response must not discard subscription settings.
        if let stored = try? container.decode(SubscriptionCatalog.self, forKey: .catalog),
           (try? stored.validate(from: url)) != nil {
            catalog = stored
            refreshedAt = try? container.decode(Date.self, forKey: .refreshedAt)
        }
    }
}

/// Catalog identity is scoped by a locally assigned subscription ID, never by untrusted remote IDs.
@MainActor @Observable
final class ResourceLibrary {
    private static let maxPersistedBytes = 8 * 1024 * 1024
    private static let maxCustomSources = 50
    nonisolated static let officialURL =
        URL(string: "https://raw.githubusercontent.com/szhjia/infinite-remote-hub/main/catalog.json")!
    private static var defaultSource: RemoteSubscription {
        .init(id: sourceID(for: officialURL), url: officialURL)
    }

    private(set) var sources: [RemoteSubscription] = [ResourceLibrary.defaultSource]
    private(set) var installing: Set<String> = []
    private(set) var errors: [String: String] = [:]
    private(set) var storageError: String?
    private var refreshTasks: [String: Task<Void, Never>] = [:]
    private var canSave = true
    private let directory: URL
    private let session: URLSession

    var refreshing: Set<String> {
        Set(refreshTasks.keys)
    }

    init(directory: URL, session: URLSession = .shared) {
        self.directory = directory
        self.session = session
        let file = directory.appending(path: "subscriptions.json")
        do {
            let data = try Data(contentsOf: file)
            guard data.count <= Self.maxPersistedBytes else { throw CocoaError(.fileReadCorruptFile) }
            let saved = try JSONDecoder().decode([RemoteSubscription].self, from: data)
            let custom = saved.filter { !$0.isDefault }
            guard custom.count <= Self.maxCustomSources, saved.count <= Self.maxCustomSources + 1,
                  Set(saved.map(\.id)).count == saved.count,
                  Set(saved.map(\.url)).count == saved.count else { throw CocoaError(.fileReadCorruptFile) }
            for source in saved {
                guard Self.allowed(source.url),
                      source.id == Self.sourceID(for: source.url) else { throw CocoaError(.fileReadCorruptFile) }
            }
            sources = [saved.first(where: \.isDefault) ?? Self.defaultSource] + custom
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // Keep the built-in source when there is no saved list yet.
        } catch {
            canSave = false
            storageError = L10n.tr("无法读取订阅设置，原文件已保留。")
        }
    }

    @discardableResult
    func addSource(_ input: String, name: String = "") throws -> String {
        guard sources.count - 1 < Self.maxCustomSources else {
            throw RemotePackageError.invalid(L10n.tr("订阅源数量已达上限。"))
        }
        let url = try validatedSourceURL(input)
        let id = Self.sourceID(for: url)
        let source = RemoteSubscription(id: id, url: url, customName: Self.customName(name))
        try persist(sources + [source])
        sources.append(source)
        return id
    }

    func updateSource(_ id: String, url input: String, name: String? = nil) throws -> String {
        let index = try sourceIndex(id)
        let url = try validatedSourceURL(input, excluding: id)
        let source = sources[index]
        var replacement = source
        if source.url != url {
            _ = try mutableSourceIndex(id)
            // A new endpoint must not inherit the old endpoint's cache or installed packages.
            replacement = RemoteSubscription(id: Self.sourceID(for: url), url: url, customName: source.customName)
        }
        if let name {
            replacement.customName = Self.customName(name)
        }
        if replacement.id == id, replacement.customName == source.customName {
            return id
        }
        var next = sources
        next[index] = replacement
        try persist(next)
        sources = next
        if replacement.id != id {
            clearErrors(for: id)
        }
        return replacement.id
    }

    func removeSource(_ id: String) throws {
        let index = try mutableSourceIndex(id)
        var remaining = sources
        remaining.remove(at: index)
        try persist(remaining)
        sources = remaining
        clearErrors(for: id)
    }

    private func sourceIndex(_ id: String) throws -> Int {
        guard let index = sources.firstIndex(where: { $0.id == id }) else {
            throw RemotePackageError.invalid(L10n.tr("找不到此订阅源。"))
        }
        return index
    }

    private func mutableSourceIndex(_ id: String) throws -> Int {
        let index = try sourceIndex(id)
        guard !sources[index].isDefault else {
            throw RemotePackageError.invalid(L10n.tr("默认订阅源的地址不能修改，且不能移除。"))
        }
        guard !refreshing.contains(id), !installing.contains(where: { $0.hasPrefix(id + ":") }) else {
            throw RemotePackageError.invalid(L10n.tr("请等待当前下载完成。"))
        }
        return index
    }

    private static func customName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private func validatedSourceURL(_ input: String, excluding id: String? = nil) throws -> URL {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              Self.allowed(url) else { throw RemotePackageError.invalid(L10n.tr("请输入 HTTPS 订阅目录地址。")) }
        guard !sources.contains(where: { $0.id != id && $0.url == url }) else {
            throw RemotePackageError.invalid(L10n.tr("此订阅源已存在。"))
        }
        return url
    }

    private func clearErrors(for id: String) {
        errors = errors.filter { $0.key != id && !$0.key.hasPrefix(id + ":") }
    }

    func refreshAll() async {
        for id in sources.map(\.id) {
            guard !Task.isCancelled else { return }
            await refresh(id)
        }
    }

    func refresh(_ id: String) async {
        guard !Task.isCancelled else { return }
        if let task = refreshTasks[id] {
            await task.value
            return
        }
        guard let url = sources.first(where: { $0.id == id })?.url else { return }
        // The library owns the refresh so callers share one result, even if one stops using it.
        let task = Task { await refreshCatalog(id, from: url) }
        refreshTasks[id] = task
        await task.value
    }

    private func refreshCatalog(_ id: String, from url: URL) async {
        defer { refreshTasks[id] = nil }
        do {
            let data = try await Self.fetch(url, limit: 2 * 1024 * 1024, session: session)
            let catalog = try JSONDecoder().decode(SubscriptionCatalog.self, from: data)
            try catalog.validate(from: url)
            guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
            sources[index].catalog = catalog
            sources[index].refreshedAt = .now
            errors[id] = nil
            // A validated response is usable this session even when the offline snapshot cannot be saved.
            try? persist(sources)
        } catch {
            errors[id] = error.localizedDescription
        }
    }

    func install(_ listing: RemoteListing, from source: RemoteSubscription, into model: RemoteModel) async {
        let key = source.id + ":" + listing.id
        guard installing.isEmpty, sources.contains(where: { $0.id == source.id }) else { return }
        installing.insert(key)
        defer { installing.remove(key) }
        do {
            let (verifiedListing, data) = try await verifiedPackage(listing, from: source)
            try await model.installResourcePackage(
                .download(data, modelID: verifiedListing.id, release: verifiedListing.release),
                sourceID: source.id
            )
            errors[key] = nil
        } catch {
            errors[key] = error.localizedDescription
        }
    }

    private func verifiedPackage(
        _ listing: RemoteListing,
        from source: RemoteSubscription
    ) async throws -> (RemoteListing, Data) {
        if let data = try await downloadMatchingHash(listing, from: source) {
            return (listing, data)
        }
        // Older sources published successive releases at the same URL. Only retry a newer listing from this source.
        try Task.checkCancellation()
        await refresh(source.id)
        try Task.checkCancellation()
        let currentRelease = try PackageVersion(listing.release)
        guard let fresh = sources.first(where: { $0.id == source.id })?.catalog?.models.first(where: {
                  $0.id == listing.id
              }), try PackageVersion(fresh.release) > currentRelease,
              let data = try await downloadMatchingHash(fresh, from: source) else {
            throw RemotePackageError.invalid(L10n.tr("资源包校验失败，请刷新订阅源后重试。"))
        }
        return (fresh, data)
    }

    private func downloadMatchingHash(_ listing: RemoteListing, from source: RemoteSubscription) async throws -> Data? {
        let url = try Self.resolve(listing.package, against: source.url)
        let data = try await Self.fetch(url, limit: 32 * 1024 * 1024, session: session)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return hash == listing.packageSHA256.lowercased() ? data : nil
    }

    func previewURL(_ listing: RemoteListing, source: RemoteSubscription) -> URL? {
        listing.preview.flatMap { try? Self.resolve($0, against: source.url) }
    }

    func brandLogoURL(_ listing: RemoteListing, source: RemoteSubscription) -> URL? {
        listing.brand?.logo.flatMap { try? Self.resolve($0, against: source.url) }
    }

    private func persist(_ value: [RemoteSubscription]) throws {
        guard canSave else { throw RemotePackageError.invalid(L10n.tr("无法读取订阅设置，原文件已保留。")) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try persistedSnapshot(value)
        try data.write(to: directory.appending(path: "subscriptions.json"), options: .atomic)
        storageError = nil
    }

    private func persistedSnapshot(_ value: [RemoteSubscription]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var records = try value.map { source in
            try encoder.encode(RemoteSubscription(id: source.id, url: source.url, customName: source.customName))
        }
        var byteCount = 2 + max(0, records.count - 1) + records.reduce(0) { $0 + $1.count }
        guard byteCount <= Self.maxPersistedBytes else {
            throw RemotePackageError.invalid(L10n.tr("订阅源设置超过大小限制。"))
        }
        // Always keep every setting. Use the remaining bytes for the most recently refreshed catalogs.
        let recent = value.indices.filter { value[$0].catalog != nil }.sorted {
            (value[$0].refreshedAt ?? .distantPast) > (value[$1].refreshedAt ?? .distantPast)
        }
        for index in recent {
            let cached = try encoder.encode(value[index])
            let additionalBytes = cached.count - records[index].count
            guard byteCount + additionalBytes <= Self.maxPersistedBytes else { continue }
            records[index] = cached
            byteCount += additionalBytes
        }
        var snapshot = Data(capacity: byteCount)
        snapshot.append(UInt8(ascii: "["))
        for (index, record) in records.enumerated() {
            if index > 0 {
                snapshot.append(UInt8(ascii: ","))
            }
            snapshot.append(record)
        }
        snapshot.append(UInt8(ascii: "]"))
        return snapshot
    }

    nonisolated static func sourceID(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func allowed(_ url: URL) -> Bool {
        guard url.user == nil, url.password == nil, url.fragment == nil, let host = url.host,
              !host.isEmpty else { return false }
        return url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host))
    }

    nonisolated static func resolve(_ path: String, against base: URL) throws -> URL {
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL, allowed(url) else {
            throw RemotePackageError.invalid(L10n.tr("订阅资源地址必须使用 HTTPS。"))
        }
        return url
    }

    nonisolated static func fetch(_ url: URL, limit: Int, session: URLSession) async throws -> Data {
        guard allowed(url) else { throw URLError(.unsupportedURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (bytes, response) = try await session.bytes(for: request, delegate: SubscriptionRedirectPolicy())
        guard let response = response as? HTTPURLResponse, (200 ... 299).contains(response.statusCode),
              let finalURL = response.url, allowed(finalURL) else { throw URLError(.badServerResponse) }
        guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            if data.count >= limit {
                throw URLError(.dataLengthExceedsMaximum)
            }
            data.append(byte)
            if data.count % 65536 == 0 {
                try Task.checkCancellation()
            }
        }
        return data
    }
}

private final class SubscriptionRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(request.url.map(ResourceLibrary.allowed) == true ? request : nil)
    }
}
