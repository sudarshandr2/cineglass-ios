import Foundation
import Metal
import simd

/// Stage 9B non-destructive Chromagraph film-edit sidecar.
///
/// Persisted as an optional `filmEditSidecar` field inside
/// `DarkroomSessions/<id>/session.json` so every edit is reversible and the untouched master
/// negative (`raw.dng`) is never modified. Mirrored byte-for-byte into
/// `Shaders/ChromagraphFilmShaders.metal` (`ChromagraphUniforms`).
struct FilmEditSidecar: Sendable, Codable, Equatable, Hashable {
    // 1. Primary linear grade
    /// Exposure trim in stops applied as a linear multiplier `2^exposureEV`.
    var exposureEV: Float = 0.0
    /// Relative white-balance temperature shift (`-1...1`, positive = warmer).
    var temperatureShift: Float = 0.0
    /// Green-magenta tint shift (`-1...1`).
    var tintShift: Float = 0.0
    /// Log-space contrast around the 18% scene-linear pivot (`0.6...1.6`).
    var logContrast: Float = 1.0
    /// Contrast pivot in scene-linear light (SMPTE 18% grey = 0.18).
    var contrastPivot: Float = 0.18

    // 2. Colour crossover & subtractive filmic density
    /// Shadow colour-crossover tint added in ACEScg.
    var shadowTintRGB: SIMD3<Float> = .zero
    /// Highlight colour-crossover tint added in ACEScg.
    var highlightTintRGB: SIMD3<Float> = .zero
    /// Subtractive dye density (`0...1`): chroma-rich pixels darken like integrated dyes.
    var subtractiveDensity: Float = 0.25
    /// Saturation multiplier (`0...2`).
    var saturation: Float = 1.0

    // 3. Filmic tone scale & optional 3D `.cube` LUT
    /// Identifier of the 3D LUT applied in the print/display stage (`nil` = none).
    var lutID: String? = nil
    /// LUT blend weight (`0...1`).
    var lutIntensity: Float = 1.0
    /// Film toe lift in display-encoded space.
    var filmToeLift: Float = 0.012
    /// Highlight roll-off knee in linear Display P3 (`0.35...0.98`).
    var highlightRolloff: Float = 0.82

    // 4. Physical halation
    /// Scene-linear luma threshold above which highlights start to glow (`0...2`).
    var halationThreshold: Float = 0.85
    /// Halation screen-blend strength (`0...1.5`).
    var halationStrength: Float = 0.35
    /// Dual-Kawase blur radius multiplier in pixels (`0.5...8`).
    var halationRadius: Float = 2.5
    /// Halation glow tint (default red-orange anti-halation backing scatter).
    var halationTintRGB: SIMD3<Float> = SIMD3(1.0, 0.22, 0.06)

    // 5. Organic film grain (pixel-locked via sourceScaleFactor)
    /// Grain amplitude in display-encoded units (`0...0.2`).
    var grainAmplitude: Float = 0.035
    /// Physical grain cell size in full-resolution sensor pixels (`0.5...8`).
    var grainSizePx: Float = 1.6
    /// Mono -> RGB grain chroma mix (`0...1`).
    var grainChromaMix: Float = 0.20

    init() {}

    private enum CodingKeys: String, CodingKey {
        case exposureEV, temperatureShift, tintShift, logContrast, contrastPivot
        case shadowTintRGB, highlightTintRGB, subtractiveDensity, saturation
        case lutID, lutIntensity, filmToeLift, highlightRolloff
        case halationThreshold, halationStrength, halationRadius, halationTintRGB
        case grainAmplitude, grainSizePx, grainChromaMix
    }

