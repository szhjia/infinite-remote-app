import Darwin
import Foundation
import RemoteCore

enum RemotePackageError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case let .invalid(message):
            message
        }
    }
}

struct RemoteCatalog {
    private(set) var models: [RemoteDefinition] = []
    private(set) var loadIssues: [String] = []
    private var owners: [String: String] = [:]
    let directory: URL

    enum InstallInput: Sendable {
        case local(URL)
        case download(Data, modelID: String, release: String)
    }

    struct PreparedInstallation: Sendable {
        fileprivate let transaction: URL
        fileprivate let staged: URL
        fileprivate let package: RemoteDefinition.ValidatedPackage
        fileprivate let owner: String

        func discard() {
            try? FileManager.default.removeItem(at: transaction)
        }
    }

    private struct Installation: Codable {
        let modelID: String
        let sourceID: String
        let release: String

        static let filename = ".installation.json"

        static func owner(of model: RemoteDefinition, in folder: URL) throws -> String {
            let metadata = folder.appending(path: filename)
            guard FileManager.default.fileExists(atPath: metadata.path) else {
                return "local" // Pre-v2 local folder installations have no ownership metadata.
            }
            let values = try metadata.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  (values.fileSize ?? Int.max) <= 4096 else {
                throw RemotePackageError.invalid(L10n.tr("安装元数据无效。"))
            }
            let installed = try JSONDecoder().decode(Self.self, from: Data(contentsOf: metadata))
            guard installed.modelID == model.id, installed.release == model.manifest.release,
                  !installed.sourceID.isEmpty else {
                throw RemotePackageError.invalid(L10n.tr("安装来源或版本不匹配。"))
            }
            return installed.sourceID
        }
    }

