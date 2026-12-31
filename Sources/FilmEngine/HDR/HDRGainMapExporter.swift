import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Metal

/// Mirrors `struct HDRGainMapUniforms` in `HDRGainMap.metal` (32 bytes, 16-byte aligned).
struct HDRGainMapUniforms: Sendable, Equatable {
    /// x=sdrWidth, y=sdrHeight, z=mapWidth, w=mapHeight
    var image: SIMD4<UInt32>
    /// x=headroomStops, y=maxLinearGain, z=specularThreshold(1.0), w=softKnee(0.25)
    var params: SIMD4<Float>

    init(image: SIMD4<UInt32> = .zero, params: SIMD4<Float> = .zero) {
        self.image = image
        self.params = params
    }

    static func make(
        sdrWidth: Int,
        sdrHeight: Int,
        mapWidth: Int,
        mapHeight: Int,
        headroomStops: Float
    ) -> HDRGainMapUniforms {
        let stops = ProOpticsSettings.sanitizedHeadroom(headroomStops)
        return HDRGainMapUniforms(
            image: SIMD4<UInt32>(
                UInt32(clamping: max(sdrWidth, 0)),
                UInt32(clamping: max(sdrHeight, 0)),
                UInt32(clamping: max(mapWidth, 0)),
                UInt32(clamping: max(mapHeight, 0))
            ),
            params: SIMD4<Float>(stops, pow(2.0, stops), 1.0, 0.25)
        )
    }
}

/// Compact quarter-resolution gain map bitmap (single-channel 8-bit, `bytesPerRow` 4-byte aligned).
struct HDRGainMapBitmap: Sendable, Equatable {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    /// Row-major 8-bit encoded gain samples (`log2(gainLinear) / headroomStops` in `[0, 255]`).
    let pixels: Data
    let headroomStops: Float
    let maxLinearGain: Float

    /// `true` when at least one pixel carries positive highlight gain.
    var hasSpecularGain: Bool {
        guard width > 0, height > 0 else { return false }
        return pixels.contains(where: { $0 != 0 })
    }

    /// Byte at `(x, y)` or `0` when out of bounds.
    func byte(x: Int, y: Int) -> UInt8 {
        guard x >= 0, x < width, y >= 0, y < height else { return 0 }
        let index = y * bytesPerRow + x
        guard index >= 0, index < pixels.count else { return 0 }
        return pixels[pixels.startIndex + index]
    }
}

/// Errors raised by the Stage 13A HDR gain map exporter.
enum HDRGainMapError: Error, LocalizedError, Sendable, Equatable {
    case metalUnavailable
    case libraryUnavailable
    case functionMissing(String)
    case pipelineCreationFailed(String)
    case textureAllocationFailed
    case encoderUnavailable
    case commandBufferFailed(String)
    case invalidInput(String)

    var errorDescription: String? {
        switch self {
        case .metalUnavailable: "Metal is unavailable on this device."
        case .libraryUnavailable: "The default Metal shader library could not be loaded."
        case .functionMissing(let name): "Metal shader function '\(name)' was not found in default.metallib."
        case .pipelineCreationFailed(let detail): "HDR gain map pipeline creation failed: \(detail)"
        case .textureAllocationFailed: "Metal could not allocate an HDR gain map texture."
        case .encoderUnavailable: "Metal could not create an HDR gain map compute encoder."
        case .commandBufferFailed(let detail): "HDR gain map command buffer failed: \(detail)"
        case .invalidInput(let detail): "Invalid HDR gain map input: \(detail)"
        }
    }
}

