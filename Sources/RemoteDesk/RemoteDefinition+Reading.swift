import AppKit
import ImageIO
import RemoteCore
import UniformTypeIdentifiers

extension RemoteDefinition {
    struct ValidatedPackage: Sendable {
        let manifest: Manifest
        let layout: Layout
        let inputs: [InputRule]
        let artwork: CGImage
        let logo: CGImage?

        func definition(in folder: URL) -> RemoteDefinition {
            RemoteDefinition(
                manifest: manifest,
                layout: layout,
                inputs: inputs,
                front: folder.appending(path: manifest.front, directoryHint: .notDirectory),
                artwork: NSImage(cgImage: artwork, size: .zero),
                logo: logo.map { NSImage(cgImage: $0, size: .zero) }
            )
        }
    }

    static func read(_ folder: URL) throws -> Self {
        try validatePackage(in: folder).definition(in: folder)
    }

    static func readInstalled(_ folder: URL) throws -> Self {
        try validatePackage(in: folder, reloadingInstallation: true).definition(in: folder)
    }

    static func validatePackage(in folder: URL) throws -> ValidatedPackage {
        try validatePackage(in: folder, reloadingInstallation: false)
    }

    private static func validatePackage(in folder: URL, reloadingInstallation: Bool) throws -> ValidatedPackage {
        let files = try PackageFiles(in: folder)
        let decoder = JSONDecoder()
        if reloadingInstallation {
            // Earlier versions ignored extra behavior fields in installed packages.
            decoder.userInfo[RemoteBehavior.allowUnknownFields] = true
        }
        let manifest = try files.decode("manifest.json", as: Manifest.self, using: decoder)
        try manifest.validate(reloadingInstallation: reloadingInstallation)

        let layout = try files.decode("layout.json", as: Layout.self)
        let keyIDs = Set(layout.keys.map(\.id))
        try layout.validate(for: manifest, keyIDs: keyIDs)
        let inputs = try files.decode("inputs.json", as: [InputRule].self)
        try InputRule.validate(inputs, keyIDs: keyIDs)

        let front = try files.file(manifest.front, maxBytes: 16 * 1024 * 1024)
        let artwork = try files.png(at: front, invalidMessage: L10n.tr("机身图必须是尺寸与布局一致的 PNG。")) {
            $0 == layout.width && $1 == layout.height
        }
        let logo = try manifest.brand?.logo.map { name in
            let url = try files.file(name, maxBytes: 4 * 1024 * 1024)
            return try files.png(at: url, invalidMessage: L10n.tr("品牌标识必须是单张 PNG，每边不得超过 2048 像素。")) {
                (1 ... 2048).contains($0) && (1 ... 2048).contains($1)
            }
        }
        return ValidatedPackage(manifest: manifest, layout: layout, inputs: inputs, artwork: artwork, logo: logo)
    }
}

private struct PackageFiles {
    let folder: URL

    init(in folder: URL) throws {
        let directory = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard directory.isDirectory == true, directory.isSymbolicLink != true else {
            throw RemotePackageError.invalid(L10n.tr("型号包必须是本地文件夹。"))
        }
        self.folder = folder
    }

    func file(_ name: String, maxBytes: Int) throws -> URL {
        guard validPackageFilename(name) else {
            throw RemotePackageError.invalid(L10n.tr("资源必须是型号包中的文件名。"))
        }
        let url = folder.appending(path: name, directoryHint: .notDirectory)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (1 ... maxBytes).contains(size) else {
            throw RemotePackageError.invalid(L10n.format("文件无效或超过大小限制：%@", name))
        }
        return url
    }

    func decode<T: Decodable>(_ name: String, as type: T.Type, using decoder: JSONDecoder = JSONDecoder()) throws -> T {
        let url = try file(name, maxBytes: 256 * 1024)
        do {
            return try decoder.decode(type, from: Data(contentsOf: url))
        } catch {
            throw RemotePackageError.invalid(L10n.format("无法读取 %@ 的格式。", name))
        }
    }

