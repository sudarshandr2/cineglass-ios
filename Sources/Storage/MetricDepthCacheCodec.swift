import Foundation

/// Binary cache codec for a `MetricDepthMap` (`depth.bin`) used by `DarkroomSessionStore`.
///
/// Layout (all little-endian):
/// `magic "CGDP" (4) | version u16 (2) | encoding u16 (2) | width u32 (4) | height u32 (4) |
///  focalLengthPx f64 (8) | sourceCode u8 (1) | reserved (3) | payload width·height·(f16|f32)`.
///
/// `.float32` is the default and round-trips every inverse-depth sample bit-exactly; `.float16`
/// halves the on-disk footprint (~3 MB for a 1536×1024 map) for storage-constrained installs.
enum MetricDepthCacheCodec {
    enum Encoding: UInt16, Sendable, Equatable {
        case float16 = 1
        case float32 = 2

        var bytesPerSample: Int {
            self == .float16 ? 2 : 4
        }
    }

    static let magic: [UInt8] = [0x43, 0x47, 0x44, 0x50] // "CGDP"
    static let version: UInt16 = 1
    static let headerSize = 28
    static let maximumDimension = 16_384

    static func encode(_ map: MetricDepthMap, encoding: Encoding = .float32) -> Data {
        let width = max(map.width, 0)
        let height = max(map.height, 0)
        let count = width * height
        var data = Data()
        data.reserveCapacity(headerSize + count * encoding.bytesPerSample)
        data.append(contentsOf: magic)
        appendUInt16(version, to: &data)
        appendUInt16(encoding.rawValue, to: &data)
        appendUInt32(UInt32(clamping: width), to: &data)
        appendUInt32(UInt32(clamping: height), to: &data)
        appendUInt64(map.focalLengthPx.bitPattern, to: &data)
        data.append(sourceCode(map.source))
        data.append(contentsOf: [0, 0, 0])
        for index in 0..<count {
            let value = index < map.inverseDepth.count ? map.inverseDepth[index] : 0
            switch encoding {
            case .float16:
                appendUInt16(Float16(value).bitPattern, to: &data)
            case .float32:
                appendUInt32(value.bitPattern, to: &data)
            }
        }
        return data
    }

    /// Decodes a `depth.bin` payload; returns `nil` for malformed, truncated, or unknown data.
    static func decode(_ data: Data) -> MetricDepthMap? {
        let bytes = [UInt8](data)
        guard bytes.count >= headerSize else { return nil }
        guard Array(bytes[0..<4]) == magic else { return nil }
        let storedVersion = UInt16(bytes[4]) | (UInt16(bytes[5]) << 8)
        guard storedVersion == version else { return nil }
        let encodingRaw = UInt16(bytes[6]) | (UInt16(bytes[7]) << 8)
        guard let encoding = Encoding(rawValue: encodingRaw) else { return nil }
        let width = Int(readUInt32(bytes, 8))
        let height = Int(readUInt32(bytes, 12))
        let focalLengthPx = Double(bitPattern: readUInt64(bytes, 16))
        guard let source = source(from: bytes[24]) else { return nil }
        guard width > 0, height > 0,
              width <= maximumDimension, height <= maximumDimension else {
            return nil
        }
        let count = width * height
        let payloadBytes = count * encoding.bytesPerSample
        guard bytes.count >= headerSize + payloadBytes else { return nil }
        var inverse = [Float](repeating: 0, count: count)
        switch encoding {
        case .float16:
            var offset = headerSize
            for index in 0..<count {
                let bits = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
                inverse[index] = Float(Float16(bitPattern: bits))
                offset += 2
            }
        case .float32:
            var offset = headerSize
            for index in 0..<count {
                let bits = UInt32(bytes[offset])
                    | (UInt32(bytes[offset + 1]) << 8)
                    | (UInt32(bytes[offset + 2]) << 16)
                    | (UInt32(bytes[offset + 3]) << 24)
                inverse[index] = Float(bitPattern: bits)
                offset += 4
            }
        }
        return MetricDepthMap(
            width: width,
            height: height,
            inverseDepth: inverse,
            focalLengthPx: focalLengthPx,
            source: source
        )
    }

    // MARK: - Source codes

    static func sourceCode(_ source: DepthSource) -> UInt8 {
        switch source {
        case .depthPro2Tiled: 0
        case .depthPro2Global: 1
        case .avDepthData: 2
        case .heuristicFallback: 3
        }
    }

    static func source(from code: UInt8) -> DepthSource? {
        switch code {
        case 0: .depthPro2Tiled
        case 1: .depthPro2Global
        case 2: .avDepthData
        case 3: .heuristicFallback
        default: nil
        }
    }

    // MARK: - Little-endian helpers

    private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { raw in
            data.append(contentsOf: raw)
        }
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { raw in
            data.append(contentsOf: raw)
        }
    }

    private static func appendUInt64(_ value: UInt64, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { raw in
            data.append(contentsOf: raw)
        }
    }

    private static func readUInt32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readUInt64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<8 {
            value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
        }
        return value
    }
}