    /// Tolerant decoder: every field is optional on disk and falls back to its default, so older
    /// or partial `session.json` sidecars keep loading as the schema grows.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        exposureEV = try container.decodeIfPresent(Float.self, forKey: .exposureEV) ?? exposureEV
        temperatureShift = try container.decodeIfPresent(Float.self, forKey: .temperatureShift) ?? temperatureShift
        tintShift = try container.decodeIfPresent(Float.self, forKey: .tintShift) ?? tintShift
        logContrast = try container.decodeIfPresent(Float.self, forKey: .logContrast) ?? logContrast
        contrastPivot = try container.decodeIfPresent(Float.self, forKey: .contrastPivot) ?? contrastPivot
        shadowTintRGB = try container.decodeIfPresent(SIMD3<Float>.self, forKey: .shadowTintRGB) ?? shadowTintRGB
        highlightTintRGB = try container.decodeIfPresent(SIMD3<Float>.self, forKey: .highlightTintRGB) ?? highlightTintRGB
        subtractiveDensity = try container.decodeIfPresent(Float.self, forKey: .subtractiveDensity) ?? subtractiveDensity
        saturation = try container.decodeIfPresent(Float.self, forKey: .saturation) ?? saturation
        lutID = try container.decodeIfPresent(String.self, forKey: .lutID)
        lutIntensity = try container.decodeIfPresent(Float.self, forKey: .lutIntensity) ?? lutIntensity
        filmToeLift = try container.decodeIfPresent(Float.self, forKey: .filmToeLift) ?? filmToeLift
        highlightRolloff = try container.decodeIfPresent(Float.self, forKey: .highlightRolloff) ?? highlightRolloff
        halationThreshold = try container.decodeIfPresent(Float.self, forKey: .halationThreshold) ?? halationThreshold
        halationStrength = try container.decodeIfPresent(Float.self, forKey: .halationStrength) ?? halationStrength
        halationRadius = try container.decodeIfPresent(Float.self, forKey: .halationRadius) ?? halationRadius
        halationTintRGB = try container.decodeIfPresent(SIMD3<Float>.self, forKey: .halationTintRGB) ?? halationTintRGB
        grainAmplitude = try container.decodeIfPresent(Float.self, forKey: .grainAmplitude) ?? grainAmplitude
        grainSizePx = try container.decodeIfPresent(Float.self, forKey: .grainSizePx) ?? grainSizePx
        grainChromaMix = try container.decodeIfPresent(Float.self, forKey: .grainChromaMix) ?? grainChromaMix
    }

    /// Clamped copy with finite values (guards against NaN/Inf from persisted JSON).
    func sanitized() -> FilmEditSidecar {
        func finite(_ value: Float, _ fallback: Float, _ range: ClosedRange<Float>) -> Float {
            let v = value.isFinite ? value : fallback
            return min(max(v, range.lowerBound), range.upperBound)
        }
        func finiteVector(_ vector: SIMD3<Float>, range: ClosedRange<Float>) -> SIMD3<Float> {
            SIMD3(
                finite(vector.x, 0, range),
                finite(vector.y, 0, range),
                finite(vector.z, 0, range)
            )
        }
        var copy = self
        copy.exposureEV = finite(exposureEV, 0, -6...6)
        copy.temperatureShift = finite(temperatureShift, 0, -1...1)
        copy.tintShift = finite(tintShift, 0, -1...1)
        copy.logContrast = finite(logContrast, 1, 0.6...1.6)
        copy.contrastPivot = finite(contrastPivot, 0.18, 0.05...0.5)
        copy.shadowTintRGB = SIMD3(
            finite(shadowTintRGB.x, 0, -0.5...0.5),
            finite(shadowTintRGB.y, 0, -0.5...0.5),
            finite(shadowTintRGB.z, 0, -0.5...0.5)
        )
        copy.highlightTintRGB = SIMD3(
            finite(highlightTintRGB.x, 0, -0.5...0.5),
            finite(highlightTintRGB.y, 0, -0.5...0.5),
            finite(highlightTintRGB.z, 0, -0.5...0.5)
        )
        copy.subtractiveDensity = finite(subtractiveDensity, 0.25, 0...1)
        copy.saturation = finite(saturation, 1, 0...2)
        copy.lutIntensity = finite(lutIntensity, 1, 0...1)
        copy.filmToeLift = finite(filmToeLift, 0.012, 0...0.08)
        copy.highlightRolloff = finite(highlightRolloff, 0.82, 0.35...0.98)
        copy.halationThreshold = finite(halationThreshold, 0.85, 0...2)
        copy.halationStrength = finite(halationStrength, 0.35, 0...1.5)
        copy.halationRadius = finite(halationRadius, 2.5, 0.5...8)
        copy.halationTintRGB = finiteVector(halationTintRGB, range: 0...1)
        copy.grainAmplitude = finite(grainAmplitude, 0.035, 0...0.2)
        copy.grainSizePx = finite(grainSizePx, 1.6, 0.5...8)
        copy.grainChromaMix = finite(grainChromaMix, 0.2, 0...1)
        return copy
    }

    /// Builds the editor sidecar from the Stage 8 Film Lab values + camera white balance so
    /// captures persist a consistent Chromagraph look in `session.json`.
    static func from(
        exposureEV: Float,
        temperatureShift: Float,
        tintShift: Float,
        logContrast: Float,
        halationStrength: Float,
        grainAmplitude: Float,
        filmToeLift: Float = 0.012,
        highlightRolloff: Float = 0.82
    ) -> FilmEditSidecar {
        var sidecar = FilmEditSidecar()
        sidecar.exposureEV = exposureEV
        sidecar.temperatureShift = temperatureShift
        sidecar.tintShift = tintShift
        sidecar.logContrast = logContrast
        sidecar.halationStrength = halationStrength
        sidecar.grainAmplitude = grainAmplitude
        sidecar.filmToeLift = filmToeLift
        sidecar.highlightRolloff = highlightRolloff
        return sidecar.sanitized()
    }
}