    /// Images outlive the install staging directory. Own their bytes and eagerly decode before atomic moves.
    func png(
        at url: URL,
        invalidMessage: @autoclosure () -> String,
        matchesSize: (Int, Int) -> Bool
    ) throws -> CGImage {
        guard let source = try CGImageSourceCreateWithData(Data(contentsOf: url) as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              matchesSize(width, height),
              let bitmap = CGImageSourceCreateImageAtIndex(
                  source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
              ) else {
            throw RemotePackageError.invalid(invalidMessage())
        }
        return bitmap
    }
}

private extension RemoteDefinition.Manifest {
    func validate(reloadingInstallation: Bool) throws {
        guard [1, 2].contains(version), validPackageID(id), localizedName.isValid,
              !devices.isEmpty, Set(devices).count == devices.count,
              devices.allSatisfy({ (1 ... 65535).contains($0.vendor) && (1 ... 65535).contains($0.product) }),
              capabilities.allSatisfy({ capability in
                  let symbol = reloadingInstallation
                      ? capability.symbol : capability.symbol.trimmingCharacters(in: .whitespacesAndNewlines)
                  return validPackageID(capability.id) && capability.localizedName.isValid
                      && capability.localizedDescription.isValid && (capability.localizedStatus?.isValid ?? true)
                      && !symbol.isEmpty
              }), Set(capabilities.map(\.id)).count == capabilities.count else {
            throw RemotePackageError.invalid(L10n.tr("型号、协议版本、设备标识或硬件能力无效。"))
        }
        _ = try PackageVersion(release)
        for supportedSince in capabilities.compactMap(\.supportedSince) {
            _ = try PackageVersion(supportedSince)
        }
        if version == 2 {
            guard !localizedName.isLegacy, let summary = localizedSummary, summary.isValid, !summary.isLegacy,
                  let brand, validPackageID(brand.id), brand.name.isValid, !brand.name.isLegacy,
                  capabilities.allSatisfy({
                      !$0.localizedName.isLegacy && !$0.localizedDescription.isLegacy
                          && ($0.localizedStatus.map { !$0.isLegacy } ?? true)
                  }) else {
                throw RemotePackageError.invalid(L10n.tr("第 2 版资源包必须包含名称、简介和品牌的本地化文本及英语回退文本。"))
            }
        }
        if let brand {
            guard validPackageID(brand.id), brand.name.isValid else {
                throw RemotePackageError.invalid(L10n.tr("品牌信息无效。"))
            }
        }
        if let target {
            let identifierPattern = "\\A[A-Za-z0-9][A-Za-z0-9.-]+\\z"
            guard target.path == nil, target.bundleID.count <= 255,
                  target.bundleID.range(of: identifierPattern, options: .regularExpression) != nil else {
                throw RemotePackageError.invalid(L10n.tr("资源包中的目标应用必须使用应用标识符。"))
            }
        }
    }
}

private extension RemoteDefinition.Layout {
    func validate(for manifest: RemoteDefinition.Manifest, keyIDs: Set<String>) throws {
        let capabilities = Set(manifest.capabilities.map(\.id))
        guard (1 ... 4096).contains(width), (1 ... 4096).contains(height),
              (0 ..< width).contains(visible.originX), (0 ..< height).contains(visible.originY),
              (1 ... (width - visible.originX)).contains(visible.width),
              (1 ... (height - visible.originY)).contains(visible.height),
              (1 ... 128).contains(keys.count), keyIDs.count == keys.count,
              keys.allSatisfy({
                  validPackageID($0.id) && $0.localizedName.isValid
                      && (manifest.version == 1 || !$0.localizedName.isLegacy) && $0.shape.isInside(self)
                      && $0.actionSlots.dropFirst().allSatisfy { !keyIDs.contains($0) }
              }),
              anchors.allSatisfy({ capabilities.contains($0.capability) && $0.shape.isInside(self) }),
              Set(anchors.map(\.capability)).count == anchors.count else {
            throw RemotePackageError.invalid(L10n.tr("机身尺寸、按键或说明锚点无效。"))
        }
        let slots = Set(keys.flatMap(\.actionSlots))
        let retired = Set(manifest.retiredGestureSlots)
        let possibleGestures = Set(keys.flatMap { [$0.doubleSlot, $0.holdSlot] })
        guard retired.count == manifest.retiredGestureSlots.count,
              retired.isSubset(of: possibleGestures), retired.isDisjoint(with: slots) else {
            throw RemotePackageError.invalid(L10n.tr("停用的手势槽位无效。"))
        }
        let defaults = manifest.defaults
        guard defaults.keys.allSatisfy(slots.contains),
              defaults.values.allSatisfy({ $0.validPackageDefault(protocolVersion: manifest.version) }),
              manifest.behavior.isValid(keys: keyIDs), keys.allSatisfy({ key in
                  let variants = [defaults[key.doubleSlot], defaults[key.holdSlot]]
                  return !variants
                      .contains(.dictation) && (defaults[key.id] != .dictation || variants.allSatisfy { $0 == nil })
              }) else {
            throw RemotePackageError.invalid(L10n.tr("默认动作槽位、动作内容或行为按键无效。"))
        }
    }
}

private extension RemoteDefinition.InputRule {
    static func validate(_ inputs: [Self], keyIDs: Set<String>) throws {
        guard inputs.count <= 512, inputs.allSatisfy({
            keyIDs.contains($0.key) && [$0.collectionPage, $0.collectionUsage, $0.page, $0.usage]
                .allSatisfy { (0 ... 65535).contains($0) }
                && ($0.report.map { (0 ... 255).contains($0) } ?? true)
                && ($0.value != 0 || $0.isHat)
                && ($0.acceptsArray != true || $0.usage != 0)
        }) else {
            throw RemotePackageError.invalid(L10n.tr("输入规则引用了无效的按键或 HID 信号。"))
        }
        for (index, input) in inputs.enumerated()
            where inputs[..<index].contains(where: { $0.key != input.key && $0.overlaps(input) }) {
            throw RemotePackageError.invalid(L10n.tr("同一 HID 信号不能指向多个按键。"))
        }
    }
}
