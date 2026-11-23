import Foundation

/// Reads the central directory and reconciles every entry with the local headers in a single archive snapshot.
struct PackageArchiveReader {
    private static let maxArchive = 64 * 1024 * 1024
    private static let maxExpanded = 64 * 1024 * 1024
    private static let maxEntry = 16 * 1024 * 1024

    struct Entry {
        let path: String
        let isDirectory: Bool
        let crc: UInt32
        let expanded: Int
        let compressed: Int
        let localOffset: Int
        let flags: UInt16
        let method: UInt16
        let rawName: Data
        var payloadOffset: Int = 0
    }

    private struct Directory {
        let start: Int
        let end: Int
        let count: Int
    }

    private let data: Data

    init(contentsOf url: URL) throws {
        let source = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard source.isRegularFile == true, source.isSymbolicLink != true,
              let size = source.fileSize,
              (22 ... Self.maxArchive).contains(size) else {
            throw RemotePackageError.invalid(L10n.tr("ZIP 资源包无效或超过大小限制。"))
        }
        // Snapshot first: extraction must inspect exactly the bytes that passed preflight.
        data = try Data(contentsOf: url)
        guard data.count == size else { throw RemotePackageError.invalid(L10n.tr("ZIP 资源包在读取期间发生了更改。")) }
    }

    func compressedBytes(for entry: Entry) -> Data {
        data.subdata(in: entry.payloadOffset ..< (entry.payloadOffset + entry.compressed))
    }

    func entries() throws -> [Entry] {
        let directory = try centralDirectory()
        var cursor = directory.start
        var total = 0
        var entries: [Entry] = []
        var paths = PackageArchivePaths()
        for _ in 0 ..< directory.count {
            let record = try centralEntry(at: cursor, in: directory, paths: &paths)
            total += record.entry.expanded
            guard total <= Self.maxExpanded else {
                throw RemotePackageError.invalid(L10n.tr("ZIP 解压后的内容超过大小限制。"))
            }
            entries.append(record.entry)
            cursor = record.next
        }
        guard cursor == directory.end, entries.contains(where: { !$0.isDirectory }) else {
            throw RemotePackageError.invalid(L10n.tr("ZIP 中央目录大小无效。"))
        }
        var previousEnd = 0
        for index in entries.indices.sorted(by: { entries[$0].localOffset < entries[$1].localOffset }) {
            previousEnd = try readLocalHeader(for: &entries[index], at: previousEnd, before: directory.start)
        }
        guard previousEnd == directory.start else {
            throw RemotePackageError.invalid(L10n.tr("ZIP 包含隐藏或相互重叠的本地条目。"))
        }
        return entries
    }

    private func centralDirectory() throws -> Directory {
        // EOCD can occur in an archive comment: only a record ending at EOF is accepted.
        var end: Int?
        for offset in stride(from: data.count - 22, through: max(0, data.count - 65557), by: -1) {
            if try u32(offset) == 0x0605_4B50, try offset + 22 + Int(u16(offset + 20)) == data.count {
                end = offset
                break
            }
        }
        guard let end, try u16(end + 4) == 0, try u16(end + 6) == 0,
              try u16(end + 8) == u16(end + 10) else {
            throw RemotePackageError.invalid(L10n.tr("不支持分卷或 ZIP64 资源包。"))
        }
        let count = try Int(u16(end + 10))
        let centralSize = try Int(u32(end + 12))
        let centralStart = try Int(u32(end + 16))
        guard (1 ... 256).contains(count), centralStart <= end,
              centralSize == end - centralStart else { throw RemotePackageError.invalid(L10n.tr("ZIP 中央目录无效。")) }
        return Directory(start: centralStart, end: end, count: count)
    }

