import Foundation
import Metal

/// 33×33×33 3D LUT payload baked from the exact Stage 10E `spectralV3PointKernel` for the live
/// viewfinder's Spectral V3/V4 color parity. Stored as interleaved IEEE-754 half-float RGBA texels
/// (`x = red` fastest, then green, then blue) in the Display P3 display-encoded target space.
struct LiveSpectralLUTData: Sendable, Equatable {
    static let defaultDimension = 33
    static let entryCount = defaultDimension * defaultDimension * defaultDimension
    static let byteSize = entryCount * 4 * MemoryLayout<UInt16>.stride

    let dimension: Int
    /// Length = `dimension³ × 4` half-float bit patterns.
    let halfBits: [UInt16]

    init(dimension: Int = LiveSpectralLUTData.defaultDimension, halfBits: [UInt16]) {
        self.dimension = dimension
        self.halfBits = halfBits
    }
}

/// Cache identity for a live Spectral 3D LUT: stock, film engine, active printer lights,
/// exposure, contrast and saturation signature.
struct LiveSpectralLUTKey: Hashable, Sendable {
    let stockID: String
    let engine: FilmEngineVersion
    let printerR: Int
    let printerG: Int
    let printerB: Int
    let negativeExposure: Int
    let printContrast: Int
    let saturation: Int
    let dimension: Int

    init(
        stock: FilmStockProfile,
        engine: FilmEngineVersion,
        overrides: LabTimingOverrides = LabTimingOverrides(),
        dimension: Int = LiveSpectralLUTData.defaultDimension
    ) {
        let params = SpectralFilmV3Stocks.params(for: stock)
        self.stockID = stock.id
        self.engine = engine
        let lights = overrides.printerLightsRGB ?? SIMD3<Float>(25, 25, 25)
        self.printerR = Self.quantized(lights.x, scale: 10, fallback: 25)
        self.printerG = Self.quantized(lights.y, scale: 10, fallback: 25)
        self.printerB = Self.quantized(lights.z, scale: 10, fallback: 25)
        self.negativeExposure = Self.quantized(overrides.negativeExposureEV ?? 0, scale: 100, fallback: 0)
        self.printContrast = Self.quantized(overrides.printContrast ?? 1, scale: 1000, fallback: 1)
        self.saturation = Self.quantized(overrides.saturation ?? params.saturation, scale: 1000, fallback: 1)
        self.dimension = dimension
    }

    private static func quantized(_ value: Float, scale: Float, fallback: Float) -> Int {
        let finite = value.isFinite ? value : fallback
        let bounded = min(max(finite, -1_000_000), 1_000_000)
        return Int((bounded * scale).rounded())
    }
}

/// Bounded live Spectral LUT texture-cache policy (8 entries × 287,496 B ≈ 2.3 MB ceiling).
enum LiveSpectralLUTCachePolicy {
    static let maxEntries = 8
    static let maxCachedBytes = 2_300_000
}

/// Small bounded LRU cache with entry-count and byte-cost ceilings (least-recently-used evicted
/// first; a single entry larger than the cost ceiling is not stored).
struct LiveLUTLRUCache<Key: Hashable, Value> {
    private struct Entry {
        let value: Value
        let costBytes: Int
    }

    let maxEntries: Int
    let maxCostBytes: Int
    private var entries: [Key: Entry] = [:]
    private var recency: [Key] = []
    private(set) var totalCostBytes = 0

    var count: Int { entries.count }

    init(maxEntries: Int, maxCostBytes: Int) {
        self.maxEntries = max(maxEntries, 0)
        self.maxCostBytes = max(maxCostBytes, 0)
    }

    mutating func value(forKey key: Key) -> Value? {
        guard let entry = entries[key] else { return nil }
        touch(key)
        return entry.value
    }

    mutating func insert(_ value: Value, forKey key: Key, costBytes: Int) {
        let cost = max(costBytes, 0)
        if entries[key] != nil {
            remove(key)
        }
        guard maxEntries > 0, maxCostBytes > 0, cost <= maxCostBytes else { return }
        while !recency.isEmpty, (entries.count >= maxEntries || totalCostBytes + cost > maxCostBytes) {
            guard let oldest = recency.first else { break }
            remove(oldest)
        }
        guard entries.count < maxEntries, totalCostBytes + cost <= maxCostBytes else { return }
        entries[key] = Entry(value: value, costBytes: cost)
        recency.append(key)
        totalCostBytes += cost
    }

    mutating func removeAll() {
        entries.removeAll(keepingCapacity: false)
        recency.removeAll()
        totalCostBytes = 0
    }

    private mutating func touch(_ key: Key) {
        if let index = recency.firstIndex(of: key) {
            recency.remove(at: index)
        }
        recency.append(key)
    }

    private mutating func remove(_ key: Key) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        totalCostBytes -= entry.costBytes
        if let index = recency.firstIndex(of: key) {
            recency.remove(at: index)
        }
    }
}

enum LiveSpectralLUTError: Error, LocalizedError, Sendable, Equatable {
    case invalidLattice(String)

