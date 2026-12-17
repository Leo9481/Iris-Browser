import Compression
import Foundation

/// Unpacks an extension's ZIP archive into a folder, so Z-Browser can add
/// its compatibility layer (`ExtensionCompatLayer`) before WebKit reads it.
/// Stored and deflated entries only, which is what extension packages use;
/// names that would leave the folder are refused.
enum ExtensionArchive {
    enum Failure: LocalizedError, Equatable {
        case unreadable
        case unsafeName
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .unreadable: return String(localized: "This extension\u{2019}s archive can\u{2019}t be read.")
            case .unsafeName: return String(localized: "This extension\u{2019}s archive has files that point outside it.")
            case .tooLarge: return ExtensionPackage.Failure.tooLarge.errorDescription
            }
        }
    }

    static let maxUnpackedBytes = 256 * 1024 * 1024
    /// The most one file may unpack to: its space is set aside before it's read.
    static let maxEntryBytes = 64 * 1024 * 1024
    static let maxEntries = 20_000

    struct Entry: Equatable {
        let path: String
        let isFolder: Bool
        let method: UInt16
        let compressedSize: Int
        let size: Int
        let localOffset: Int
        let crc: UInt32
    }

    /// Writes every file of [zip] under [folder], which must exist.
    static func extract(_ zip: Data, to folder: URL) throws {
        let bytes = [UInt8](zip)
        let entries = try self.entries(in: bytes)
        let manager = FileManager.default
        for entry in entries {
            let target = folder.appendingPathComponent(entry.path, isDirectory: entry.isFolder)
            if entry.isFolder {
                try manager.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents(of: entry, in: bytes).write(to: target)
        }
    }

    /// The entries listed in the archive's central directory; with [keep],
    /// only those whose name it accepts (the rest aren't checked at all,
    /// as in an app's archive, where only its extension is read).
    static func entries<Bytes: RandomAccessCollection>(
        in bytes: Bytes, keeping keep: ((String) -> Bool)? = nil
    ) throws -> [Entry] where Bytes.Element == UInt8, Bytes.Index == Int {
        guard let end = endRecord(in: bytes) else { throw Failure.unreadable }
        var count = Int(read16(bytes, end + 10))
        var offset = Int(read32(bytes, end + 16))
        // ZIP64, as large archives (an app's) are: the real count and
        // offset are in a record of their own, found through a locator.
        if count == 0xFFFF || offset == 0xFFFF_FFFF {
            let locator = end - 20
            guard locator >= 0, read32(bytes, locator) == 0x0706_4B50 else { throw Failure.unreadable }
            let record = Int(clamping: read64(bytes, locator + 8))
            guard record >= 0, record + 56 <= bytes.count, read32(bytes, record) == 0x0606_4B50 else { throw Failure.unreadable }
            count = Int(clamping: read64(bytes, record + 32))
            offset = Int(clamping: read64(bytes, record + 48))
        }
        guard keep != nil || count <= maxEntries else { throw Failure.tooLarge }
        var entries: [Entry] = []
        var total = 0
        for _ in 0..<count {
            guard offset + 46 <= bytes.count, read32(bytes, offset) == 0x0201_4B50 else { throw Failure.unreadable }
            let flags = read16(bytes, offset + 8)
            let method = read16(bytes, offset + 10)
            let crc = read32(bytes, offset + 16)
            let compressed = read32(bytes, offset + 20)
            let size = read32(bytes, offset + 24)
            let nameLength = Int(read16(bytes, offset + 28))
            let extraLength = Int(read16(bytes, offset + 30))
            let commentLength = Int(read16(bytes, offset + 32))
            let local = read32(bytes, offset + 42)
            guard offset + 46 + nameLength <= bytes.count else { throw Failure.unreadable }
            let rawName = String(decoding: bytes[(bytes.startIndex + offset + 46)..<(bytes.startIndex + offset + 46 + nameLength)], as: UTF8.self)
            let name = rawName.replacingOccurrences(of: "\\", with: "/")
            if let keep, !keep(name) {
                offset += 46 + nameLength + extraLength + commentLength
                continue
            }
            // Encrypted, or ZIP64 (sizes too big for these fields).
            guard flags & 1 == 0, compressed != .max, size != .max, local != .max else { throw Failure.unreadable }
            let isFolder = name.hasSuffix("/")
            guard let path = safePath(name) else { throw Failure.unsafeName }
            total += Int(size)
            guard Int(size) <= maxEntryBytes, total <= maxUnpackedBytes else { throw Failure.tooLarge }
            if !path.isEmpty {
                guard entries.count < maxEntries else { throw Failure.tooLarge }
                entries.append(Entry(
                    path: path, isFolder: isFolder, method: method,
                    compressedSize: Int(compressed), size: Int(size), localOffset: Int(local), crc: crc
                ))
            }
            offset += 46 + nameLength + extraLength + commentLength
        }
        return entries
    }

    /// [name] as a path inside the folder, or nil when it would leave it.
    static func safePath(_ name: String) -> String? {
        guard !name.hasPrefix("/"), !name.contains("\0") else { return nil }
        let parts = name.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.contains(where: { $0 == ".." }), !(parts.first?.contains(":") ?? false) else { return nil }
        return parts.filter { $0 != "." }.joined(separator: "/")
    }

    /// A file's contents, checked against the CRC-32 the archive lists.
    static func contents<Bytes: RandomAccessCollection>(
        of entry: Entry, in bytes: Bytes
    ) throws -> Data where Bytes.Element == UInt8, Bytes.Index == Int {
        let data = try rawContents(of: entry, in: bytes)
        guard crc32(data) == entry.crc else { throw Failure.unreadable }
        return data
    }

    private static func rawContents<Bytes: RandomAccessCollection>(
        of entry: Entry, in bytes: Bytes
    ) throws -> Data where Bytes.Element == UInt8, Bytes.Index == Int {
        let local = entry.localOffset
        guard local + 30 <= bytes.count, read32(bytes, local) == 0x0403_4B50 else { throw Failure.unreadable }
        let start = local + 30 + Int(read16(bytes, local + 26)) + Int(read16(bytes, local + 28))
        guard start + entry.compressedSize <= bytes.count else { throw Failure.unreadable }
        let source = [UInt8](bytes[(bytes.startIndex + start)..<(bytes.startIndex + start + entry.compressedSize)])
        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.size else { throw Failure.unreadable }
            return Data(source)
        case 8:
            guard entry.size > 0 else { return Data() }
            var output = [UInt8](repeating: 0, count: entry.size)
            let written = source.withUnsafeBufferPointer { input in
                output.withUnsafeMutableBufferPointer { out in
                    // COMPRESSION_ZLIB is raw DEFLATE, as ZIP stores it.
                    compression_decode_buffer(
                        out.baseAddress!, entry.size, input.baseAddress!, input.count, nil, COMPRESSION_ZLIB
                    )
                }
            }
            guard written == entry.size else { throw Failure.unreadable }
            return Data(output)
        default:
            throw Failure.unreadable
        }
    }

    private static let crcTable: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    /// The CRC-32 a ZIP archive lists for a file.
    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }

    /// Where the end-of-central-directory record starts.
    private static func endRecord<Bytes: RandomAccessCollection>(
        in bytes: Bytes
    ) -> Int? where Bytes.Element == UInt8, Bytes.Index == Int {
        guard bytes.count >= 22 else { return nil }
        let lowest = max(0, bytes.count - 22 - 0xFFFF)
        var index = bytes.count - 22
        while index >= lowest {
            if read32(bytes, index) == 0x0605_4B50 { return index }
            index -= 1
        }
        return nil
    }

    // Offsets count from the start of [bytes], whatever its indices.
    private static func read16<Bytes: RandomAccessCollection>(
        _ bytes: Bytes, _ at: Int
    ) -> UInt16 where Bytes.Element == UInt8, Bytes.Index == Int {
        let base = bytes.startIndex + at
        return UInt16(bytes[base]) | UInt16(bytes[base + 1]) << 8
    }

    private static func read32<Bytes: RandomAccessCollection>(
        _ bytes: Bytes, _ at: Int
    ) -> UInt32 where Bytes.Element == UInt8, Bytes.Index == Int {
        let base = bytes.startIndex + at
        return UInt32(bytes[base]) | UInt32(bytes[base + 1]) << 8
            | UInt32(bytes[base + 2]) << 16 | UInt32(bytes[base + 3]) << 24
    }

    private static func read64<Bytes: RandomAccessCollection>(
        _ bytes: Bytes, _ at: Int
    ) -> UInt64 where Bytes.Element == UInt8, Bytes.Index == Int {
        UInt64(read32(bytes, at)) | UInt64(read32(bytes, at + 4)) << 32
    }
}