    private func centralEntry(
        at cursor: Int,
        in directory: Directory,
        paths: inout PackageArchivePaths
    ) throws -> (entry: Entry, next: Int) {
        guard cursor <= directory.end - 46, try u32(cursor) == 0x0201_4B50 else {
            throw RemotePackageError.invalid(L10n.tr("ZIP 中央目录条目无效。"))
        }
        let flags = try u16(cursor + 8)
        let method = try u16(cursor + 10)
        let crc = try u32(cursor + 16)
        let compressed = try Int(u32(cursor + 20))
        let expanded = try Int(u32(cursor + 24))
        let nameLength = try Int(u16(cursor + 28))
        let extraLength = try Int(u16(cursor + 30))
        let commentLength = try Int(u16(cursor + 32))
        let external = try u32(cursor + 38)
        let offset = try Int(u32(cursor + 42))
        guard try u16(cursor + 34) == 0, flags & ~UInt16(0x080E) == 0,
              method == 0 || method == 8, nameLength > 0,
              expanded <= Self.maxEntry, compressed <= Self.maxArchive,
              expanded <= max(1024, compressed * 1000), offset < directory.start else {
            throw RemotePackageError.invalid(L10n.tr("ZIP 条目已加密、不受支持或超过大小限制。"))
        }
        let next = cursor + 46 + nameLength + extraLength + commentLength
        guard next <= directory.end else { throw RemotePackageError.invalid(L10n.tr("ZIP 中央目录条目数据不完整。")) }
        let rawName = try bytes(cursor + 46, nameLength)
        let name = try paths.register(rawName)
        let isDirectory = name.hasSuffix("/")
        let mode = (external >> 16) & 0xFFFF
        let kind = mode & 0xF000
        guard kind == 0 || kind == (isDirectory ? 0x4000 : 0x8000),
              external & 0x400 == 0, external & 0x10 == 0 || isDirectory,
              !isDirectory || (expanded == 0 && compressed <= 16 && crc == 0) else {
            throw RemotePackageError.invalid(L10n.tr("ZIP 包含链接或特殊文件。"))
        }
        try validateExtra(bytes(cursor + 46 + nameLength, extraLength))
        let entry = Entry(
            path: name,
            isDirectory: isDirectory,
            crc: crc,
            expanded: expanded,
            compressed: compressed,
            localOffset: offset,
            flags: flags,
            method: method,
            rawName: rawName
        )
        return (entry, next)
    }

    private func readLocalHeader(
        for entry: inout Entry,
        at expectedOffset: Int,
        before directoryStart: Int
    ) throws -> Int {
        let offset = entry.localOffset
        guard offset == expectedOffset, offset <= directoryStart - 30, try u32(offset) == 0x0403_4B50,
              try u16(offset + 6) == entry.flags,
              try u16(offset + 8) == entry.method else {
            throw RemotePackageError.invalid(L10n.tr("ZIP 本地文件头存在冲突。"))
        }
        let nameLength = try Int(u16(offset + 26))
        let extraLength = try Int(u16(offset + 28))
        guard try bytes(offset + 30, nameLength) == entry.rawName else {
            throw RemotePackageError.invalid(L10n.tr("ZIP 本地文件名不匹配。"))
        }
        try validateExtra(bytes(offset + 30 + nameLength, extraLength))
        let start = offset + 30 + nameLength + extraLength
        entry.payloadOffset = start
        var payloadEnd = start + entry.compressed
        guard payloadEnd <= directoryStart else { throw RemotePackageError.invalid(L10n.tr("ZIP 条目与中央目录重叠。")) }
        let localCRC = try u32(offset + 14)
        let localCompressed = try Int(u32(offset + 18))
        let localExpanded = try Int(u32(offset + 22))
        if entry.flags & 8 == 0 {
            guard localCRC == entry.crc, localCompressed == entry.compressed, localExpanded == entry.expanded else {
                throw RemotePackageError.invalid(L10n.tr("ZIP 本地文件大小或校验和不匹配。"))
            }
        } else {
            guard localCRC == 0 || localCRC == entry.crc,
                  localCompressed == 0 || localCompressed == entry.compressed,
                  localExpanded == 0 || localExpanded == entry.expanded else {
                throw RemotePackageError.invalid(L10n.tr("ZIP 数据描述符存在冲突。"))
            }
            let signed = try u32(payloadEnd) == 0x0807_4B50
            let descriptor = payloadEnd + (signed ? 4 : 0)
            guard try u32(descriptor) == entry.crc, try u32(descriptor + 4) == UInt32(entry.compressed),
                  try u32(descriptor + 8) == UInt32(entry.expanded) else {
                throw RemotePackageError.invalid(L10n.tr("ZIP 数据描述符无效。"))
            }
            payloadEnd = descriptor + 12
            guard payloadEnd <= directoryStart else {
                throw RemotePackageError.invalid(L10n.tr("ZIP 数据描述符与中央目录重叠。"))
            }
        }
        return payloadEnd
    }

