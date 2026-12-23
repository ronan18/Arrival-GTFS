#if canImport(Compression)
import Compression
import Foundation

enum ZipError: Error {
    case notAnArchive
    case unsupported
    case corrupt(String)
}

/// Reads files out of a zip archive held in memory. Supports stored and deflated entries.
struct ZipArchive {
    private struct Entry {
        let method: Int
        let crc: UInt32
        let compressedSize: Int
        let size: Int
        let headerOffset: Int
    }

    /// Far larger than any file in BART's feed. Guards against allocating whatever a bad header asks for.
    private static let maximumFileSize = 200 * 1024 * 1024

    private let bytes: [UInt8]
    private let entries: [String: Entry]

    var fileNames: [String] { Array(entries.keys) }

    init(data: Data) throws {
        let bytes = [UInt8](data)
        let endRecordSize = 22
        guard bytes.count >= endRecordSize else { throw ZipError.notAnArchive }

        // The end record is last, followed only by an optional comment of up to 65535 bytes
        let earliest = max(0, bytes.count - endRecordSize - 0xFFFF)
        guard let end = stride(from: bytes.count - endRecordSize, through: earliest, by: -1)
            .first(where: { ZipArchive.integer(bytes, $0, 4) == 0x06054b50 }) else {
            throw ZipError.notAnArchive
        }

        var entries: [String: Entry] = [:]
        var offset = ZipArchive.integer(bytes, end + 16, 4)
        for _ in 0..<ZipArchive.integer(bytes, end + 10, 2) {
            guard offset + 46 <= bytes.count, ZipArchive.integer(bytes, offset, 4) == 0x02014b50 else {
                throw ZipError.corrupt("directory")
            }
            let nameLength = ZipArchive.integer(bytes, offset + 28, 2)
            let nameStart = offset + 46
            guard nameStart + nameLength <= bytes.count else { throw ZipError.corrupt("directory") }
            let name = String(decoding: bytes[nameStart..<nameStart + nameLength], as: UTF8.self)
            entries[name] = Entry(
                method: ZipArchive.integer(bytes, offset + 10, 2),
                crc: UInt32(ZipArchive.integer(bytes, offset + 16, 4)),
                compressedSize: ZipArchive.integer(bytes, offset + 20, 4),
                size: ZipArchive.integer(bytes, offset + 24, 4),
                headerOffset: ZipArchive.integer(bytes, offset + 42, 4)
            )
            offset = nameStart + nameLength
                + ZipArchive.integer(bytes, offset + 30, 2) + ZipArchive.integer(bytes, offset + 32, 2)
        }
        self.bytes = bytes
        self.entries = entries
    }

    /// The contents of a file, or nil if the archive doesn't have it.
    func contents(of name: String) throws -> Data? {
        guard let entry = entries[name] else { return nil }
        let header = entry.headerOffset
        guard header + 30 <= bytes.count, ZipArchive.integer(bytes, header, 4) == 0x04034b50 else {
            throw ZipError.corrupt(name)
        }
        let start = header + 30 + ZipArchive.integer(bytes, header + 26, 2) + ZipArchive.integer(bytes, header + 28, 2)
        guard start + entry.compressedSize <= bytes.count, entry.size <= ZipArchive.maximumFileSize else {
            throw ZipError.corrupt(name)
        }
        let compressed = bytes[start..<start + entry.compressedSize]

        let contents: [UInt8]
        switch entry.method {
        case 0:
            contents = Array(compressed)
        case 8:
            contents = [UInt8](unsafeUninitializedCapacity: entry.size) { output, count in
                guard entry.size > 0 else { count = 0; return }
                count = compressed.withUnsafeBufferPointer { input in
                    compression_decode_buffer(output.baseAddress!, entry.size,
                                              input.baseAddress!, input.count, nil, COMPRESSION_ZLIB)
                }
            }
        default:
            throw ZipError.unsupported
        }
        guard contents.count == entry.size, ZipArchive.crc32(contents) == entry.crc else {
            throw ZipError.corrupt(name)
        }
        return Data(contents)
    }

    private static func integer(_ bytes: [UInt8], _ offset: Int, _ length: Int) -> Int {
        (0..<length).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
    }

    private static let crcTable: [UInt32] = (0..<256).map { value in
        (0..<8).reduce(UInt32(value)) { crc, _ in crc & 1 == 1 ? 0xEDB88320 ^ (crc >> 1) : crc >> 1 }
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        let table = crcTable
        return ~bytes.reduce(~UInt32(0)) { table[Int(UInt8(truncatingIfNeeded: $0) ^ $1)] ^ ($0 >> 8) }
    }
}
#endif
