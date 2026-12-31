import Foundation

/// Canonical owner for Metal-exact 33×33×33 Iridas `.cube` 3D LUT export.
///
/// The lattice is evaluated by running the exact Stage 10E `SpectralFilmV3` point kernel
/// (`spectralV3PointKernel`) on the GPU: deep-shadow chroma stabilization → row-normalized 3×3
/// spectral sensitization matrix → process-specific H&D curve → OKLab 6-sector hue/sat +
/// saturation-by-tone + split-toning + gamut-safe compression, with the active Printer Lights
/// R/G/B, exposure, contrast and saturation overrides folded in. Spatial-only passes (halation,
/// grain, spatial DIR) are naturally excluded because the point kernel never runs them.
///
/// Serialization follows the Iridas `.cube` specification strictly: header (`TITLE`,
/// `LUT_3D_SIZE 33`, `DOMAIN_MIN`, `DOMAIN_MAX`) followed by `35,937` RGB rows in **R-fastest**
/// order (`for b { for g { for r } }`, `index = r + 33*g + 33*33*b`), every value clamped to a
/// finite `[0.0, 1.0]` and formatted with POSIX `%.6f %.6f %.6f` (never locale commas).
enum CubeLUTExporter {
    /// Output display target for the `.cube` LUT (both use the IEC 61966-2-1 transfer curve).
    enum Target: String, Sendable, CaseIterable, Equatable {
        /// Universal Rec.709 / sRGB display target for DaVinci Resolve, Premiere, FCP and stills.
        case rec709
        /// Display P3 display target (Apple displays / wide-gamut grading).
        case displayP3

        /// Human-readable header space label.
        var spaceLabel: String {
            switch self {
            case .rec709: "sRGB/Rec.709"
            case .displayP3: "Display P3"
            }
        }

        /// Filename component (`CineGlass_<StockCode>_<Rec709|P3>_33.cube`).
        var fileComponent: String {
            switch self {
            case .rec709: "Rec709"
            case .displayP3: "P3"
            }
        }
    }

