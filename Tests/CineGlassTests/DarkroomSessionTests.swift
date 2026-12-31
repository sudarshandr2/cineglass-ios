import Foundation
import Testing
@testable import CineGlass

/// Stage 7 tests: non-destructive Darkroom session store (RAW + depth.bin + JSON + LRU),
/// PresetStore recipes, DarkroomState retroactive editing + generation-safe previews, and Apple
/// Depth Pro 2 metric conversion / manifest / local-import validation.
@Suite("Stage 7 Darkroom sessions, presets, state and Depth Pro 2 alignment")
struct DarkroomSessionTests {
    // MARK: - Helpers

    private func makeTempDirectory(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cineglass-stage7-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeMetadata(
        lensID: String = "hc_80_f28",
        lensEngraving: String = "HC 80mm F2.8",
        focal35: Double = 51.0,
        timestamp: Date = Date(timeIntervalSince1970: 1_780_000_000)
    ) -> CaptureMetadata {
        CaptureMetadata(
            lensID: lensID,
            lensEngraving: lensEngraving,
            exifFocalLength35mm: focal35,
            hardwareZoomFactor: 4.25,
            aperture: 2.8,
            shutterSeconds: 1.0 / 125.0,
            iso: 100,
            ev100: 12.0,
            focusMode: .auto,
            focusDistanceMeters: nil,
            whiteBalanceKelvin: 5500,
            whiteBalanceTint: 4,
            timestamp: timestamp
        )
    }

    private func makeDepthMap(
        width: Int,
        height: Int,
        source: DepthSource,
        focalLengthPx: Double,
        seed: Float = 0.05
    ) -> MetricDepthMap {
        var inverse = [Float](repeating: 0, count: width * height)
        for index in 0..<(width * height) {
            inverse[index] = seed + Float(index % 17) * 0.0125 + Float(index / max(width, 1)) * 0.002
        }
        return MetricDepthMap(
            width: width,
            height: height,
            inverseDepth: inverse,
            focalLengthPx: focalLengthPx,
            source: source
        )
    }

    private func makeJPEGBytes(count: Int = 64, fill: UInt8 = 0x5A) -> Data {
        var data = Data([0xFF, 0xD8, 0xFF, 0xE0])
        data.append(Data([UInt8](repeating: fill, count: max(count - 4, 0))))
        return data
    }

    private func makeHEICBytes(count: Int = 80) -> Data {
        var data = Data([0x00, 0x00, 0x00, 0x18])
        data.append(Data("ftypheic".utf8))
        data.append(Data([UInt8](repeating: 0x11, count: max(count - 12, 0))))
        return data
    }

    private func makeDNGBytes(count: Int = 256) -> Data {
        var data = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
        data.append(Data([UInt8](repeating: 0x3C, count: max(count - 8, 0))))
        return data
    }

    // MARK: - 1. DarkroomSessionStore CRUD round-trip

    @Test("DarkroomSessionStore round-trips RAW DNG, companion HEIF, depth.bin, preview and overrides, then updates and deletes")
    func sessionStoreCRUDRoundTrip() async throws {
        let root = try makeTempDirectory("store")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DarkroomSessionStore(rootDirectory: root, maxSessions: 10, maxTotalBytes: 100_000_000)

        let raw = makeDNGBytes(count: 2048)
        let heic = makeHEICBytes(count: 1024)
        let preview = makeJPEGBytes(count: 512, fill: 0x77)
        let payload = CapturedFramePayload(
            rawDNGData: raw,
            heifData: heic,
            depthMapData: nil,
            metadata: makeMetadata(),
            pixelWidth: 3000,
            pixelHeight: 2000
        )
        let depth = makeDepthMap(width: 12, height: 8, source: .depthPro2Tiled, focalLengthPx: 1447.0)
        var overrides = LabTimingOverrides()
        overrides.negativeExposureEV = 0.75
        overrides.printerLightsRGB = SIMD3<Float>(28, 25, 22)
        overrides.printContrast = 1.12
        overrides.halationScale = 1.3
        overrides.grainScale = 0.8
        overrides.grainEnabled = false
        overrides.negativeFadeOverride = true
        overrides.printFadeOverride = false
        overrides.sceneIlluminantKelvinOverride = 3200

        let saved = try await store.saveCaptureSession(
            payload: payload,
            depthMap: depth,
            previewJPEGData: preview,
            lensId: "hc_80_f28",
            aperture: 2.8,
            focusPoint: FocusPointRecord(x: 0.25, y: 0.6),
            focusDistanceMeters: 1.85,
            filmStockId: "vision3_500t_2383",
            labTimingOverrides: overrides,
            pipelineMode: .cinemaFull
        )

        let directory = root.appendingPathComponent(saved.id.uuidString, isDirectory: true)
        for file in ["raw.dng", "source.heic", "depth.bin", "preview.jpg", "session.json"] {
            #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent(file).path), "\(file) exists")
        }
        #expect(saved.sourceFormat == .dng)
        #expect(saved.companionFormat == .heic)
        #expect(saved.depthSource == .depthPro2Tiled)

        let loaded = try await store.loadSession(id: saved.id)
        #expect(loaded.record.id == saved.id)
        #expect(loaded.record.lensId == "hc_80_f28")
        #expect(loaded.record.aperture == 2.8)
        #expect(loaded.record.focusPoint == FocusPointRecord(x: 0.25, y: 0.6))
        #expect(loaded.record.focusDistanceMeters == 1.85)
        #expect(loaded.record.filmStockId == "vision3_500t_2383")
        #expect(loaded.record.pipelineMode == .cinemaFull)
        #expect(loaded.record.labTimingOverrides == overrides, "overrides round-trip exactly")
        #expect(loaded.record.captureMetadata == payload.metadata)
        #expect(loaded.sourceData == raw)
        #expect(loaded.companionData == heic)
        #expect(loaded.previewJPEGData == preview)

        let restoredDepth = try #require(loaded.depthMap)
        #expect(restoredDepth.focalLengthPx == depth.focalLengthPx, "focalLengthPx exact")
        #expect(restoredDepth.inverseDepth == depth.inverseDepth, "inverse depth floats exact")
        #expect(restoredDepth.source == .depthPro2Tiled)
        #expect(restoredDepth.width == 12 && restoredDepth.height == 8)

        // Update parameters + preview; depth cache stays untouched.
        let newPreview = makeJPEGBytes(count: 300, fill: 0x22)
        var updatedOverrides = overrides
        updatedOverrides.negativeExposureEV = -1.25
        updatedOverrides.printerLightsRGB = SIMD3<Float>(10, 40, 25)
        let newFace = FocusPointRecord(x: 0.8, y: 0.2)
        let updated = try await store.updateSessionParams(
            id: saved.id,
            lensId: "batis_85_f18",
            aperture: 5.6,
            focusPoint: newFace,
            focusDistanceMeters: 4.5,
            filmStockId: "archival_faded_print",
            labTimingOverrides: updatedOverrides,
            pipelineMode: .opticalOnly,
            previewJPEGData: newPreview
        )
        #expect(updated.lensId == "batis_85_f18")
        #expect(updated.aperture == 5.6)
        #expect(updated.filmStockId == "archival_faded_print")
        #expect(updated.pipelineMode == .opticalOnly)

        let reloaded = try await store.loadSession(id: saved.id)
        #expect(reloaded.record.lensId == "batis_85_f18")
        #expect(reloaded.record.aperture == 5.6)
        #expect(reloaded.record.focusPoint == newFace)
        #expect(reloaded.record.focusDistanceMeters == 4.5)
        #expect(reloaded.record.labTimingOverrides == updatedOverrides)
        #expect(reloaded.record.pipelineMode == .opticalOnly)
        #expect(reloaded.previewJPEGData == newPreview)
        #expect(reloaded.depthMap?.inverseDepth == depth.inverseDepth, "depth map untouched by parameter edits")

        // Imported photos: JPEG / HEIC / DNG + lazy depth cache.
        let jpegRecord = try await store.importPhotoSession(
            imageData: makeJPEGBytes(count: 400),
            metadata: makeMetadata(lensID: "leica_q_28_f17", lensEngraving: "Q 28mm F1.7", focal35: 28),
            lensId: "leica_q_28_f17",
            aperture: 1.7,
            filmStockId: "vision3_250d_2383",
            pixelWidth: 4032,
            pixelHeight: 3024
        )
        #expect(jpegRecord.sourceFormat == .jpeg)
        #expect(jpegRecord.depthSource == nil)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(jpegRecord.id.uuidString).appendingPathComponent("source.jpg").path))

        let importedDepth = makeDepthMap(width: 6, height: 4, source: .heuristicFallback, focalLengthPx: 301.0)
        try await store.storeDepthMap(id: jpegRecord.id, depthMap: importedDepth)
        let withDepth = try await store.loadSession(id: jpegRecord.id)
        #expect(withDepth.depthMap?.inverseDepth == importedDepth.inverseDepth)
        #expect(withDepth.record.depthSource == .heuristicFallback)
        #expect(withDepth.sourceData?.count == 400)

        let heicRecord = try await store.importPhotoSession(
            imageData: makeHEICBytes(count: 300),
            metadata: makeMetadata(),
            lensId: "hc_50_f35",
            aperture: 3.5,
            filmStockId: "vision3_500t_3513",
            pixelWidth: 4032,
            pixelHeight: 3024
        )
        #expect(heicRecord.sourceFormat == .heic)
        let dngRecord = try await store.importPhotoSession(
            imageData: makeDNGBytes(count: 500),
            metadata: makeMetadata(),
            lensId: "hc_50_f35",
            aperture: 3.5,
            filmStockId: "vision3_500t_3513",
            pixelWidth: 3000,
            pixelHeight: 2000
        )
        #expect(dngRecord.sourceFormat == .dng)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(dngRecord.id.uuidString).appendingPathComponent("raw.dng").path))
        #expect(DarkroomSessionStore.detectFormat(makeJPEGBytes()) == .jpeg)
        #expect(DarkroomSessionStore.detectFormat(makeHEICBytes()) == .heic)
        #expect(DarkroomSessionStore.detectFormat(makeDNGBytes()) == .dng)

        let listed = try await store.listSessions()
        #expect(listed.count == 4)
        #expect(listed.contains { $0.id == jpegRecord.id && $0.hasDepth })

        // Delete.
        try await store.deleteSession(id: saved.id)
        let afterDelete = try await store.listSessions()
        #expect(!afterDelete.contains { $0.id == saved.id })
        await #expect(throws: DarkroomSessionStoreError.self) {
            _ = try await store.loadSession(id: saved.id)
        }
    }

