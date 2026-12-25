import Foundation
#if canImport(Compression)
import Compression
#endif

/// Errors raised while extracting a `.mlpackage.zip` archive.
enum ModelZipExtractorError: Error, LocalizedError, Sendable, Equatable {
    case invalidArchive
    case unsupportedZip64
    case invalidCentralDirectory
    case invalidLocalHeader
    case unsupportedCompressionMethod(UInt16)
    case invalidEntrySize
    case decompressionFailed
    case compressionUnavailable
    case unsafeEntryPath(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive: "The model archive is not a valid ZIP file."
        case .unsupportedZip64: "ZIP64 model archives are not supported."
        case .invalidCentralDirectory: "The ZIP central directory is malformed."
        case .invalidLocalHeader: "A ZIP local file header is malformed."
        case .unsupportedCompressionMethod(let method): "Unsupported ZIP compression method \(method)."
        case .invalidEntrySize: "A ZIP entry has an invalid uncompressed size."
        case .decompressionFailed: "Raw DEFLATE decompression failed."
        case .compressionUnavailable: "Compression framework is unavailable on this platform."
        case .unsafeEntryPath(let name): "ZIP entry escapes the extraction directory: \(name)"
        }
    }
}

/// Minimal dependency-free ZIP extractor for `.mlpackage.zip` archives (stored + raw DEFLATE).
enum ModelZipExtractor {
    private static let maxUncompressedEntryBytes = 512 * 1024 * 1024
    private static let endOfCentralDirectorySignature: UInt32 = 0x0605_4B50
    private static let centralDirectorySignature: UInt32 = 0x0201_4B50
    private static let localFileHeaderSignature: UInt32 = 0x0403_4B50

    static func extract(archive: URL, to destinationDirectory: URL) throws {
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        try extract(zipData: data, to: destinationDirectory)
    }

