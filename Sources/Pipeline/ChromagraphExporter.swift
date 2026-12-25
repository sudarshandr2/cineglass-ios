import CoreGraphics
import Foundation
import Metal

/// Optional working aspect-ratio crop applied to a Chromagraph export.
struct AspectCropRequest: Sendable, Equatable {
    let option: AspectRatioOption
    let lensNativeGuide: String
    let orientation: CameraInterfaceOrientation
}

/// Result of a Chromagraph scene-linear DNG export.
struct ChromagraphExportResult: @unchecked Sendable {
    let width: Int
    let height: Int
    /// Display-encoded Display P3 RGB floats (`0...1`, row-major).
    let displayRGB: [Float]
    /// 10-bit HEIC (Display P3) or Display P3 JPEG fallback with full EXIF metadata.
    let encodedData: Data
    let renderMilliseconds: Double
    let isProxy: Bool
    let cropped: Bool
    let sidecar: FilmEditSidecar
}

/// Errors from the Chromagraph export service.
enum ChromagraphExporterError: Error, LocalizedError, Sendable, Equatable {
    case engineUnavailable
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .engineUnavailable: "The Chromagraph Metal film engine is unavailable on this device."
        case .encodingFailed: "CineGlass could not encode the Display P3 Chromagraph export."
        }
    }
}

/// Connects the real Stage 9B engines into one non-destructive export path:
/// untouched DNG bytes -> `SceneLinearDecoder` (ACEScg scene-linear) -> `FilmPipelineEngine`
/// (Chromagraph film graph + optional 3D LUT + pixel-locked grain) -> optional working aspect crop
/// -> 10-bit Display P3 HEIC with full EXIF metadata (Display P3 JPEG fallback).
actor ChromagraphExporter {
    static let shared: ChromagraphExporter? = {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() ?? (try? device.makeDefaultLibrary(bundle: .main)) else {
            return nil
        }
        return try? ChromagraphExporter(device: device, commandQueue: queue, library: library)
    }()

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let decoder: SceneLinearDecoder
    private let engine: FilmPipelineEngine

    init(device: MTLDevice, commandQueue: MTLCommandQueue, library: MTLLibrary) throws {
        self.device = device
        self.commandQueue = commandQueue
        self.decoder = SceneLinearDecoder(device: device, commandQueue: commandQueue, workingSpace: .acesCG)
        self.engine = try FilmPipelineEngine(device: device, commandQueue: commandQueue, library: library)
    }

    /// Renders `dngData` with `sidecar` at full sensor resolution (or a proxy when `maxLongEdge`
    /// is set), optionally applies a working aspect crop, and encodes Display P3 HEIC/JPEG.
    func export(
        dngData: Data,
        label: String,
        sidecar: FilmEditSidecar,
        metadata: CaptureMetadata,
        filmTag: FilmExifTag,
        lutCubeText: String? = nil,
        maxLongEdge: CGFloat? = nil,
        crop: AspectCropRequest? = nil
    ) async throws -> ChromagraphExportResult {
        let clock = ContinuousClock()
        let start = clock.now
        let decoded: DecodedLinearNegative
        if let maxLongEdge {
            decoded = try await decoder.decodeProxy(dngData: dngData, label: label, maxLongEdge: maxLongEdge)
        } else {
            decoded = try await decoder.decodeFullResolution(dngData: dngData, label: label)
        }
        let rendered = try await engine.renderForReadback(source: decoded, sidecar: sidecar, lutCubeText: lutCubeText)
        var rgb = FilmPipelineEngine.rgb(fromRGBA: rendered.rgba)
        var width = rendered.width
        var height = rendered.height
        var didCrop = false
        if let crop {
            let aspect = AspectCropper.orientedAspect(
                option: crop.option,
                lensNativeGuide: crop.lensNativeGuide,
                orientation: crop.orientation
            )
            let rect = AspectCropper.centeredCropRect(width: width, height: height, aspectWidthOverHeight: aspect)
            let isFullFrame = rect.width >= width && rect.height >= height
            if !isFullFrame,
               let cropped = AspectCropper.cropRGB(rgb, width: width, height: height, to: rect) {
                rgb = cropped.rgb
                width = cropped.width
                height = cropped.height
                didCrop = true
            }
        }
        let encoded = try FilmPipelineEngine.encodeDisplayP3HEIC(
            displayRGB: rgb,
            width: width,
            height: height,
            metadata: metadata,
            filmTag: filmTag
        )
        let elapsed = start.duration(to: clock.now).components
        let milliseconds = Double(elapsed.seconds) * 1000.0 + Double(elapsed.attoseconds) / 1e15
        return ChromagraphExportResult(
            width: width,
            height: height,
            displayRGB: rgb,
            encodedData: encoded,
            renderMilliseconds: milliseconds,
            isProxy: decoded.isProxy,
            cropped: didCrop,
            sidecar: sidecar
        )
    }
}