    enum ExportError: Error, LocalizedError, Sendable, Equatable {
        case invalidLattice(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidLattice(let detail): "Invalid LUT lattice: \(detail)"
            case .writeFailed(let detail): "Couldn't write LUT file: \(detail)"
            }
        }
    }

    /// Iridas 3D LUT edge size (33³ = 35,937 entries).
    static let lutSize = 33
    static let entryCount = lutSize * lutSize * lutSize
    /// Compact lattice texture dimensions: width `33 × 33 = 1089` (r + 33*g), height `33` (b).
    static let latticeWidth = lutSize * lutSize
    static let latticeHeight = lutSize

    // Display P3 (D65) ↔ linear sRGB (D65) matrices — identical to SpectralFilmV3Common.h.
    private static let p3ToSRGB: (r: SIMD3<Double>, g: SIMD3<Double>, b: SIMD3<Double>) = (
        SIMD3<Double>(1.22494018, -0.22494018, 0.0),
        SIMD3<Double>(-0.04205695, 1.04205695, 0.0),
        SIMD3<Double>(-0.01963755, -0.07863605, 1.09827360)
    )
    private static let srgbToP3: (r: SIMD3<Double>, g: SIMD3<Double>, b: SIMD3<Double>) = (
        SIMD3<Double>(0.82246196564, 0.17753803436, 0.0),
        SIMD3<Double>(0.03319419516, 0.96680580484, 0.0),
        SIMD3<Double>(0.017082627101, 0.072397444167, 0.910519928732)
    )

    // MARK: - Public API

    /// Generates the full `.cube` text for `stock` by baking the exact Stage 10E point kernel.
    /// - Parameters:
    ///   - stock: Catalog film stock whose explicit `SpectralStockParams` are baked.
    ///   - params: Optional explicit parameters (defaults to `SpectralFilmV3Stocks.params(for:)`).
    ///   - overrides: Active Film Lab overrides (negative EV, printer lights, contrast, saturation).
    ///   - target: Output display target (Rec.709/sRGB default or Display P3).
    ///   - pipeline: Optional existing Spectral V3 actor (tests/reuse); created on demand.
    static func makeLUT(
        stock: FilmStockProfile,
        params: SpectralStockParams? = nil,
        overrides: LabTimingOverrides = LabTimingOverrides(),
        target: Target = .rec709,
        pipeline: SpectralFilmV3Pipeline? = nil
    ) async throws -> String {
        let resolved = params ?? SpectralFilmV3Stocks.params(for: stock)
        let lattice = makeLatticeLinearRGB(target: target)
        let spectral: SpectralFilmV3Pipeline
        if let pipeline {
            spectral = pipeline
        } else {
            spectral = try SpectralFilmV3Pipeline()
        }
        let linearSRGB = try await spectral.evaluatePointLUT(
            linearRGB: lattice,
            width: latticeWidth,
            height: latticeHeight,
            params: resolved,
            overrides: overrides
        )
        return try serialize(
            linearSRGB: linearSRGB,
            stock: stock,
            params: resolved,
            target: target
        )
    }

    /// Builds the 33³ input lattice as scene-linear working-space RGB (linear sRGB/Rec.709
    /// primaries) in strict R-fastest order (`for b { for g { for r } }`). Lattice coordinates are
    /// decoded from the target display transfer (sRGB/Rec.709 and Display P3 share IEC 61966-2-1);
    /// Display P3 coordinates are converted from linear P3 to linear sRGB.
    static func makeLatticeLinearRGB(target: Target, size: Int = lutSize) -> [Float] {
        let edge = max(size, 2)
        let denominator = Double(edge - 1)
        var output = [Float](repeating: 0, count: edge * edge * edge * 3)
        var index = 0
        for b in 0..<edge {
            let linearB = srgbToLinear(Double(b) / denominator)
            for g in 0..<edge {
                let linearG = srgbToLinear(Double(g) / denominator)
                for r in 0..<edge {
                    let linearR = srgbToLinear(Double(r) / denominator)
                    let working = workingSpaceLinearRGB(
                        r: linearR,
                        g: linearG,
                        b: linearB,
                        target: target
                    )
                    output[index * 3] = Float(working.x)
                    output[index * 3 + 1] = Float(working.y)
                    output[index * 3 + 2] = Float(working.z)
                    index += 1
                }
            }
        }
        return output
    }

    /// Serializes linear sRGB point-kernel outputs into a complete Iridas `.cube` document.
    /// Enforces strict R-fastest ordering and formats every finite `[0, 1]` value to 6 decimals.
    static func serialize(
        linearSRGB: [Float],
        size: Int = lutSize,
        stock: FilmStockProfile,
        params: SpectralStockParams,
        target: Target
    ) throws -> String {
        let edge = size
        guard edge >= 2 else {
            throw ExportError.invalidLattice("LUT size must be at least 2 (got \(edge)).")
        }
        let count = edge * edge * edge
        guard linearSRGB.count == count * 3 else {
            throw ExportError.invalidLattice(
                "Expected \(count * 3) linear RGB components, got \(linearSRGB.count)."
            )
        }
        var lines: [String] = [
            "# Generated by CineGlass",
            "# Stock: \(sanitizedHeaderText(stock.displayName)) (\(sanitizedHeaderText(stock.id))) | Process: \(processLabel(for: params.processType)) | Space: \(target.spaceLabel)",
            "TITLE \"\(sanitizedTitle(for: stock))\"",
            "LUT_3D_SIZE \(edge)",
            "DOMAIN_MIN 0.000000 0.000000 0.000000",
            "DOMAIN_MAX 1.000000 1.000000 1.000000"
        ]
        lines.reserveCapacity(6 + count)
        let posix = Locale(identifier: "en_US_POSIX")
        for b in 0..<edge {
            for g in 0..<edge {
                for r in 0..<edge {
                    let index = r + edge * g + edge * edge * b
                    let linear = SIMD3<Float>(
                        finiteOrZero(linearSRGB[index * 3]),
                        finiteOrZero(linearSRGB[index * 3 + 1]),
                        finiteOrZero(linearSRGB[index * 3 + 2])
                    )
                    let encoded = displayEncodedRGB(linearSRGB: linear, target: target)
                    let line = String(
                        format: "%.6f %.6f %.6f",
                        locale: posix,
                        arguments: [encoded.x, encoded.y, encoded.z]
                    )
                    lines.append(line)
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Converts linear sRGB/Rec.709 point-kernel output to display-encoded RGB in `target`.
    /// Shared by `.cube` serialization and the Stage 12A live Spectral 3D LUT baker so both
    /// Display P3 outputs use the exact same matrices and IEC 61966-2-1 OETF.
    static func displayEncodedRGB(
        linearSRGB: SIMD3<Float>,
        target: Target
    ) -> SIMD3<Double> {
        let linear = SIMD3<Double>(
            Double(finiteOrZero(linearSRGB.x)),
            Double(finiteOrZero(linearSRGB.y)),
            Double(finiteOrZero(linearSRGB.z))
        )
        let targetLinear: SIMD3<Double>
        switch target {
        case .rec709:
            targetLinear = linear
        case .displayP3:
            targetLinear = multiply(srgbToP3, linear)
        }
        return SIMD3<Double>(
            linearToSRGB(targetLinear.x),
            linearToSRGB(targetLinear.y),
            linearToSRGB(targetLinear.z)
        )
    }

    /// Writes the `.cube` text to a sanitized temporary file for the system Share sheet.
    static func writeTemporaryFile(
        _ cubeText: String,
        stock: FilmStockProfile,
        target: Target,
        directory: URL? = nil
    ) throws -> URL {
        let fileManager = FileManager.default
        let folder = directory ?? fileManager.temporaryDirectory
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(
                fileName(stockID: stock.id, target: target),
                isDirectory: false
            )
            try Data(cubeText.utf8).write(to: url, options: .atomic)
            return url
        } catch {
            throw ExportError.writeFailed(error.localizedDescription)
        }
    }

    /// Sanitized export filename (`CineGlass_<StockCode>_Rec709_33.cube` / `..._P3_33.cube`).
    static func fileName(stockID: String, target: Target) -> String {
        "CineGlass_\(sanitizedStockCode(stockID))_\(target.fileComponent)_\(lutSize).cube"
    }

    /// `TITLE` value: sanitized stock display name (quotes/control characters removed).
    static func sanitizedTitle(for stock: FilmStockProfile) -> String {
        let cleaned = sanitizedHeaderText(stock.displayName)
        return cleaned.isEmpty ? "CineGlass Stock" : "CineGlass \(cleaned)"
    }

    /// Header process label for the Stage 10E `processType` enum.
    static func processLabel(for processType: UInt32) -> String {
        switch processType {
        case 0: "ECN-2"
        case 1: "C-41"
        case 2: "E-6"
        case 3: "B&W"
        default: "ECN-2"
        }
    }

    // MARK: - Transfer & matrix helpers

    /// IEC 61966-2-1 sRGB/Rec.709/Display P3 EOTF (encoded → linear).
    static func srgbToLinear(_ value: Double) -> Double {
        let c = min(max(value.isFinite ? value : 0, 0), 1)
        if c <= 0.04045 { return c / 12.92 }
        return pow((c + 0.055) / 1.055, 2.4)
    }

    /// IEC 61966-2-1 sRGB/Rec.709/Display P3 OETF (linear → encoded, clamped to `[0, 1]`).
    static func linearToSRGB(_ value: Double) -> Double {
        let c = min(max(value.isFinite ? value : 0, 0), 1)
        if c <= 0.0031308 { return 12.92 * c }
        return 1.055 * pow(c, 1.0 / 2.4) - 0.055
    }

    private static func workingSpaceLinearRGB(
        r: Double,
        g: Double,
        b: Double,
        target: Target
    ) -> SIMD3<Double> {
        let linear = SIMD3<Double>(r, g, b)
        switch target {
        case .rec709:
            return linear
        case .displayP3:
            // Display P3 linear → linear sRGB/Rec.709 working space (matches the kernel matrix).
            return multiply(p3ToSRGB, linear)
        }
    }

    private static func multiply(
        _ rows: (r: SIMD3<Double>, g: SIMD3<Double>, b: SIMD3<Double>),
        _ value: SIMD3<Double>
    ) -> SIMD3<Double> {
        SIMD3<Double>(
            rows.r.x * value.x + rows.r.y * value.y + rows.r.z * value.z,
            rows.g.x * value.x + rows.g.y * value.y + rows.g.z * value.z,
            rows.b.x * value.x + rows.b.y * value.y + rows.b.z * value.z
        )
    }

    private static func finiteOrZero(_ value: Float) -> Float {
        value.isFinite ? value : 0
    }

    // MARK: - Sanitization

    private static func sanitizedStockCode(_ raw: String) -> String {
        let mapped = raw.unicodeScalars.map { scalar -> String in
            let v = scalar.value
            let isDigit = v >= 48 && v <= 57
            let isUpper = v >= 65 && v <= 90
            let isLower = v >= 97 && v <= 122
            if isDigit || isUpper || isLower || v == 95 {
                return String(scalar)
            }
            return "_"
        }.joined()
        let trimmed = mapped.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return trimmed.isEmpty ? "Stock" : trimmed
    }

    private static func sanitizedHeaderText(_ raw: String) -> String {
        var result = ""
        var previousWasSpace = false
        for scalar in raw.unicodeScalars {
            let value = scalar.value
            let isControl = value < 32 || value == 127
            let isQuote = value == 34
            let replacement: String
            if isControl || isQuote {
                replacement = " "
            } else {
                replacement = String(scalar)
            }
            if replacement == " " {
                if previousWasSpace { continue }
                previousWasSpace = true
            } else {
                previousWasSpace = false
            }
            result.append(replacement)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