    static func extract(zipData: Data, to destinationDirectory: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let data = zipData.startIndex == 0 ? zipData : Data(zipData)
        guard data.count >= 22 else { throw ModelZipExtractorError.invalidArchive }

        // --- Locate End of Central Directory record --------------------------------
        let maximumCommentLength = 65_535
        let minimumOffset = max(0, data.count - 22 - maximumCommentLength)
        var eocdOffset = -1
        var cursor = data.count - 22
        while cursor >= minimumOffset {
            if readUInt32(data, cursor) == endOfCentralDirectorySignature {
                eocdOffset = cursor
                break
            }
            cursor -= 1
        }
        guard eocdOffset >= 0 else { throw ModelZipExtractorError.invalidArchive }

        let entriesOnDisk = readUInt16(data, eocdOffset + 8)
        let totalEntries = Int(readUInt16(data, eocdOffset + 10))
        let centralDirectorySize = Int(readUInt32(data, eocdOffset + 12))
        let centralDirectoryOffset = Int(readUInt32(data, eocdOffset + 16))
        if entriesOnDisk == 0xFFFF || totalEntries == 0xFFFF ||
            centralDirectorySize == 0xFFFF_FFFF || centralDirectoryOffset == 0xFFFF_FFFF {
            throw ModelZipExtractorError.unsupportedZip64
        }
        guard centralDirectoryOffset >= 0,
              centralDirectorySize >= 0,
              centralDirectoryOffset + centralDirectorySize <= data.count else {
            throw ModelZipExtractorError.invalidCentralDirectory
        }

        // --- Walk central directory entries ----------------------------------------
        var position = centralDirectoryOffset
        for _ in 0..<totalEntries {
            guard position + 46 <= data.count,
                  readUInt32(data, position) == centralDirectorySignature else {
                throw ModelZipExtractorError.invalidCentralDirectory
            }
            let method = readUInt16(data, position + 10)
            let compressedSize = Int(readUInt32(data, position + 20))
            let uncompressedSize = Int(readUInt32(data, position + 24))
            let nameLength = Int(readUInt16(data, position + 28))
            let extraLength = Int(readUInt16(data, position + 30))
            let commentLength = Int(readUInt16(data, position + 32))
            let localHeaderOffset = Int(readUInt32(data, position + 42))
            let nameStart = position + 46
            guard nameStart + nameLength <= data.count else {
                throw ModelZipExtractorError.invalidCentralDirectory
            }
            let nameData = slice(data, nameStart, nameLength)
            let name = String(data: nameData, encoding: .utf8)
                ?? String(decoding: nameData, as: UTF8.self)
            position = nameStart + nameLength + extraLength + commentLength
            if name.hasSuffix("/") {
                let directoryPath = try sanitizedRelativePath(name, allowEmpty: true)
                if !directoryPath.isEmpty {
                    let directoryURL = destinationDirectory.appendingPathComponent(directoryPath, isDirectory: true)
                    try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                }
                continue
            }
            guard !name.isEmpty else { continue }
            let relativePath = try sanitizedRelativePath(name, allowEmpty: false)

            // --- Local file header + payload --------------------------------------
            guard localHeaderOffset >= 0,
                  localHeaderOffset + 30 <= data.count,
                  readUInt32(data, localHeaderOffset) == localFileHeaderSignature else {
                throw ModelZipExtractorError.invalidLocalHeader
            }
            let localNameLength = Int(readUInt16(data, localHeaderOffset + 26))
            let localExtraLength = Int(readUInt16(data, localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + localNameLength + localExtraLength
            guard compressedSize >= 0, payloadStart >= 0, payloadStart + compressedSize <= data.count else {
                throw ModelZipExtractorError.invalidLocalHeader
            }
            let compressed = slice(data, payloadStart, compressedSize)
            let output: Data
            switch method {
            case 0:
                output = compressed
            case 8:
                output = try inflateRawDeflate(compressed, expectedSize: uncompressedSize)
            default:
                throw ModelZipExtractorError.unsupportedCompressionMethod(method)
            }
            guard output.count == uncompressedSize else {
                throw ModelZipExtractorError.invalidEntrySize
            }
            let fileURL = destinationDirectory.appendingPathComponent(relativePath, isDirectory: false)
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try output.write(to: fileURL, options: .atomic)
        }
    }

    // MARK: - Raw DEFLATE

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        guard expectedSize >= 0, expectedSize <= maxUncompressedEntryBytes else {
            throw ModelZipExtractorError.invalidEntrySize
        }
        if expectedSize == 0 {
            return Data()
        }
        #if canImport(Compression)
        guard !compressed.isEmpty else { throw ModelZipExtractorError.decompressionFailed }
        var output = Data(count: expectedSize)
        let decoded: Int = output.withUnsafeMutableBytes { destinationRaw in
            compressed.withUnsafeBytes { sourceRaw in
                guard let destination = destinationRaw.bindMemory(to: UInt8.self).baseAddress,
                      let source = sourceRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_decode_buffer(
                    destination,
                    expectedSize,
                    source,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decoded == expectedSize else {
            throw ModelZipExtractorError.decompressionFailed
        }
        return output
        #else
        throw ModelZipExtractorError.compressionUnavailable
        #endif
    }

    // MARK: - Path safety

    private static func sanitizedRelativePath(_ rawPath: String, allowEmpty: Bool) throws -> String {
        let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") {
            throw ModelZipExtractorError.unsafeEntryPath(rawPath)
        }
        var components: [String] = []
        for component in normalized.split(separator: "/") {
            let part = String(component)
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                throw ModelZipExtractorError.unsafeEntryPath(rawPath)
            }
            if part.contains(":") {
                throw ModelZipExtractorError.unsafeEntryPath(rawPath)
            }
            components.append(part)
        }
        if components.isEmpty {
            if allowEmpty { return "" }
            throw ModelZipExtractorError.unsafeEntryPath(rawPath)
        }
        return components.joined(separator: "/")
    }

    // MARK: - Little-endian readers

    private static func slice(_ data: Data, _ offset: Int, _ length: Int) -> Data {
        guard length > 0 else { return Data() }
        let start = data.startIndex + offset
        return data.subdata(in: start..<(start + length))
    }

    private static func readUInt16(_ data: Data, _ offset: Int) -> UInt16 {
        let index = data.startIndex + offset
        return UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        let index = data.startIndex + offset
        let value = UInt32(data[index])
            | (UInt32(data[index + 1]) << 8)
            | (UInt32(data[index + 2]) << 16)
            | (UInt32(data[index + 3]) << 24)
        return value
    }
}
