import Compression
import Foundation

/// ZIP reader restricted to one flat model folder. Header, bounded DEFLATE, and CRC
/// validation happens before any package is exposed to the caller.
enum PackageArchive {
    static func extract(_ url: URL, to directory: URL) throws -> URL {
        let files = FileManager.default
        let archive = try PackageArchiveReader(contentsOf: url)
        let entries = try archive.entries()
        guard let root = entries.first?.path.split(separator: "/").first.map(String.init) else {
            throw invalid(L10n.tr("ZIP 资源包为空。"))
        }
        try prepareDestination(directory)
        let workspace = directory.appending(path: ".extract-\(UUID().uuidString)", directoryHint: .isDirectory)
        try createPrivateDirectory(at: workspace)
        defer { try? files.removeItem(at: workspace) }
        let output = workspace.appending(path: "contents", directoryHint: .isDirectory)
        try createPrivateDirectory(at: output)
        try createPrivateDirectory(at: output.appending(path: root))
        for entry in entries where !entry.isDirectory {
            let compressed = archive.compressedBytes(for: entry)
            let expanded = try decode(compressed, method: entry.method, expected: entry.expanded)
            guard crc32(expanded) == entry.crc else { throw invalid(L10n.tr("ZIP 文件校验和不匹配。")) }
            try expanded.write(to: output.appending(path: entry.path), options: .atomic)
        }
        let expected = try verifyEntries(entries, in: output, root: root)
        try verifyContents(of: output, expected: expected)
        let result = directory.appending(path: root, directoryHint: .isDirectory)
        try files.moveItem(at: output.appending(path: root), to: result)
        return result
    }

    private static func createPrivateDirectory(at url: URL, withIntermediateDirectories: Bool = false) throws {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: withIntermediateDirectories,
            attributes: [.posixPermissions: 0o700]
        )
    }

    private static func prepareDestination(_ directory: URL) throws {
        let files = FileManager.default
        if files.fileExists(atPath: directory.path) {
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true,
                  try files.contentsOfDirectory(atPath: directory.path).isEmpty else {
                throw invalid(L10n.tr("解压目标文件夹必须为空。"))
            }
        } else {
            try createPrivateDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    private static func verifyEntries(
        _ entries: [PackageArchiveReader.Entry],
        in output: URL,
        root: String
    ) throws -> Set<String> {
        var expected: Set<String> = [root]
        for entry in entries {
            let path = entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
            expected.insert(path.precomposedStringWithCanonicalMapping)
            let file = output.appending(path: path)
            let properties: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
            let values = try file.resourceValues(forKeys: properties)
            guard values.isSymbolicLink != true else { throw invalid(L10n.tr("ZIP 资源包包含链接文件。")) }
            if entry.isDirectory {
                guard values.isDirectory == true else { throw invalid(L10n.tr("ZIP 文件夹类型不匹配。")) }
            } else {
                guard values.isRegularFile == true,
                      values.fileSize == entry.expanded else { throw invalid(L10n.tr("ZIP 文件大小不匹配。")) }
                let bytes = try Data(contentsOf: file)
                guard bytes.count == entry.expanded,
                      crc32(bytes) == entry.crc else { throw invalid(L10n.tr("ZIP 文件校验和不匹配。")) }
            }
        }
        return expected
    }

    private static func verifyContents(of output: URL, expected: Set<String>) throws {
        guard let enumerator = FileManager.default.enumerator(
            at: output,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            throw invalid(L10n.tr("无法检查 ZIP 解压后的内容。"))
        }
        // Foundation's enumerator can return canonical /private/var paths even
        // when the requested URL uses /var. Compare filesystem components rather
        // than slicing one path using the length of a different representation.
        let outputComponents = output.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        var actual = Set<String>()
        for case let item as URL in enumerator {
            guard try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw invalid(L10n.tr("ZIP 资源包包含链接文件。"))
            }
            let components = item.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            guard components.count > outputComponents.count,
                  Array(components.prefix(outputComponents.count)) == outputComponents else {
                throw invalid(L10n.tr("ZIP 解压后出现了未声明的文件。"))
            }
            let relative = components.dropFirst(outputComponents.count).joined(separator: "/")
                .precomposedStringWithCanonicalMapping
            guard expected.contains(relative) else { throw invalid(L10n.tr("ZIP 解压后出现了未声明的文件。")) }
            actual.insert(relative)
        }
        guard actual == expected else { throw invalid(L10n.tr("ZIP 解压不完整。")) }
    }

    private static func decode(_ data: Data, method: UInt16, expected: Int) throws -> Data {
        if method == 0 {
            guard data.count == expected else { throw invalid(L10n.tr("未压缩的 ZIP 条目大小不匹配。")) }
            return data
        }
        // ZIP method 8 is raw DEFLATE, the format consumed by COMPRESSION_ZLIB.
        // One spare output byte detects streams whose real size exceeds their headers.
        let capacity = expected + 1
        var output = [UInt8](repeating: 0, count: capacity)
        return try data.withUnsafeBytes { source in
            try output.withUnsafeMutableBytes { destination in
                guard let src = source.bindMemory(to: UInt8.self).baseAddress,
                      let dst = destination.bindMemory(to: UInt8.self).baseAddress else {
                    throw invalid(L10n.tr("DEFLATE 数据流为空。"))
                }
                // The SDK imports these buffer fields as nonoptional pointers. Keep
                // initialization, processing, and destruction within their lifetimes.
                var stream = compression_stream(
                    dst_ptr: dst,
                    dst_size: capacity,
                    src_ptr: src,
                    src_size: data.count,
                    state: nil
                )
                guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) ==
                    COMPRESSION_STATUS_OK else {
                    throw invalid(L10n.tr("无法初始化 ZIP 解压。"))
                }
                defer { compression_stream_destroy(&stream) }
                // compression_stream_init clears the caller-managed buffer fields.
                stream.src_ptr = src
                stream.src_size = data.count
                stream.dst_ptr = dst
                stream.dst_size = capacity
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                guard status == COMPRESSION_STATUS_END, stream.src_size == 0, stream.dst_size == 1 else {
                    throw invalid(L10n.tr("ZIP 数据流超过声明的大小或已损坏。"))
                }
                return Data(bytes: dst, count: expected)
            }
        }
    }

    private static let crcTable: [UInt32] = (0 ..< 256).map { value in
        var crc = UInt32(value)
        for _ in 0 ..< 8 {
            crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xEDB8_8320)
        }
        return crc
    }

    private static func crc32(_ data: Data) -> UInt32 {
        let table = crcTable
        return data.withUnsafeBytes { bytes in
            var crc = UInt32.max
            for byte in bytes {
                crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
            return crc ^ UInt32.max
        }
    }

    private static func invalid(_ message: String) -> RemotePackageError {
        .invalid(message)
    }
}