    private func validateExtra(_ data: Data) throws {
        var cursor = 0
        while cursor < data.count {
            guard cursor <= data.count - 4 else { throw RemotePackageError.invalid(L10n.tr("ZIP 扩展数据无效。")) }
            let kind = UInt16(data[cursor]) | UInt16(data[cursor + 1]) << 8
            let length = Int(data[cursor + 2]) | Int(data[cursor + 3]) << 8
            guard length <= data.count - cursor - 4,
                  [UInt16(0x5455), 0x5855, 0x7855, 0x7875, 0x000A].contains(kind) else {
                throw RemotePackageError.invalid(L10n.tr("不支持 ZIP64、替代路径或链接元数据。"))
            }
            cursor += length + 4
        }
    }

    private func u16(_ offset: Int) throws -> UInt16 {
        guard offset >= 0, offset <= data.count - 2 else {
            throw RemotePackageError.invalid(L10n.tr("ZIP 头部数据不完整。"))
        }
        return UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }

    private func u32(_ offset: Int) throws -> UInt32 {
        guard offset >= 0, offset <= data.count - 4 else {
            throw RemotePackageError.invalid(L10n.tr("ZIP 头部数据不完整。"))
        }
        return UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16 |
            UInt32(data[offset + 3]) << 24
    }

    private func bytes(_ offset: Int, _ count: Int) throws -> Data {
        guard offset >= 0, count >= 0, offset <= data.count,
              count <= data.count - offset else { throw RemotePackageError.invalid(L10n.tr("ZIP 条目数据不完整。")) }
        return data.subdata(in: offset ..< (offset + count))
    }
}

private struct PackageArchivePaths {
    private var root: String?
    private var paths = Set<String>()

    mutating func register(_ rawName: Data) throws -> String {
        guard let name = String(data: rawName, encoding: .utf8), !name.contains("\\"), !name.contains(":"),
              !name.hasPrefix("/"),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw RemotePackageError.invalid(L10n.tr("ZIP 文件名无效。"))
        }
        let isDirectory = name.hasSuffix("/")
        let components = name.split(separator: "/", omittingEmptySubsequences: false)
        guard (isDirectory && components.count == 2 && components[1].isEmpty)
            || (!isDirectory && components.count == 2 && validPackageFilename(String(components[1]))),
            let first = components.first, validPackageID(String(first)) else {
            throw RemotePackageError.invalid(L10n.tr("ZIP 必须只包含一个型号文件夹，且其中不能包含子文件夹。"))
        }
        let model = String(first)
        guard root == nil || root == model else { throw RemotePackageError.invalid(L10n.tr("ZIP 包含多个型号文件夹。")) }
        root = model
        let normalized = name.precomposedStringWithCanonicalMapping.lowercased()
        guard paths.insert(normalized).inserted else { throw RemotePackageError.invalid(L10n.tr("ZIP 包含重复文件名。")) }
        return name
    }
}