    var errorDescription: String? {
        switch self {
        case .invalidLattice(let detail): "Invalid live Spectral LUT lattice: \(detail)"
        }
    }
}

/// Actor owning the exact Stage 10E GPU bake for the live Spectral 3D LUT.
///
/// Reuses `SpectralFilmV3Pipeline.evaluatePointLUT` on the compact `1089×33` `rgba32Float`
/// lattice in the Display P3 target (same lattice/matrices as `CubeLUTExporter`). Baked
/// `MTLTexture` objects live in the single bounded `LiveSpectralLUTTextureCache` (~2.3 MB ceiling).
actor LiveSpectralLUTBaker {
    static let shared = LiveSpectralLUTBaker()
    private var pipeline: SpectralFilmV3Pipeline?

    /// Bakes the 33³ LUT on the GPU through the exact Stage 10E point kernel.
    func bake(
        stock: FilmStockProfile,
        engine: FilmEngineVersion,
        overrides: LabTimingOverrides = LabTimingOverrides()
    ) async throws -> LiveSpectralLUTData {
        let spectral: SpectralFilmV3Pipeline
        if let existing = pipeline {
            spectral = existing
        } else {
            let created = try SpectralFilmV3Pipeline()
            pipeline = created
            spectral = created
        }
        let params = SpectralFilmV3Stocks.params(for: stock)
        let lattice = CubeLUTExporter.makeLatticeLinearRGB(target: .displayP3)
        let linearSRGB = try await spectral.evaluatePointLUT(
            linearRGB: lattice,
            width: CubeLUTExporter.latticeWidth,
            height: CubeLUTExporter.latticeHeight,
            params: params,
            overrides: overrides
        )
        return try Self.makeHalfBits(linearSRGB: linearSRGB, isMonochrome: params.monochrome)
    }

    /// Converts linear sRGB point-kernel outputs into Display P3 display-encoded half-float
    /// RGBA texels in strict R-fastest order. Monochrome stocks force identical R/G/B half bits.
    nonisolated static func makeHalfBits(
        linearSRGB: [Float],
        isMonochrome: Bool
    ) throws -> LiveSpectralLUTData {
        let size = LiveSpectralLUTData.defaultDimension
        let count = size * size * size
        guard linearSRGB.count == count * 3 else {
            throw LiveSpectralLUTError.invalidLattice(
                "Expected \(count * 3) linear RGB components, got \(linearSRGB.count)."
            )
        }
        var bits = [UInt16]()
        bits.reserveCapacity(count * 4)
        let one = Float16(1.0).bitPattern
        for index in 0..<count {
            let linear = SIMD3<Float>(
                linearSRGB[index * 3],
                linearSRGB[index * 3 + 1],
                linearSRGB[index * 3 + 2]
            )
            let encoded = CubeLUTExporter.displayEncodedRGB(linearSRGB: linear, target: .displayP3)
            if isMonochrome {
                let value = Float16(clamp(encoded.x))
                let pattern = value.bitPattern
                bits.append(pattern)
                bits.append(pattern)
                bits.append(pattern)
            } else {
                bits.append(Float16(clamp(encoded.x)).bitPattern)
                bits.append(Float16(clamp(encoded.y)).bitPattern)
                bits.append(Float16(clamp(encoded.z)).bitPattern)
            }
            bits.append(one)
        }
        return LiveSpectralLUTData(dimension: size, halfBits: bits)
    }

    private nonisolated static func clamp(_ value: Double) -> Float {
        guard value.isFinite else { return 0 }
        return Float(min(max(value, 0), 1))
    }
}

/// MainActor LRU cache of baked `MTLTexture` objects keyed by `LiveSpectralLUTKey` (max 8 entries,
/// `~2.3 MB` ceiling). Cleared on memory warnings so RAM stays flat while scrubbing stocks.
@MainActor
final class LiveSpectralLUTTextureCache {
    static let shared = LiveSpectralLUTTextureCache()

    private var cache = LiveLUTLRUCache<LiveSpectralLUTKey, MTLTexture>(
        maxEntries: LiveSpectralLUTCachePolicy.maxEntries,
        maxCostBytes: LiveSpectralLUTCachePolicy.maxCachedBytes
    )

    var count: Int { cache.count }
    var totalCostBytes: Int { cache.totalCostBytes }

    func texture(for key: LiveSpectralLUTKey) -> MTLTexture? {
        cache.value(forKey: key)
    }

    func store(_ texture: MTLTexture, for key: LiveSpectralLUTKey) {
        cache.insert(texture, forKey: key, costBytes: LiveSpectralLUTData.byteSize)
    }

    func removeAll() {
        cache.removeAll()
    }
}

/// Identifies the active live 3D LUT request so the viewfinder switches cleanly between the
/// unchanged Film V2 CPU baker and the Stage 10E Spectral GPU baker.
enum LivePreviewLUTRequest: Equatable {
    case filmV2(LiveFilmLUTKey)
    case spectral(LiveSpectralLUTKey)
}