/// Stage 13A ISO 21496-1 HDR Gain Map exporter.
///
/// * **Compact Metal kernel** computes a single-channel quarter-resolution gain map comparing the
///   pre-display scene-linear HDR highlight energy against the rendered SDR base luminance.
/// * **SDR base stays exact:** the exporter never alters the SDR image; it only produces the
///   auxiliary gain map bitmap + ISO 21496-1 metadata for `PhotoKitSaver` to embed alongside the
///   untouched SDR encode.
/// * `headroomStops` is snapped to `2.0` / `2.5` / `3.0`.
final class HDRGainMapExporter: @unchecked Sendable {
    static let rawKernelName = "hdrGainMapKernel"
    static let smoothKernelName = "hdrGainMapSmoothKernel"
    static let shared: HDRGainMapExporter? = try? HDRGainMapExporter()

    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let rawPipeline: MTLComputePipelineState
    private let smoothPipeline: MTLComputePipelineState

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice(), library: MTLLibrary? = nil) throws {
        guard let device else {
            throw HDRGainMapError.metalUnavailable
        }
        let metalLibrary: MTLLibrary
        if let library {
            metalLibrary = library
        } else if let defaultLibrary = device.makeDefaultLibrary() {
            metalLibrary = defaultLibrary
        } else if let bundleLibrary = try? device.makeDefaultLibrary(bundle: .main) {
            metalLibrary = bundleLibrary
        } else {
            throw HDRGainMapError.libraryUnavailable
        }
        func makePipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let function = metalLibrary.makeFunction(name: name) else {
                throw HDRGainMapError.functionMissing(name)
            }
            do {
                return try device.makeComputePipelineState(function: function)
            } catch {
                throw HDRGainMapError.pipelineCreationFailed("\(name): \(error.localizedDescription)")
            }
        }
        self.rawPipeline = try makePipeline(Self.rawKernelName)
        self.smoothPipeline = try makePipeline(Self.smoothKernelName)
        guard let queue = device.makeCommandQueue() else {
            throw HDRGainMapError.commandBufferFailed("Unable to create command queue.")
        }
        self.device = device
        self.commandQueue = queue
    }

    // MARK: - Metal gain map

    /// Computes a compact quarter-resolution gain map from a pre-display scene-linear HDR texture
    /// and the rendered SDR display texture. Returns `nil` when the scene has no specular content
    /// above SDR white (existing SDR encode path stays untouched).
    func makeGainMap(
        hdrLinearTexture: MTLTexture,
        sdrDisplayTexture: MTLTexture,
        headroomStops: Float
    ) async throws -> HDRGainMapBitmap? {
        let width = sdrDisplayTexture.width
        let height = sdrDisplayTexture.height
        guard width > 0, height > 0,
              hdrLinearTexture.width == width, hdrLinearTexture.height == height else {
            throw HDRGainMapError.invalidInput("HDR/SDR texture dimensions must match.")
        }
        let mapWidth = max(width / 4, 1)
        let mapHeight = max(height / 4, 1)
        let stops = ProOpticsSettings.sanitizedHeadroom(headroomStops)
        let uniforms = HDRGainMapUniforms.make(
            sdrWidth: width,
            sdrHeight: height,
            mapWidth: mapWidth,
            mapHeight: mapHeight,
            headroomStops: stops
        )
        let rawTexture = try makeTexture(width: mapWidth, height: mapHeight, pixelFormat: .r32Float)
        let smoothTexture = try makeTexture(width: mapWidth, height: mapHeight, pixelFormat: .r8Unorm)
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw HDRGainMapError.commandBufferFailed("Unable to allocate command buffer.")
        }
        guard let rawEncoder = commandBuffer.makeComputeCommandEncoder() else {
            throw HDRGainMapError.encoderUnavailable
        }
        rawEncoder.setComputePipelineState(rawPipeline)
        rawEncoder.setTexture(hdrLinearTexture, index: 0)
        rawEncoder.setTexture(sdrDisplayTexture, index: 1)
        rawEncoder.setBytes([uniforms], length: MemoryLayout<HDRGainMapUniforms>.stride, index: 0)
        rawEncoder.setTexture(rawTexture, index: 2)
        dispatch(encoder: rawEncoder, width: mapWidth, height: mapHeight)
        rawEncoder.endEncoding()

        guard let smoothEncoder = commandBuffer.makeComputeCommandEncoder() else {
            throw HDRGainMapError.encoderUnavailable
        }
        smoothEncoder.setComputePipelineState(smoothPipeline)
        smoothEncoder.setTexture(rawTexture, index: 0)
        smoothEncoder.setBytes([uniforms], length: MemoryLayout<HDRGainMapUniforms>.stride, index: 0)
        smoothEncoder.setTexture(smoothTexture, index: 1)
        dispatch(encoder: smoothEncoder, width: mapWidth, height: mapHeight)
        smoothEncoder.endEncoding()

        do {
            _ = try await commitAndAwaitMetalCommandBuffer(
                commandBuffer,
                timeoutSeconds: 10,
                label: "hdrGainMap"
            )
        } catch {
            throw HDRGainMapError.commandBufferFailed(error.localizedDescription)
        }
        let bitmap = try readBitmap(from: smoothTexture, width: mapWidth, height: mapHeight, headroomStops: stops)
        return bitmap.hasSpecularGain ? bitmap : nil
    }

    /// Real-Metal helper: builds linear HDR + display SDR textures from RGB arrays and runs the
    /// quarter-resolution Metal gain map kernels.
    func makeGainMap(
        hdrLinearRGB: [Float],
        sdrDisplayRGB: [Float],
        width: Int,
        height: Int,
        headroomStops: Float
    ) async throws -> HDRGainMapBitmap? {
        guard width > 0, height > 0,
              hdrLinearRGB.count >= width * height * 3,
              sdrDisplayRGB.count >= width * height * 3 else {
            throw HDRGainMapError.invalidInput("RGB buffers do not match dimensions.")
        }
        let hdrTexture = try makeRGBTexture(rgb: hdrLinearRGB, width: width, height: height)
        let sdrTexture = try makeRGBTexture(rgb: sdrDisplayRGB, width: width, height: height)
        return try await makeGainMap(
            hdrLinearTexture: hdrTexture,
            sdrDisplayTexture: sdrTexture,
            headroomStops: headroomStops
        )
    }

    /// CPU mirror of the quarter-resolution gain map kernels (used by the neutral bypass path and
    /// deterministic unit checks).
    static func makeGainMapCPU(
        hdrLinearRGB: [Float],
        sdrDisplayRGB: [Float],
        width: Int,
        height: Int,
        headroomStops: Float
    ) -> HDRGainMapBitmap? {
        guard width > 0, height > 0,
              hdrLinearRGB.count >= width * height * 3,
              sdrDisplayRGB.count >= width * height * 3 else {
            return nil
        }
        let stops = ProOpticsSettings.sanitizedHeadroom(headroomStops)
        let maxLinearGain = pow(2.0, stops)
        let mapWidth = max(width / 4, 1)
        let mapHeight = max(height / 4, 1)
        var raw = [Float](repeating: 0, count: mapWidth * mapHeight)
        for mapY in 0..<mapHeight {
            let y0 = (mapY * height) / mapHeight
            let y1 = min(max(((mapY + 1) * height) / mapHeight, y0 + 1), height)
            for mapX in 0..<mapWidth {
                let x0 = (mapX * width) / mapWidth
                let x1 = min(max(((mapX + 1) * width) / mapWidth, x0 + 1), width)
                var sumHDR: Float = 0
                var sumSDR: Float = 0
                var count: Float = 0
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let index = (y * width + x) * 3
                        let hdr = SIMD3<Float>(hdrLinearRGB[index], hdrLinearRGB[index + 1], hdrLinearRGB[index + 2])
                        let sdr = SIMD3<Float>(sdrDisplayRGB[index], sdrDisplayRGB[index + 1], sdrDisplayRGB[index + 2])
                        sumHDR += luma(hdr)
                        sumSDR += luma(sdr)
                        count += 1
                    }
                }
                let inv = 1 / max(count, 1)
                raw[mapY * mapWidth + mapX] = encodedGain(
                    lumaHDR: sumHDR * inv,
                    lumaSDR: sumSDR * inv,
                    headroomStops: stops,
                    maxLinearGain: maxLinearGain,
                    threshold: 1.0,
                    knee: 0.25
                )
            }
        }
        // 3x3 box smooth (center weight 2, orthogonal/diagonal 1) matching the Metal smooth kernel.
        var smoothed = [Float](repeating: 0, count: mapWidth * mapHeight)
        for y in 0..<mapHeight {
            for x in 0..<mapWidth {
                var sum: Float = 0
                var weight: Float = 0
                for dy in -1...1 {
                    let sy = min(max(y + dy, 0), mapHeight - 1)
                    for dx in -1...1 {
                        let sx = min(max(x + dx, 0), mapWidth - 1)
                        let w: Float = (dx == 0 && dy == 0) ? 2 : 1
                        sum += min(max(raw[sy * mapWidth + sx], 0), 1) * w
                        weight += w
                    }
                }
                let value = min(max(sum / max(weight, 1), 0), 1)
                smoothed[y * mapWidth + x] = value < 1e-5 ? 0 : value
            }
        }
        let bytesPerRow = ((mapWidth + 3) / 4) * 4
        var pixels = Data(count: bytesPerRow * mapHeight)
        for y in 0..<mapHeight {
            for x in 0..<mapWidth {
                let value = UInt8(clamping: Int((smoothed[y * mapWidth + x] * 255).rounded()))
                pixels[y * bytesPerRow + x] = value
            }
        }
        let bitmap = HDRGainMapBitmap(
            width: mapWidth,
            height: mapHeight,
            bytesPerRow: bytesPerRow,
            pixels: pixels,
            headroomStops: stops,
            maxLinearGain: maxLinearGain
        )
        return bitmap.hasSpecularGain ? bitmap : nil
    }

    // MARK: - ISO 21496-1 / Apple HDR gain map metadata & auxiliary data

    /// Builds the ISO 21496-1 (`hdrgm`) + Apple (`HDRGainMap`) XMP metadata for the gain map.
    ///
    /// Parsed from a canonical XMP packet rather than `CGImageMetadataSetValueWithPath` because
    /// ImageIO on iOS 26 rejects programmatically-created custom-namespace tags in auxiliary
    /// metadata with `kCMPhotoError_InvalidParameter` (-16990) and silently drops the gain map.
    static func makeGainMapMetadata(
        headroomStops: Float,
        maxLinearGain: Float
    ) -> CGImageMetadata? {
        let stops = ProOpticsSettings.sanitizedHeadroom(headroomStops)
        let stopsText = String(format: "%.6f", stops)
        let headroom = maxLinearGain.isFinite ? maxLinearGain : pow(2.0, stops)
        let headroomText = String(format: "%.6f", headroom)
        let xml = """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
           xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/"
           hdrgm:Version="1.0"
           hdrgm:GainMapMin="0"
           hdrgm:GainMapMax="\(stopsText)"
           hdrgm:Gamma="1"
           hdrgm:OffsetSDR="0"
           hdrgm:OffsetHDR="0"
           hdrgm:HDRCapacityMin="0"
           hdrgm:HDRCapacityMax="\(stopsText)"
           hdrgm:BaseRenditionIsHDR="False"
           xmlns:HDRGainMap="http://ns.apple.com/HDRGainMap/1.0/"
           HDRGainMap:HDRGainMapVersion="131072"
           HDRGainMap:HDRGainMapHeadroom="\(headroomText)"/>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
        guard let data = xml.data(using: .utf8) else { return nil }
        return CGImageMetadataCreateFromXMPData(data as CFData)
    }

    /// Builds the `kCGImageAuxiliaryDataTypeISOGainMap` auxiliary data info dictionary for ImageIO.
    static func auxiliaryDataInfo(for bitmap: HDRGainMapBitmap) -> CFDictionary? {
        guard bitmap.width > 0, bitmap.height > 0,
              bitmap.pixels.count >= bitmap.bytesPerRow * bitmap.height,
              let metadata = makeGainMapMetadata(
                  headroomStops: bitmap.headroomStops,
                  maxLinearGain: bitmap.maxLinearGain
              ) else {
            return nil
        }
        let description: [CFString: Any] = [
            kCGImagePropertyWidth: bitmap.width,
            kCGImagePropertyHeight: bitmap.height,
            kCGImagePropertyBytesPerRow: bitmap.bytesPerRow,
            kCGImagePropertyPixelFormat: kCVPixelFormatType_OneComponent8
        ]
        // Only the three documented keys are supplied (data, layout description, XMP metadata);
        // adding an explicit DeviceGray color space makes CMPhoto reject the auxiliary image on
        // iOS 26 with kCMPhotoError_InvalidParameter (-16990).
        let info: [CFString: Any] = [
            kCGImageAuxiliaryDataInfoData: bitmap.pixels as CFData,
            kCGImageAuxiliaryDataInfoDataDescription: description as CFDictionary,
            kCGImageAuxiliaryDataInfoMetadata: metadata
        ]
        return info as CFDictionary
    }

    /// Checks encoded bytes for ISO 21496-1 / Apple gain-map XMP markers (public ImageIO does
    /// not always return `kCGImageAuxiliaryDataInfoMetadata` on readback).
    static func encodedDataContainsGainMapMetadata(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        let bytes = [UInt8](data)
        let needles = [
            "http://ns.adobe.com/hdr-gain-map/1.0/",
            "hdrgm:Version",
            "HDRGainMapVersion"
        ]
        for needle in needles {
            let pattern = Array(needle.utf8)
            if pattern.isEmpty || pattern.count > bytes.count { continue }
            var matched = false
            for start in 0...(bytes.count - pattern.count) where bytes[start] == pattern[0] {
                var equal = true
                for offset in 1..<pattern.count where bytes[start + offset] != pattern[offset] {
                    equal = false
                    break
                }
                if equal {
                    matched = true
                    break
                }
            }
            if matched { return true }
        }
        return false
    }

    /// Reads back whether encoded image bytes carry an ISO 21496-1 or Apple HDR gain map.
    static func containsGainMapAuxiliaryData(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return false
        }
        return CGImageSourceCopyAuxiliaryDataInfoAtIndex(
            source,
            0,
            kCGImageAuxiliaryDataTypeISOGainMap
        ) != nil
    }

    // MARK: - Pure math mirror

    static func luma(_ rgb: SIMD3<Float>) -> Float {
        guard rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite else { return 0 }
        let clamped = SIMD3<Float>(max(rgb.x, 0), max(rgb.y, 0), max(rgb.z, 0))
        return 0.2126 * clamped.x + 0.7152 * clamped.y + 0.0722 * clamped.z
    }

    /// Pure mirror of `hdrGainEncoded` in `HDRGainMap.metal`.
    static func encodedGain(
        lumaHDR: Float,
        lumaSDR: Float,
        headroomStops: Float,
        maxLinearGain: Float,
        threshold: Float = 1.0,
        knee: Float = 0.25
    ) -> Float {
        guard headroomStops > 0, lumaHDR.isFinite, lumaHDR > threshold else { return 0 }
        let eps: Float = 1e-4
        let safeHDR = min(max(lumaHDR, 0), maxLinearGain)
        let safeSDR = max(lumaSDR.isFinite ? lumaSDR : 0, 0)
        let gainLinear = min(max((safeHDR + eps) / (safeSDR + eps), 1), maxLinearGain)
        let t = min(max((safeHDR - threshold) / max(knee, 1e-4), 0), 1)
        let specularWeight = t * t * (3 - 2 * t)
        let shapedGain = 1 + (gainLinear - 1) * specularWeight
        let encoded = min(max(log2(max(shapedGain, 1)) / headroomStops, 0), 1)
        return (encoded.isFinite && encoded >= 1e-5) ? encoded : 0
    }

    // MARK: - Metal helpers

    private func dispatch(encoder: MTLComputeCommandEncoder, width: Int, height: Int) {
        let groupWidth = 16
        let groupHeight = 16
        let groups = MTLSize(
            width: max((width + groupWidth - 1) / groupWidth, 1),
            height: max((height + groupHeight - 1) / groupHeight, 1),
            depth: 1
        )
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1))
    }

    private func makeTexture(width: Int, height: Int, pixelFormat: MTLPixelFormat) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: max(width, 1),
            height: max(height, 1),
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw HDRGainMapError.textureAllocationFailed
        }
        return texture
    }

    private func makeRGBTexture(rgb: [Float], width: Int, height: Int) throws -> MTLTexture {
        let texture = try makeTexture(width: width, height: height, pixelFormat: .rgba32Float)
        var rgba = [Float](repeating: 1, count: width * height * 4)
        for index in 0..<(width * height) {
            rgba[index * 4] = rgb[index * 3]
            rgba[index * 4 + 1] = rgb[index * 3 + 1]
            rgba[index * 4 + 2] = rgb[index * 3 + 2]
            rgba[index * 4 + 3] = 1
        }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        rgba.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(
                    region: region,
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: width * 4 * MemoryLayout<Float>.stride
                )
            }
        }
        return texture
    }

    private func readBitmap(
        from texture: MTLTexture,
        width: Int,
        height: Int,
        headroomStops: Float
    ) throws -> HDRGainMapBitmap {
        var tight = [UInt8](repeating: 0, count: width * height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        tight.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress {
                texture.getBytes(base, bytesPerRow: width, from: region, mipmapLevel: 0)
            }
        }
        let bytesPerRow = ((width + 3) / 4) * 4
        var pixels = Data(count: bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                pixels[y * bytesPerRow + x] = tight[y * width + x]
            }
        }
        return HDRGainMapBitmap(
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            pixels: pixels,
            headroomStops: headroomStops,
            maxLinearGain: pow(2.0, headroomStops)
        )
    }
}