    // MARK: - 2. LRU eviction

    @Test("DarkroomSessionStore LRU eviction enforces the session-count and byte caps")
    func sessionStoreLRUEviction() async throws {
        let root = try makeTempDirectory("lru")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DarkroomSessionStore(rootDirectory: root, maxSessions: 3, maxTotalBytes: 100_000_000)
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        func payload(_ seed: UInt8) -> CapturedFramePayload {
            var raw = Data([0x49, 0x49, 0x2A, 0x00])
            raw.append(Data([UInt8](repeating: seed, count: 64)))
            return CapturedFramePayload(
                rawDNGData: raw,
                heifData: nil,
                depthMapData: nil,
                metadata: makeMetadata(timestamp: base),
                pixelWidth: 64,
                pixelHeight: 48
            )
        }
        func save(_ seed: UInt8, createdAt: Date) async throws -> DarkroomSessionRecord {
            try await store.saveCaptureSession(
                createdAt: createdAt,
                payload: payload(seed),
                depthMap: nil,
                previewJPEGData: nil,
                lensId: "hc_50_f35",
                aperture: 3.5,
                filmStockId: "vision3_500t_2383"
            )
        }

        let s1 = try await save(1, createdAt: base.addingTimeInterval(1))
        let s2 = try await save(2, createdAt: base.addingTimeInterval(2))
        let s3 = try await save(3, createdAt: base.addingTimeInterval(3))
        let initialCount = try await store.listSessions().count
        #expect(initialCount == 3)

        // Touch s1 so s2 becomes the least recently used.
        _ = try await store.loadSession(id: s1.id)
        let s4 = try await save(4, createdAt: base.addingTimeInterval(4))
        let remainingList = try await store.listSessions()
        let remaining = Set(remainingList.map(\.id))
        #expect(remaining == Set([s1.id, s3.id, s4.id]), "oldest untouched session (s2) is evicted")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(s2.id.uuidString).path))
        await #expect(throws: DarkroomSessionStoreError.self) {
            _ = try await store.loadSession(id: s2.id)
        }