    init(directory: URL) {
        self.directory = directory
        let files = FileManager.default
        guard files.fileExists(atPath: directory.path) else { return }
        do {
            try Self.validateStorageDirectory(directory)
            let installed = try files.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles
            )
            for folder in installed.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                do {
                    let model = try RemoteDefinition.readInstalled(folder)
                    guard model.id == folder.lastPathComponent else {
                        throw RemotePackageError.invalid(L10n.tr("安装文件夹与型号标识不匹配。"))
                    }
                    try validateDeviceConflicts(model)
                    let owner = try Installation.owner(of: model, in: folder)
                    models.append(model)
                    owners[model.id] = owner
                } catch { loadIssues.append("\(folder.lastPathComponent): \(error.localizedDescription)") }
            }
        } catch { loadIssues.append(error.localizedDescription) }
    }

    func model(for device: DeviceID) -> RemoteDefinition? {
        models.first { $0.manifest.devices.contains(.init(device)) }
    }

    func owner(of modelID: String) -> String? {
        owners[modelID]
    }

    mutating func install(
        _ source: URL,
        sourceID: String? = nil,
        configuredSlotsByModel: [String: Set<String>]? = nil
    ) throws -> RemoteDefinition {
        let prepared = try Self.prepare(.local(source), in: directory, sourceID: sourceID)
        defer { prepared.discard() }
        return try install(prepared, configuredSlotsByModel: configuredSlotsByModel)
    }

    static func prepare(
        _ input: InstallInput,
        in directory: URL,
        sourceID: String?
    ) throws -> PreparedInstallation {
        try Task.checkCancellation()
        let owner = sourceID ?? "local"
        guard !owner.isEmpty, owner.count <= 1024 else { throw RemotePackageError.invalid(L10n.tr("资源包来源标识无效。")) }
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try validateStorageDirectory(directory)
        let transaction = directory.appending(path: ".install-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(
            at: transaction,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        do {
            let staged = transaction.appending(path: "candidate", directoryHint: .isDirectory)
            let package: RemoteDefinition.ValidatedPackage
            switch input {
            case let .local(source):
                package = try stage(source, at: staged, in: transaction)
            case let .download(data, modelID, release):
                let archive = transaction.appending(path: "download.zip")
                defer { try? files.removeItem(at: archive) }
                try data.write(to: archive)
                package = try stage(archive, at: staged, in: transaction)
                guard package.manifest.id == modelID, package.manifest.release == release else {
                    throw RemotePackageError.invalid(L10n.tr("资源包与订阅目录中的型号或版本不一致。"))
                }
            }
            try Task.checkCancellation()
            return PreparedInstallation(transaction: transaction, staged: staged, package: package, owner: owner)
        } catch {
            try? files.removeItem(at: transaction)
            throw error
        }
    }

    mutating func install(
        _ prepared: PreparedInstallation,
        configuredSlotsByModel: [String: Set<String>]?
    ) throws -> RemoteDefinition {
        try Self.validateStorageDirectory(directory)
        let destination = directory.appending(path: prepared.package.manifest.id, directoryHint: .isDirectory)
        let candidate = prepared.package.definition(in: destination)
        let owner = prepared.owner
        try validateDeviceConflicts(candidate)
        let existing = models.first { $0.id == candidate.id }
        if let existing {
            try validateUpdate(candidate, replacing: existing, owner: owner)
        }
        try validateRetiredSlots(of: candidate, configuredSlotsByModel: configuredSlotsByModel)
        let destinationExists = FileManager.default.fileExists(atPath: destination.path)
        guard !destinationExists || existing != nil else {
            throw RemotePackageError.invalid(L10n.tr("此型号标识已被无法读取的安装占用。"))
        }
        let metadata = Installation(modelID: candidate.id, sourceID: owner, release: candidate.manifest.release)
        try JSONEncoder().encode(metadata).write(
            to: prepared.staged.appending(path: Installation.filename), options: .atomic
        )
        try publish(prepared.staged, to: destination, replacing: destinationExists)
        models.removeAll { $0.id == candidate.id }
        models.append(candidate)
        models.sort { $0.id < $1.id }
        owners[candidate.id] = owner
        return candidate
    }

    private static func validateStorageDirectory(_ directory: URL) throws {
        let storage = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard storage.isDirectory == true, storage.isSymbolicLink != true else {
            throw RemotePackageError.invalid(L10n.tr("已安装型号的存储位置不是普通文件夹。"))
        }
    }

    private static func stage(
        _ source: URL,
        at staged: URL,
        in transaction: URL
    ) throws -> RemoteDefinition.ValidatedPackage {
        let sourceValues = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey])
        guard sourceValues.isSymbolicLink != true else {
            throw RemotePackageError.invalid(L10n.tr("资源包不支持链接文件。"))
        }
        let package: URL
        let extracted = transaction.appending(path: "archive", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: extracted) }
        if sourceValues.isDirectory == true {
            package = source
        } else if sourceValues.isRegularFile == true {
            package = try PackageArchive.extract(source, to: extracted)
        } else {
            throw RemotePackageError.invalid(L10n.tr("请导入型号文件夹或 ZIP 资源包。"))
        }
        // Copy only regular, package-local files to an isolated snapshot. Supplied ownership metadata is ignored.
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)
        try copyFiles(from: package, to: staged)
        let candidate = try RemoteDefinition.validatePackage(in: staged)
        if sourceValues.isRegularFile == true, package.lastPathComponent != candidate.manifest.id {
            throw RemotePackageError.invalid(L10n.tr("安装文件夹与型号标识不匹配。"))
        }
        return candidate
    }

    private static func copyFiles(from package: URL, to staged: URL) throws {
        let entries = try FileManager.default.contentsOfDirectory(
            at: package,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        )
        guard entries.count <= 256 else { throw RemotePackageError.invalid(L10n.tr("资源包中的文件过多。")) }
        var total = 0
        var names = Set<String>()
        for entry in entries where entry.lastPathComponent != Installation.filename {
            try Task.checkCancellation()
            let name = entry.lastPathComponent
            let normalized = name.precomposedStringWithCanonicalMapping.lowercased()
            let values = try entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard validPackageFilename(name), names.insert(normalized).inserted,
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, (1 ... 16 * 1024 * 1024).contains(size) else {
                throw RemotePackageError.invalid(L10n.tr("资源包包含无效文件或链接。"))
            }
            total += size
            guard total <= 64 * 1024 * 1024 else { throw RemotePackageError.invalid(L10n.tr("解压后的资源包超过大小限制。")) }
            let data = try Data(contentsOf: entry, options: [.mappedIfSafe])
            guard data.count == size else { throw RemotePackageError.invalid(L10n.tr("资源包在复制期间发生了更改。")) }
            try data.write(to: staged.appending(path: name), options: .atomic)
        }
    }

    private func validateUpdate(
        _ candidate: RemoteDefinition,
        replacing existing: RemoteDefinition,
        owner: String
    ) throws {
        guard owners[candidate.id] == owner else { throw RemotePackageError.invalid(L10n.tr("此型号属于其他来源。")) }
        guard try PackageVersion(candidate.manifest.release) > PackageVersion(existing.manifest.release) else {
            throw RemotePackageError.invalid(L10n.tr("更新资源包的版本必须高于已安装版本。"))
        }
        let removed = existing.actionSlots.subtracting(candidate.actionSlots)
        guard removed.isSubset(of: candidate.manifest.retiredGestureSlots) else {
            throw RemotePackageError.invalid(L10n.tr("此更新移除了现有动作槽位。"))
        }
    }

    private func validateRetiredSlots(
        of candidate: RemoteDefinition,
        configuredSlotsByModel: [String: Set<String>]?
    ) throws {
        let retired = candidate.manifest.retiredGestureSlots
        guard !retired.isEmpty else { return }
        guard let configuredSlotsByModel else {
            throw RemotePackageError.invalid(L10n.tr("无法核对已保存的配置，不能停用手势槽位。"))
        }
        guard (configuredSlotsByModel[candidate.id] ?? []).isDisjoint(with: retired) else {
            throw RemotePackageError.invalid(L10n.tr("此型号包将停用自定义配置中仍在使用的手势。请先清除对应绑定。"))
        }
    }

    private func publish(_ staged: URL, to destination: URL, replacing destinationExists: Bool) throws {
        if destinationExists {
            // macOS exchanges the two sibling directories in one filesystem operation.
            // The old installation remains at `staged` until the successful transaction is cleaned up.
            let result = staged.path.withCString { stagedPath in
                destination.path.withCString { destinationPath in
                    renameatx_np(AT_FDCWD, stagedPath, AT_FDCWD, destinationPath, UInt32(RENAME_SWAP))
                }
            }
            guard result == 0 else { throw CocoaError(.fileWriteUnknown) }
        } else {
            try FileManager.default.moveItem(at: staged, to: destination)
        }
    }

    private func validateDeviceConflicts(_ model: RemoteDefinition) throws {
        let devices = Set(model.manifest.devices)
        guard !models.contains(where: { $0.id != model.id && !devices.isDisjoint(with: $0.manifest.devices) }) else {
            throw RemotePackageError.invalid(L10n.tr("设备标识与已安装的型号冲突。"))
        }
    }
}
