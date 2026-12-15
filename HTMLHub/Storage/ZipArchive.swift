import Foundation
import Compression

struct ZipEntry {
    let path: String
    let data: Data
}

enum ZipError: LocalizedError {
    case invalidArchive(String)
    case unsupportedCompression(UInt16)
    case decompressionFailed(String)
    case crcMismatch(String)
    case unsafePath(String)
    case entryTooLarge(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive(let detail): return "无效的 ZIP 文件: \(detail)"
        case .unsupportedCompression(let method): return "不支持的 ZIP 压缩方式: \(method)"
        case .decompressionFailed(let path): return "解压失败: \(path)"
        case .crcMismatch(let path): return "校验失败 (CRC32): \(path)"
        case .unsafePath(let path): return "不安全的文件路径: \(path)"
        case .entryTooLarge(let path): return "文件体积超过限制: \(path)"
        }
    }
}

enum ZipArchive {
    private static let maxUncompressedFileSize = 150 * 1024 * 1024 // 150 MB

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB88320 ^ (c >> 1)
                } else {
                    c = c >> 1
                }
            }
            return c
        }
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for i in 0..<data.count {
                let idx = Int((crc ^ UInt32(ptr[i])) & 0xFF)
                crc = crcTable[idx] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFFFFFF
    }

    // MARK: - Extract

    static func extract(data: Data) throws -> [ZipEntry] {
        let bytes = [UInt8](data)
        let count = bytes.count
        guard count >= 22 else {
            throw ZipError.invalidArchive("文件过小")
        }

        // Locate End of Central Directory (EOCD) signature 0x06054b50
        let minOffset = max(0, count - 65557)
        var eocdOffset: Int?
        var pos = count - 22
        while pos >= minOffset {
            if bytes[pos] == 0x50 && bytes[pos + 1] == 0x4B && bytes[pos + 2] == 0x05 && bytes[pos + 3] == 0x06 {
                let commentLen = Int(readUInt16LE(bytes, offset: pos + 20))
                if pos + 22 + commentLen == count {
                    eocdOffset = pos
                    break
                }
            }
            pos -= 1
        }

        guard let eocd = eocdOffset else {
            throw ZipError.invalidArchive("未找到 ZIP 中央目录结束标记")
        }

        let totalEntries = Int(readUInt16LE(bytes, offset: eocd + 10))
        let cdSize = Int(readUInt32LE(bytes, offset: eocd + 12))
        let cdOffset = Int(readUInt32LE(bytes, offset: eocd + 16))

        guard cdOffset >= 0, cdSize >= 0, cdOffset + cdSize <= count else {
            throw ZipError.invalidArchive("中央目录偏移越界")
        }

        var entries: [ZipEntry] = []
        var cursor = cdOffset

        for _ in 0..<totalEntries {
            guard cursor + 46 <= count else {
                throw ZipError.invalidArchive("中央目录条目截断")
            }
            let sig = readUInt32LE(bytes, offset: cursor)
            guard sig == 0x02014B50 else {
                throw ZipError.invalidArchive("中央目录签名错误")
            }

            let compressionMethod = readUInt16LE(bytes, offset: cursor + 10)
            let expectedCRC = readUInt32LE(bytes, offset: cursor + 16)
            let compressedSize = Int(readUInt32LE(bytes, offset: cursor + 20))
            let uncompressedSize = Int(readUInt32LE(bytes, offset: cursor + 24))
            let nameLen = Int(readUInt16LE(bytes, offset: cursor + 28))
            let extraLen = Int(readUInt16LE(bytes, offset: cursor + 30))
            let commentLen = Int(readUInt16LE(bytes, offset: cursor + 32))
            let localHeaderOffset = Int(readUInt32LE(bytes, offset: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd + extraLen + commentLen <= count else {
                throw ZipError.invalidArchive("文件名越界")
            }

            let nameData = Data(bytes[nameStart..<nameEnd])
            let rawName = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""

            cursor = nameEnd + extraLen + commentLen

            // Skip directories and macOS metadata noise
            if rawName.isEmpty || rawName.hasSuffix("/") {
                continue
            }
            let normalized = normalizeZipPath(rawName)
            if normalized.hasPrefix("__MACOSX/") || normalized.hasSuffix("/.DS_Store") || normalized == ".DS_Store" {
                continue
            }
            guard isSafeRelativePath(normalized) else {
                throw ZipError.unsafePath(rawName)
            }
            guard uncompressedSize <= maxUncompressedFileSize else {
                throw ZipError.entryTooLarge(normalized)
            }

            // Read local file header
            guard localHeaderOffset >= 0, localHeaderOffset + 30 <= count else {
                throw ZipError.invalidArchive("本地文件头越界: \(normalized)")
            }
            let localSig = readUInt32LE(bytes, offset: localHeaderOffset)
            guard localSig == 0x04034B50 else {
                throw ZipError.invalidArchive("本地文件头签名错误: \(normalized)")
            }
            let localNameLen = Int(readUInt16LE(bytes, offset: localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16LE(bytes, offset: localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compressedSize

            guard dataStart >= 0, dataEnd <= count else {
                throw ZipError.invalidArchive("压缩数据越界: \(normalized)")
            }

            let compressedSlice = Data(bytes[dataStart..<dataEnd])
            let fileData: Data

            switch compressionMethod {
            case 0: // STORED
                fileData = compressedSlice
            case 8: // DEFLATE (raw RFC 1951)
                if uncompressedSize == 0 {
                    fileData = Data()
                } else {
                    guard let inflated = deflateDecompress(compressedSlice, uncompressedSize: uncompressedSize) else {
                        throw ZipError.decompressionFailed(normalized)
                    }
                    fileData = inflated
                }
            default:
                throw ZipError.unsupportedCompression(compressionMethod)
            }

            let actualCRC = crc32(fileData)
            if actualCRC != expectedCRC && !(uncompressedSize == 0 && expectedCRC == 0) {
                throw ZipError.crcMismatch(normalized)
            }

            entries.append(ZipEntry(path: normalized, data: fileData))
        }

        return entries
    }

    static func stripCommonRootFolder(_ entries: [ZipEntry]) -> [ZipEntry] {
        guard !entries.isEmpty else { return entries }
        var commonPrefix: String?
        for entry in entries {
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: true)
            guard parts.count >= 2 else {
                return entries
            }
            let first = String(parts[0])
            if let existing = commonPrefix {
                if existing != first {
                    return entries
                }
            } else {
                commonPrefix = first
            }
        }
        guard let prefix = commonPrefix else { return entries }
        let dropPrefix = prefix + "/"
        return entries.map { entry in
            let stripped = entry.path.hasPrefix(dropPrefix)
                ? String(entry.path.dropFirst(dropPrefix.count))
                : entry.path
            return ZipEntry(path: stripped, data: entry.data)
        }
    }

    // MARK: - Create

    static func create(entries: [ZipEntry]) -> Data {
        var archive = Data()
        var centralDirectory = Data()
        var entryCount: UInt16 = 0

        for entry in entries {
            let cleanPath = normalizeZipPath(entry.path)
            guard !cleanPath.isEmpty, isSafeRelativePath(cleanPath) else { continue }
            let nameData = Data(cleanPath.utf8)
            let crc = crc32(entry.data)
            let uncompressedSize = UInt32(entry.data.count)

            var method: UInt16 = 0
            var payload = entry.data

            if entry.data.count > 64, let compressed = deflateCompress(entry.data), compressed.count < entry.data.count {
                method = 8
                payload = compressed
            }

            let compressedSize = UInt32(payload.count)
            let localHeaderOffset = UInt32(archive.count)
            let utf8Flag: UInt16 = 0x0800

            // Local File Header
            appendUInt32LE(&archive, 0x04034B50)
            appendUInt16LE(&archive, 20) // version needed
            appendUInt16LE(&archive, utf8Flag)
            appendUInt16LE(&archive, method)
            appendUInt16LE(&archive, 0) // mod time
            appendUInt16LE(&archive, 0) // mod date
            appendUInt32LE(&archive, crc)
            appendUInt32LE(&archive, compressedSize)
            appendUInt32LE(&archive, uncompressedSize)
            appendUInt16LE(&archive, UInt16(nameData.count))
            appendUInt16LE(&archive, 0) // extra length
            archive.append(nameData)
            archive.append(payload)

            // Central Directory Header
            appendUInt32LE(&centralDirectory, 0x02014B50)
            appendUInt16LE(&centralDirectory, 20) // version made by
            appendUInt16LE(&centralDirectory, 20) // version needed
            appendUInt16LE(&centralDirectory, utf8Flag)
            appendUInt16LE(&centralDirectory, method)
            appendUInt16LE(&centralDirectory, 0) // mod time
            appendUInt16LE(&centralDirectory, 0) // mod date
            appendUInt32LE(&centralDirectory, crc)
            appendUInt32LE(&centralDirectory, compressedSize)
            appendUInt32LE(&centralDirectory, uncompressedSize)
            appendUInt16LE(&centralDirectory, UInt16(nameData.count))
            appendUInt16LE(&centralDirectory, 0) // extra length
            appendUInt16LE(&centralDirectory, 0) // comment length
            appendUInt16LE(&centralDirectory, 0) // disk number
            appendUInt16LE(&centralDirectory, 0) // internal attrs
            appendUInt32LE(&centralDirectory, 0) // external attrs
            appendUInt32LE(&centralDirectory, localHeaderOffset)
            centralDirectory.append(nameData)

            entryCount &+= 1
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        // End of Central Directory
        appendUInt32LE(&archive, 0x06054B50)
        appendUInt16LE(&archive, 0) // disk number
        appendUInt16LE(&archive, 0) // disk with CD
        appendUInt16LE(&archive, entryCount)
        appendUInt16LE(&archive, entryCount)
        appendUInt32LE(&archive, cdSize)
        appendUInt32LE(&archive, cdOffset)
        appendUInt16LE(&archive, 0) // comment length

        return archive
    }

    // MARK: - Compression Helpers

    private static func deflateDecompress(_ compressed: Data, uncompressedSize: Int) -> Data? {
        guard uncompressedSize > 0 else { return Data() }
        let dstCapacity = uncompressedSize
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: dstCapacity)
        defer { dstBuffer.deallocate() }

        let decodedCount = compressed.withUnsafeBytes { rawBuf -> Int in
            guard let srcPtr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(
                dstBuffer,
                dstCapacity,
                srcPtr,
                compressed.count,
                nil,
                COMPRESSION_ZLIB
            )
        }

        guard decodedCount == uncompressedSize else {
            return nil
        }
        return Data(bytes: dstBuffer, count: decodedCount)
    }

    private static func deflateCompress(_ rawData: Data) -> Data? {
        guard !rawData.isEmpty else { return Data() }
        let dstCapacity = rawData.count
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: dstCapacity)
        defer { dstBuffer.deallocate() }

        let encodedCount = rawData.withUnsafeBytes { rawBuf -> Int in
            guard let srcPtr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(
                dstBuffer,
                dstCapacity,
                srcPtr,
                rawData.count,
                nil,
                COMPRESSION_ZLIB
            )
        }

        guard encodedCount > 0 else { return nil }
        return Data(bytes: dstBuffer, count: encodedCount)
    }

    // MARK: - Binary & Path Helpers

    private static func normalizeZipPath(_ path: String) -> String {
        var cleaned = path.replacingOccurrences(of: "\\", with: "/")
        while cleaned.hasPrefix("./") {
            cleaned = String(cleaned.dropFirst(2))
        }
        while cleaned.hasPrefix("/") {
            cleaned = String(cleaned.dropFirst())
        }
        return cleaned
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        if path.isEmpty || path.hasPrefix("/") || path.contains("\0") {
            return false
        }
        let segments = path.split(separator: "/")
        for segment in segments {
            if segment == ".." || segment == "." {
                return false
            }
        }
        return true
    }

    private static func readUInt16LE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}