        // Byte cap: a second store with a tight cap keeps only the newest session.
        let byteRoot = try makeTempDirectory("bytes")
        defer { try? FileManager.default.removeItem(at: byteRoot) }
        var bigRaw = Data([0x49, 0x49, 0x2A, 0x00])
        bigRaw.append(Data([UInt8](repeating: 0x5E, count: 4096)))
        let bigPayload = CapturedFramePayload(
            rawDNGData: bigRaw,
            heifData: nil,
            depthMapData: nil,
            metadata: makeMetadata(timestamp: base),
            pixelWidth: 64,
            pixelHeight: 48
        )
        let capped = DarkroomSessionStore(rootDirectory: byteRoot, maxSessions: 25, maxTotalBytes: 6_000)
        let b1 = try await capped.saveCaptureSession(
            createdAt: base.addingTimeInterval(1),
            payload: bigPayload,
            depthMap: nil,
            previewJPEGData: nil,
            lensId: "hc_80_f28",
            aperture: 2.8,
            filmStockId: "vision3_500t_2383"
        )
        let b2 = try await capped.saveCaptureSession(
            createdAt: base.addingTimeInterval(2),
            payload: bigPayload,
            depthMap: nil,
            previewJPEGData: nil,
            lensId: "hc_80_f28",
            aperture: 2.8,
            filmStockId: "vision3_500t_2383"
        )
        let byteList = try await capped.listSessions()
        #expect(byteList.count == 1)
        #expect(byteList.first?.id == b2.id)
        #expect(!FileManager.default.fileExists(atPath: byteRoot.appendingPathComponent(b1.id.uuidString).path))
        let usage = await capped.totalDiskUsageBytes()
        #expect(usage <= 6_000)
    }

    // MARK: - 3. MetricDepthCacheCodec

    @Test("MetricDepthCacheCodec round-trips float32 exactly and float16 compactly")
    func depthCacheCodecRoundTrip() throws {
        let map = makeDepthMap(width: 8, height: 6, source: .depthPro2Tiled, focalLengthPx: 1212.3333333333333)
        let encoded32 = MetricDepthCacheCodec.encode(map, encoding: .float32)
        #expect(encoded32.count == MetricDepthCacheCodec.headerSize + 48 * 4)
        let decoded32 = try #require(MetricDepthCacheCodec.decode(encoded32))
        #expect(decoded32.width == 8 && decoded32.height == 6)
        #expect(decoded32.focalLengthPx == map.focalLengthPx)
        #expect(decoded32.inverseDepth == map.inverseDepth)
        #expect(decoded32.source == .depthPro2Tiled)

        let encoded16 = MetricDepthCacheCodec.encode(map, encoding: .float16)
        #expect(encoded16.count == MetricDepthCacheCodec.headerSize + 48 * 2)
        let decoded16 = try #require(MetricDepthCacheCodec.decode(encoded16))
        #expect(decoded16.focalLengthPx == map.focalLengthPx)
        #expect(decoded16.source == .depthPro2Tiled)
        for index in map.inverseDepth.indices {
            let expected = Double(Float16(map.inverseDepth[index]))
            #expect(abs(Double(decoded16.inverseDepth[index]) - expected) / max(abs(expected), 1e-9) < 0.0011)
        }

        #expect(MetricDepthCacheCodec.decode(Data()) == nil)
        #expect(MetricDepthCacheCodec.decode(Data(encoded32.prefix(12))) == nil)
        #expect(MetricDepthCacheCodec.decode(Data(encoded32.prefix(encoded32.count - 3))) == nil)
        var badMagic = encoded32
        badMagic[0] = 0x00
        #expect(MetricDepthCacheCodec.decode(badMagic) == nil)
    }

    // MARK: - 4. PresetStore

    @Test("PresetStore saves, reloads, upserts and deletes recipes persisted as recipes.json")
    func presetStoreRoundTrip() async throws {
        let directory = try makeTempDirectory("presets")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PresetStore(rootDirectory: directory)
        #expect(await store.listRecipes().isEmpty)

        var overrides = LabTimingOverrides()
        overrides.negativeExposureEV = 1.25
        overrides.printerLightsRGB = SIMD3<Float>(10, 25, 40)
        overrides.printContrast = 1.1
        overrides.saturation = 1.05
        overrides.halationScale = 1.3
        overrides.grainScale = 0.6
        overrides.grainEnabled = false
        overrides.negativeFadeOverride = true
        overrides.printFadeOverride = false
        overrides.sceneIlluminantKelvinOverride = 3200

        let saved = try await store.saveRecipe(
            name: "  Tungsten Nocturne  ",
            lensId: "batis_85_f18",
            aperture: 2.0,
            filmStockId: "vision3_500t_2383",
            labTimingOverrides: overrides,
            pipelineMode: .cinemaFull
        )
        #expect(saved.name == "Tungsten Nocturne")
        #expect(saved.labTimingOverrides == overrides)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("recipes.json").path))

        // A fresh actor instance reloads the JSON from disk exactly.
        let reloaded = await PresetStore(rootDirectory: directory).listRecipes()
        #expect(reloaded == [saved])

        // Name-keyed upsert keeps id + createdAt, clamps aperture, updates fields.
        let upserted = try await store.saveRecipe(
            name: "tungsten nocturne",
            lensId: "hc_150_f32",
            aperture: 40.0,
            filmStockId: "vision3_500t_3513",
            labTimingOverrides: LabTimingOverrides(),
            pipelineMode: .opticalOnly
        )
        #expect(upserted.id == saved.id)
        #expect(upserted.createdAt == saved.createdAt)
        #expect(upserted.aperture == 16.0)
        #expect(upserted.lensId == "hc_150_f32")
        #expect(upserted.pipelineMode == .opticalOnly)
        #expect(await store.listRecipes().count == 1)

        let second = try await store.saveRecipe(
            name: "Portra Daylight",
            lensId: "leica_q_28_f17",
            aperture: 0.5,
            filmStockId: "vision3_250d_2383",
            pipelineMode: .filmOnly
        )
        #expect(second.aperture == 0.95)
        let bothIds = await store.listRecipes().map(\.id)
        #expect(bothIds == [saved.id, second.id])

        let firstDelete = try await store.deleteRecipe(id: saved.id)
        let secondDelete = try await store.deleteRecipe(id: saved.id)
        #expect(firstDelete)
        #expect(secondDelete == false)
        let survivorIds = await PresetStore(rootDirectory: directory).listRecipes().map(\.id)
        #expect(survivorIds == [second.id])

        await #expect(throws: PresetStoreError.self) {
            _ = try await store.saveRecipe(
                name: "   ",
                lensId: "hc_80_f28",
                aperture: 2.8,
                filmStockId: "vision3_500t_2383"
            )
        }
        try await store.deleteAllRecipes()
        #expect(await store.listRecipes().isEmpty)
    }

    // MARK: - 5. DarkroomState retroactive editing

    @Test("DarkroomState updates lens, aperture, tap-to-focus, film stock, recipes and preview generations safely")
    @MainActor
    func darkroomStateRetroactiveEditing() async throws {
        let root = try makeTempDirectory("state")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DarkroomSessionStore(rootDirectory: root.appendingPathComponent("sessions"), maxSessions: 10)
        let presets = PresetStore(rootDirectory: root.appendingPathComponent("presets"))
        let state = DarkroomState(sessionStore: store, presetStore: presets, coordinator: nil)
        #expect(state.lenses.count == 6)
        #expect(state.filmStocks.count == 4)

        // Seed a saved session with a cached depth map: 4×4 inverse-depth grid.
        let depth = MetricDepthMap(
            width: 4,
            height: 4,
            inverseDepth: [Float](repeating: 0.25, count: 16),
            focalLengthPx: 544.0,
            source: .depthPro2Tiled
        )
        let payload = CapturedFramePayload(
            rawDNGData: makeDNGBytes(count: 128),
            heifData: makeHEICBytes(count: 128),
            depthMapData: nil,
            metadata: makeMetadata(),
            pixelWidth: 3000,
            pixelHeight: 2000
        )
        let record = try await store.saveCaptureSession(
            payload: payload,
            depthMap: depth,
            previewJPEGData: nil,
            lensId: "hc_50_f35",
            aperture: 3.5,
            filmStockId: "vision3_500t_2383"
        )

        await state.start(initialSessionId: record.id)
        #expect(state.activeSessionId == record.id)
        #expect(state.selectedLensId == "hc_50_f35")
        #expect(state.aperture == 3.5)
        #expect(state.depthMap?.source == .depthPro2Tiled, "cached depth reused without CoreML")
        #expect(state.depthSourceLabel.contains("Depth Pro 2"))
        #expect(state.focusPoint == nil)

        // Lens swap → aperture resets to the new lens's open stop.
        let batis = try #require(state.lenses.first { $0.id == "batis_85_f18" })
        state.selectLens(batis)
        #expect(state.selectedLensId == "batis_85_f18")
        #expect(state.aperture == batis.defaultAperture)
        #expect(state.renderSignature.lensId == "batis_85_f18")

        // Aperture override + range clamping.
        state.setAperture(0.5)
        #expect(state.aperture == state.apertureRange.lowerBound)
        state.setAperture(99)
        #expect(state.aperture == 16.0)
        state.setAperture(5.6)
        #expect(state.aperture == 5.6)

        // Retroactive tap-to-focus: normalized coordinate + metric depth sample.
        state.tapToFocus(normalizedX: 0.5, normalizedY: 0.5)
        #expect(state.focusPoint == FocusPointRecord(x: 0.5, y: 0.5))
        #expect(state.focusDistanceMeters == 4.0, "1 / 0.25 = 4.0 m at the tapped plane")
        #expect(state.resolvedFocusDistanceMeters == 4.0)
        state.tapToFocus(at: FocusPointRecord(x: 2.0, y: -1.0))
        #expect(state.focusPoint == FocusPointRecord(x: 1, y: 0), "tap coordinates clamp to the frame")
        #expect(state.focusDistanceMeters == 4.0)

        // Debounced preview: every request bumps the generation token and cancels the previous task.
        let startGeneration = state.previewGeneration
        state.schedulePreview(debounceMilliseconds: 60)
        #expect(state.previewGeneration == startGeneration + 1)
        let firstTask = state.previewGeneration
        state.schedulePreview(debounceMilliseconds: 60)
        state.schedulePreview(debounceMilliseconds: 20)
        #expect(state.previewGeneration == startGeneration + 3)
        #expect(state.previewGeneration != firstTask)
        try await Task.sleep(for: .milliseconds(140))
        // No coordinator in this unit test: nothing renders, no stale result is published.
        #expect(state.previewGeneration == startGeneration + 3)
        #expect(state.lastRenderedGeneration < state.previewGeneration)
        #expect(state.isRendering == false)
        #expect(state.renderedImage == nil)

        // Film stock + pipeline mode feed the render signature.
        let beforeStock = state.renderSignature
        state.selectFilmStock(id: "archival_faded_print")
        #expect(state.selectedFilmStockId == "archival_faded_print")
        #expect(state.negativeFadeEnabled && state.printFadeEnabled, "stock fade defaults applied")
        #expect(state.renderSignature != beforeStock)
        state.setPipelineMode(.opticalOnly)
        #expect(state.pipelineMode == .opticalOnly)
        #expect(state.renderSignature.pipelineMode == .opticalOnly)

        // Film Lab manual overrides → recipe save → apply on a changed look.
        state.negativeExposureIsManual = true
        state.negativeExposureEV = 1.1
        state.printerLightsAreManual = true
        state.printerLightRed = 30
        state.printerLightGreen = 25
        state.printerLightBlue = 20
        state.printContrastIsManual = true
        state.printContrast = 1.12
        state.halationScale = 1.4
        state.grainScale = 0.7
        state.grainEnabled = false
        #expect(state.filmLabHasCustomTiming)
        let overrides = state.effectiveLabSettings.toOverrides()
        #expect(overrides.negativeExposureEV == 1.1)
        #expect(overrides.printerLightsRGB == SIMD3<Float>(30, 25, 20))

        let savedRecipe = await state.saveCurrentRecipe(named: "Nocturne 85")
        let recipe = try #require(savedRecipe)
        #expect(recipe.lensId == "batis_85_f18")
        #expect(recipe.aperture == 5.6)
        #expect(recipe.filmStockId == "archival_faded_print")
        #expect(recipe.pipelineMode == .opticalOnly)
        #expect(state.recipes.map(\.id) == [recipe.id])

        // Change the look, then re-apply the recipe.
        let other = try #require(state.lenses.first { $0.id == "leica_q_28_f17" })
        state.selectLens(other)
        state.setPipelineMode(.cinemaFull)
        state.resetFilmLab()
        #expect(state.negativeExposureIsManual == false)
        #expect(state.negativeExposureEV == 0)
        #expect(state.printerLightsAreManual == false)
        #expect(state.filmLabHasCustomTiming == false)

        state.applyRecipe(recipe)
        #expect(state.selectedLensId == "batis_85_f18")
        #expect(state.aperture == 5.6)
        #expect(state.selectedFilmStockId == "archival_faded_print")
        #expect(state.pipelineMode == .opticalOnly)
        // Overrides round-trip through Float precision, so compare with a small tolerance.
        #expect(state.negativeExposureIsManual && abs(state.negativeExposureEV - 1.1) < 1e-5)
        #expect(state.printerLightsAreManual && state.printerLightRed == 30 && state.printerLightGreen == 25 && state.printerLightBlue == 20)
        #expect(state.printContrastIsManual && abs(state.printContrast - 1.12) < 1e-5)
        #expect(abs(state.halationScale - 1.4) < 1e-5 && abs(state.grainScale - 0.7) < 1e-5)
        #expect(state.grainEnabled == false)

        state.resetPrinterLights()
        #expect(state.printerLightRed == 25 && state.printerLightGreen == 25 && state.printerLightBlue == 25)

        await state.deleteRecipe(recipe)
        #expect(state.recipes.isEmpty)

        state.clearFocusPoint()
        #expect(state.focusPoint == nil)
        #expect(state.focusDistanceMeters == nil)
        #expect(state.resolvedFocusDistanceMeters == nil)

        state.closeSession()
        #expect(state.hasActiveSession == false)
        #expect(state.activeSessionId == nil)
        #expect(state.depthMap == nil)
    }

    // MARK: - 6. Depth Pro 2 metric conversion + geometry

    @Test("Apple Depth Pro 2 metric conversion uses f_px / (W * max(inverse_depth, 1e-6)) and stores 1 / depthMeters")
    func depthPro2AppleMetricConversion() {
        // depthMeters = f_px / (W * inverse_depth); inverseDepth = 1 / depthMeters.
        let depth = DepthPro2CoreMLEstimator.metricDepthMeters(
            normalizedInverseDepth: 0.5,
            modelWidth: 854,
            focalLengthPx: 854
        )
        #expect(abs(depth - 2.0) < 1e-12)
        let inverse = DepthPro2CoreMLEstimator.inverseDepth(
            normalizedInverseDepth: 0.5,
            modelWidth: 854,
            focalLengthPx: 854
        )
        #expect(abs(inverse - 0.5) < 1e-12)

        let focal = 700.5
        let depthB = DepthPro2CoreMLEstimator.metricDepthMeters(
            normalizedInverseDepth: 0.25,
            modelWidth: 854,
            focalLengthPx: focal
        )
        #expect(abs(depthB - focal / (854.0 * 0.25)) < 1e-12)
        let inverseB = DepthPro2CoreMLEstimator.inverseDepth(
            normalizedInverseDepth: 0.25,
            modelWidth: 854,
            focalLengthPx: focal
        )
        #expect(abs(inverseB - 1.0 / depthB) < 1e-15)
        #expect(abs(inverseB - 854.0 * 0.25 / focal) < 1e-15)
        #expect(abs(depthB * inverseB - 1.0) < 1e-12)

        // 0 / negative / NaN clamp to max(..., 1e-6).
        let depthZero = DepthPro2CoreMLEstimator.metricDepthMeters(
            normalizedInverseDepth: 0,
            modelWidth: 854,
            focalLengthPx: 854
        )
        #expect(abs(depthZero - 854.0 / (854.0 * 1e-6)) < 1e-6)
        #expect(depthZero.isFinite)
        let depthNegative = DepthPro2CoreMLEstimator.metricDepthMeters(
            normalizedInverseDepth: -0.4,
            modelWidth: 854,
            focalLengthPx: 854
        )
        #expect(abs(depthNegative - depthZero) < 1e-9)

        // modelWidth = W of the model frame (854 for res_854x480).
        let wide = DepthPro2CoreMLEstimator.metricDepthMeters(
            normalizedInverseDepth: 0.5,
            modelWidth: 1280,
            focalLengthPx: 1280
        )
        #expect(abs(wide - 2.0) < 1e-12)

        // f_px of the model frame = f_eq / 36 × 854 for a full-width aspect-fill crop.
        let focal50 = DepthPro2CoreMLEstimator.modelFocalLengthPx(
            equivalentFocalLength35mm: 50,
            sourceWidth: 3000,
            cropWidthPx: 3000,
            modelWidth: 854
        )
        #expect(abs(focal50 - 50.0 / 36.0 * 854.0) < 1e-9)
        let focalPano = DepthPro2CoreMLEstimator.modelFocalLengthPx(
            equivalentFocalLength35mm: 50,
            sourceWidth: 4000,
            cropWidthPx: 2669,
            modelWidth: 854
        )
        #expect(abs(focalPano - 50.0 / 36.0 * 4000.0 * 854.0 / 2669.0) < 1e-9)
        // Metric depth of a sample is therefore f_eq / (36 × inverse_depth), resolution-independent.
        let metric = DepthPro2CoreMLEstimator.metricDepthMeters(
            normalizedInverseDepth: 0.4,
            modelWidth: 854,
            focalLengthPx: focal50
        )
        #expect(abs(metric - 50.0 / (36.0 * 0.4)) < 1e-6)

        // Aspect-fill crop geometry.
        let crop32 = DepthPro2CoreMLEstimator.aspectFillCrop(x0: 0, y0: 0, x1: 3000, y1: 2000)
        #expect(crop32.width == 3000 && crop32.height == 1686)
        #expect(crop32.x0 == 0 && crop32.y0 == 157)
        let cropPano = DepthPro2CoreMLEstimator.aspectFillCrop(x0: 0, y0: 0, x1: 4000, y1: 1500)
        #expect(cropPano.width == 2669 && cropPano.height == 1500 && cropPano.x0 == 665)
        let cropExact = DepthPro2CoreMLEstimator.aspectFillCrop(x0: 0, y0: 0, x1: 854, y1: 480)
        #expect(cropExact.width == 854 && cropExact.height == 480 && cropExact.x0 == 0 && cropExact.y0 == 0)

        // Depth resampling replicates the crop edge across the rest of the region.
        let output = ModelDepthOutput(width: 2, height: 2, depthMeters: [1, 2, 3, 4])
        let resampled = DepthPro2CoreMLEstimator.resampleDepthMeters(
            output: output,
            crop: DepthModelCrop(x0: 1, y0: 1, x1: 3, y1: 3),
            regionX0: 0, regionY0: 0, regionWidth: 4, regionHeight: 4,
            targetWidth: 4, targetHeight: 4
        )
        #expect(resampled.count == 16)
        #expect(abs(resampled[0] - 1.0) < 1e-9)
        #expect(abs(resampled[3] - 2.0) < 1e-9)
        #expect(abs(resampled[12] - 3.0) < 1e-9)
        #expect(abs(resampled[15] - 4.0) < 1e-9)

        // FocusDepthSampler + canvas geometry.
        let map = MetricDepthMap(width: 2, height: 2, inverseDepth: [0.5, 0.25, 0.2, 1.0], focalLengthPx: 100, source: .depthPro2Tiled)
        #expect(abs((FocusDepthSampler.depthMeters(in: map, normalizedX: 0, normalizedY: 0) ?? 0) - 2.0) < 1e-9)
        #expect(abs((FocusDepthSampler.depthMeters(in: map, normalizedX: 0.5, normalizedY: 0.5) ?? 0) - 1.0 / 0.4875) < 1e-6)
        let fit = DarkroomCanvasGeometry.aspectFitRect(aspect: 1.5, inWidth: 390, inHeight: 400)
        #expect(abs(fit.width - 390) < 1e-9 && abs(fit.height - 260) < 1e-9 && abs(fit.y - 70) < 1e-9)
        let pixel = DarkroomCanvasGeometry.pixelCoordinate(for: FocusPointRecord(x: 0.5, y: 0.25), width: 1024, height: 768)
        #expect(pixel?.x == 512 && pixel?.y == 192)

        // Film Lab settings → overrides clamping + round-trip.
        var settings = FilmLabSettings()
        settings.negativeExposureEV = 9
        settings.printerLights = SIMD3<Double>(90, -5, 25)
        settings.halationScale = 5
        let clamped = settings.toOverrides()
        #expect(clamped.negativeExposureEV == 3.0)
        #expect(clamped.printerLightsRGB == SIMD3<Float>(50, 0, 25))
        #expect(clamped.halationScale == 2.0)
    }

    // MARK: - 7. Model manifest + local import validation

    @Test("ModelManifest validates URL/SHA-256 fields and ModelDownloader validates local imports and removal")
    func modelDownloaderManifestAndLocalImportValidation() async throws {
        #expect(ModelManifest.depthPro2.modelID == "depthpro2-s_w4")
        #expect(ModelManifest.depthPro2.packageDirectoryName == "depthpro2-s_w4.mlpackage")
        #expect(ModelManifest.depthPro2.archiveFileName == "depthpro2-s_w4.mlpackage.zip")
        #expect(!ModelManifest.depthPro2.hasPinnedDigest, "SHA-256 verification is optional")
        #expect(ModelManifest.depthPro2.hasValidDigestFormat)
        #expect(!ModelManifest.depthPro2.withExpectedSHA256(String(repeating: "0", count: 64)).hasPinnedDigest)

        let noDigest = try ModelManifest.depthPro2(downloadURLString: "https://example.com/depthpro2-s_w4.mlpackage.zip", sha256Hex: "  ")
        #expect(!noDigest.hasPinnedDigest)
        #expect(noDigest.downloadURL?.absoluteString == "https://example.com/depthpro2-s_w4.mlpackage.zip")
        let digest = String(repeating: "aB", count: 32)
        let pinned = try ModelManifest.depthPro2(downloadURLString: "https://example.com/depthpro2.zip", sha256Hex: digest)
        #expect(pinned.hasPinnedDigest)
        #expect(pinned.expectedSHA256 == digest.lowercased())

        #expect(throws: ModelDownloaderError.self) {
            _ = try ModelManifest.depthPro2(downloadURLString: "https://example.com/depthpro2.zip", sha256Hex: "not-hex")
        }
        #expect(throws: ModelDownloaderError.self) {
            _ = try ModelManifest.depthPro2(downloadURLString: "ftp://example.com/depthpro2.zip", sha256Hex: nil)
        }
        #expect(throws: ModelDownloaderError.self) {
            _ = try ModelManifest.depthPro2(downloadURLString: "   ", sha256Hex: nil)
        }

        let root = try makeTempDirectory("models")
        defer { try? FileManager.default.removeItem(at: root) }
        let downloader = ModelDownloader(modelsRootDirectory: root)
        #expect(await downloader.currentState() == .notInstalled)
        let initialSettings = await downloader.loadInstallerSettings()
        #expect(initialSettings == .default)
        let custom = ModelInstallerSettings(downloadURLString: "https://mirror.example.org/depthpro2.zip", sha256Hex: digest)
        await downloader.saveInstallerSettings(custom)
        #expect(await downloader.loadInstallerSettings() == custom)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("installer.json").path))

        // Unsupported file type → invalidManifest; package without Manifest.json → extractionFailed.
        let textFile = root.appendingPathComponent("depthpro2.txt")
        try Data("not a model".utf8).write(to: textFile)
        await #expect(throws: ModelDownloaderError.self) {
            _ = try await downloader.installFromLocalFile(textFile)
        }
        let badPackage = root.appendingPathComponent("bad", isDirectory: true)
            .appendingPathComponent("depthpro2-s_w4.mlpackage", isDirectory: true)
        try FileManager.default.createDirectory(at: badPackage, withIntermediateDirectories: true)
        await #expect(throws: ModelDownloaderError.self) {
            _ = try await downloader.installFromLocalFile(badPackage)
        }
        let failedState = await downloader.currentState()
        if case .failed = failedState {
            // Expected: failed state is published with the reason.
        } else {
            Issue.record("expected .failed state after invalid local import, got \(failedState)")
        }

        // Garbage .zip → extractionFailed.
        let badZip = root.appendingPathComponent("depthpro2-s_w4.mlpackage.zip")
        try Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x01]).write(to: badZip)
        await #expect(throws: ModelDownloaderError.self) {
            _ = try await downloader.installFromLocalFile(badZip)
        }

        // deleteInstalledModel on a clean root is a no-op that resets state.
        try await downloader.deleteInstalledModel()
        #expect(await downloader.currentState() == .notInstalled)
        let compiledURL = ModelDownloader.compiledModelURL(in: root, manifest: .depthPro2)
        #expect(compiledURL.lastPathComponent == "depthpro2-s_w4.mlmodelc")
        #expect(!FileManager.default.fileExists(atPath: compiledURL.path))

        // State stream yields the current state first.
        let stream = await downloader.stateStream()
        var iterator = stream.makeAsyncIterator()
        let firstEvent = await iterator.next()
        #expect(firstEvent == .notInstalled)
    }

    // MARK: - 6. Gallery Photo Mode baseline / reset / dismissal teardown

    @Test("Gallery Photo Mode baseline tracks edits, Reset restores baseline and dismissal teardown drops buffers")
    @MainActor
    func galleryPhotoModeBaselineResetAndDismissal() async throws {
        let root = try makeTempDirectory("gallery-baseline")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DarkroomSessionStore(rootDirectory: root.appendingPathComponent("sessions"), maxSessions: 10)
        let presets = PresetStore(rootDirectory: root.appendingPathComponent("presets"))
        let state = DarkroomState(sessionStore: store, presetStore: presets, coordinator: nil)
        let depth = MetricDepthMap(
            width: 4,
            height: 4,
            inverseDepth: [Float](repeating: 0.25, count: 16),
            focalLengthPx: 544.0,
            source: .depthPro2Tiled
        )
        let payload = CapturedFramePayload(
            rawDNGData: makeDNGBytes(count: 128),
            heifData: makeHEICBytes(count: 128),
            depthMapData: nil,
            metadata: makeMetadata(),
            pixelWidth: 3000,
            pixelHeight: 2000
        )
        let record = try await store.saveCaptureSession(
            payload: payload,
            depthMap: depth,
            previewJPEGData: nil,
            lensId: "hc_50_f35",
            aperture: 3.5,
            filmStockId: "vision3_500t_2383"
        )

        await state.start(initialSessionId: record.id)
        #expect(state.activeSessionId == record.id)
        #expect(!state.hasModifiedEdits, "a freshly opened photo matches its opening baseline")

        // Any edit marks the photo modified (Save pill highlight + Reset visibility).
        state.setAperture(5.6)
        state.selectFilmStock(id: "archival_faded_print")
        state.negativeExposureIsManual = true
        state.negativeExposureEV = 1.0
        #expect(state.hasModifiedEdits)

        // Reset restores lens, aperture, film stock and Film Lab to the opening baseline.
        state.resetEdits()
        #expect(!state.hasModifiedEdits)
        #expect(state.selectedLensId == "hc_50_f35")
        #expect(abs(state.aperture - 3.5) < 0.0001)
        #expect(state.selectedFilmStockId == "vision3_500t_2383")
        #expect(!state.negativeExposureIsManual)
        #expect(abs(state.negativeExposureEV) < 0.0001)

        // Reset also clears a discarded tap-to-focus distance from export EXIF / depth band.
        state.tapToFocus(normalizedX: 0.5, normalizedY: 0.5)
        #expect(state.focusPoint == FocusPointRecord(x: 0.5, y: 0.5))
        #expect(state.focusDistanceMeters == 4.0)
        #expect(state.hasModifiedEdits)
        state.resetEdits()
        #expect(state.focusPoint == nil)
        #expect(state.focusDistanceMeters == nil)
        #expect(state.resolvedFocusDistanceMeters == nil)
        #expect(!state.hasModifiedEdits)

        // Photo Mode → Grid teardown drops session buffers, flags and edit baseline.
        state.resetForDismissal()
        #expect(state.activeSessionId == nil)
        #expect(!state.hasActiveSession)
        #expect(state.depthMap == nil)
        #expect(state.baseDepthMap == nil)
        #expect(state.renderedImage == nil)
        #expect(state.sourcePreviewImage == nil)
        #expect(state.depthMapPreviewImage == nil)
        #expect(!state.hasModifiedEdits)
        #expect(!state.isExporting)
        #expect(state.exportProgress == nil)
        #expect(!state.isDepthMapViewEnabled)
        #expect(!state.isCompareEnabled)
    }
}