/// 16-byte-aligned Chromagraph uniform block (128 bytes) mirrored field-for-field in
/// `Shaders/ChromagraphFilmShaders.metal`. Swift `SIMD4<Float>` matches Metal `float4`.
struct ChromagraphUniforms: Sendable, Equatable {
    var exposureMultiplier: Float
    var temperatureShift: Float
    var tintShift: Float
    var logContrast: Float
    var contrastPivot: Float
    var subtractiveDensity: Float
    var saturation: Float
    var lutIntensity: Float
    var shadowTint: SIMD4<Float>
    var highlightTint: SIMD4<Float>
    var halationTint: SIMD4<Float>
    var halationThreshold: Float
    var halationStrength: Float
    var filmToeLift: Float
    var highlightRolloff: Float
    var grainAmplitude: Float
    var grainSizePx: Float
    var grainChromaMix: Float
    var sourceScaleFactor: Float
    var has3DLUT: UInt32
    var lutDimension: UInt32
    var seed: UInt32
    var pad0: UInt32

    /// Builds the exact ABI block consumed by every Chromagraph kernel.
    static func make(
        sidecar: FilmEditSidecar,
        sourceScaleFactor: Float,
        seed: UInt32 = 1337,
        lutDimension: Int? = nil
    ) -> ChromagraphUniforms {
        let clean = sidecar.sanitized()
        let dimension = UInt32(max(lutDimension ?? 0, 0))
        return ChromagraphUniforms(
            exposureMultiplier: pow(2.0, clean.exposureEV),
            temperatureShift: clean.temperatureShift,
            tintShift: clean.tintShift,
            logContrast: clean.logContrast,
            contrastPivot: clean.contrastPivot,
            subtractiveDensity: clean.subtractiveDensity,
            saturation: clean.saturation,
            lutIntensity: clean.lutIntensity,
            shadowTint: SIMD4(clean.shadowTintRGB, 0),
            highlightTint: SIMD4(clean.highlightTintRGB, 0),
            halationTint: SIMD4(clean.halationTintRGB, 0),
            halationThreshold: clean.halationThreshold,
            halationStrength: clean.halationStrength,
            filmToeLift: clean.filmToeLift,
            highlightRolloff: clean.highlightRolloff,
            grainAmplitude: clean.grainAmplitude,
            grainSizePx: clean.grainSizePx,
            grainChromaMix: clean.grainChromaMix,
            sourceScaleFactor: max(sourceScaleFactor.isFinite ? sourceScaleFactor : 1.0, 0.05),
            has3DLUT: dimension >= 2 ? 1 : 0,
            lutDimension: dimension >= 2 ? dimension : 2,
            seed: seed,
            pad0: 0
        )
    }
}

/// `.cube` parser failures.
enum CubeLUTError: Error, LocalizedError, Sendable, Equatable {
    case invalidHeader
    case mismatchedEntryCount(expected: Int, actual: Int)
    case textureAllocationFailed

    var errorDescription: String? {
        switch self {
        case .invalidHeader:
            "Invalid .cube 3D LUT header (missing LUT_3D_SIZE > 1)."
        case .mismatchedEntryCount(let expected, let actual):
            "Expected \(expected) .cube LUT entries, found \(actual)."
        case .textureAllocationFailed:
            "Failed to allocate the 3D LUT MTLTexture."
        }
    }
}

/// Parsed 3D `.cube` LUT in RGBA16Float layout ready for a `.type3D` `MTLTexture`.
struct ParsedCubeLUT: Sendable, Equatable {
    let dimension: Int
    let title: String?
    let rgbaFloat16Values: [Float16]
}

/// Adobe `.cube` 3D LUT parser (exact tetrahedral interpolation input).
enum CubeLUTParser {
    /// Parses a `.cube` text into a validated RGBA16Float table.
    ///
    /// Accepts `TITLE`, comments (`#`), `DOMAIN_MIN` / `DOMAIN_MAX`, and `LUT_3D_SIZE n` followed
    /// by exactly `n³` red-fastest `R G B` rows. Rejects missing / 1D headers and truncated or
    /// over-long tables with typed `CubeLUTError`.
    static func parse(_ text: String) throws -> ParsedCubeLUT {
        var size = 0
        var title: String?
        var rgb: [Float] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let upper = line.uppercased()
            if upper.hasPrefix("TITLE") {
                if let firstQuote = line.firstIndex(of: "\""),
                   let lastQuote = line.lastIndex(of: "\""),
                   firstQuote < lastQuote {
                    title = String(line[line.index(after: firstQuote)..<lastQuote])
                }
                continue
            }
            if upper.hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                size = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
                if size > 1 {
                    rgb.reserveCapacity(size * size * size * 3)
                }
                continue
            }
            if upper.hasPrefix("LUT_1D_SIZE") || upper.hasPrefix("DOMAIN_MIN") || upper.hasPrefix("DOMAIN_MAX") {
                continue
            }
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count >= 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                guard r.isFinite, g.isFinite, b.isFinite else { continue }
                rgb.append(r)
                rgb.append(g)
                rgb.append(b)
            }
        }
        guard size > 1 else { throw CubeLUTError.invalidHeader }
        let expectedEntries = size * size * size
        let actualEntries = rgb.count / 3
        guard rgb.count == expectedEntries * 3 else {
            throw CubeLUTError.mismatchedEntryCount(expected: expectedEntries, actual: actualEntries)
        }
        var rgba = [Float16]()
        rgba.reserveCapacity(expectedEntries * 4)
        let one = Float16(1.0)
        for index in 0..<expectedEntries {
            rgba.append(Float16(rgb[index * 3]))
            rgba.append(Float16(rgb[index * 3 + 1]))
            rgba.append(Float16(rgb[index * 3 + 2]))
            rgba.append(one)
        }
        return ParsedCubeLUT(dimension: size, title: title, rgbaFloat16Values: rgba)
    }

    /// Creates a `.type3D` `rgba16Float` texture (red-fastest x, green y, blue z/slice).
    static func makeTexture3D(from parsed: ParsedCubeLUT, device: MTLDevice) throws -> MTLTexture {
        let size = parsed.dimension
        guard size > 1, parsed.rgbaFloat16Values.count == size * size * size * 4 else {
            throw CubeLUTError.mismatchedEntryCount(
                expected: max(size, 2) * max(size, 2) * max(size, 2),
                actual: parsed.rgbaFloat16Values.count / 4
            )
        }
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = size
        descriptor.height = size
        descriptor.depth = size
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw CubeLUTError.textureAllocationFailed
        }
        parsed.rgbaFloat16Values.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(
                    region: MTLRegionMake3D(0, 0, 0, size, size, size),
                    mipmapLevel: 0,
                    slice: 0,
                    withBytes: base,
                    bytesPerRow: size * 8,
                    bytesPerImage: size * size * 8
                )
            }
        }
        return texture
    }

    /// Generates an identity 3D LUT `.cube` text (used by parity / round-trip tests).
    static func identityCube(dimension: Int) -> String {
        let size = max(dimension, 2)
        var lines = ["TITLE \"Identity \(size)\"", "LUT_3D_SIZE \(size)"]
        let scale = 1.0 / Double(size - 1)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    lines.append(String(format: "%.6f %.6f %.6f", Double(r) * scale, Double(g) * scale, Double(b) * scale))
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}
