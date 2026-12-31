import CoreGraphics
import Foundation
import Testing
@testable import CineGlass

/// Stage 12B verification suite:
/// 1. `CopiedLookClipboard` selective category application (Film / Tone / Lens / all).
/// 2. `BatchRenderCoordinator` serial execution, progress, mid-batch cancellation and single
///    Depth teardown guarantee (mock runner).
/// 3. `SmartCullEngine` deterministic ranking + keeper/reject partition (zero auto-deletion).
/// 4. `RuleBasedLookDirector` across varied prompts with real catalog IDs and bounded sliders.
@Suite("Stage 12B Gallery Batch & Look Director")
struct Stage12BGalleryBatchAndDirectorTests {
    // MARK: - 1. Copied look selective categories

    private static func sampleLook() -> CopiedLook {
        var lab = FilmLabSettings()
        lab.negativeExposureEV = 0.6
        lab.printerLights = SIMD3<Double>(30, 25, 20)
        lab.printContrast = 1.3
        lab.halationScale = 1.6
        lab.grainScale = 0.7
        lab.grainEnabled = false
        lab.negativeFade = true
        lab.printFade = false
        return CopiedLook(
            filmStockId: "kodak_portra_800",
            filmSettings: CopiedLookFilmSettings(lab),
            lensProfileId: "petzval_85_f17",
            aperture: 1.7,
            aspect: .ratio239,
            toneSettings: CopiedLookToneSettings(lab)
        )
    }

    @Test("CopiedLook applies Film/Tone/Lens categories selectively and leaves untouched fields intact")
    @MainActor
    func copiedLookSelectiveCategories() throws {
        let lensCatalog = LensProfileLoader.loadAllCatalog(from: .main)
        let filmCatalog = FilmStockLoader.loadCatalog(from: .main)
        let look = Self.sampleLook()

        var baseLab = FilmLabSettings()
        baseLab.negativeExposureEV = -0.2
        baseLab.printerLights = SIMD3<Double>(22, 26, 28)
        baseLab.printContrast = 0.9
        baseLab.halationScale = 0.8
        baseLab.grainScale = 1.1
        baseLab.grainEnabled = true
        let base = CopiedLookState(
            filmStockId: "fuji_velvia_50",
            lensProfileId: "leica_q_28_f17",
            aperture: 1.7,
            aspect: .ratio16x9,
            lab: baseLab
        )

        let filmOnly = look.applying(to: base, categories: [.film], lensCatalog: lensCatalog, filmCatalog: filmCatalog)
        #expect(filmOnly.filmStockId == "kodak_portra_800")
        #expect(filmOnly.lab.halationScale == 1.6 && filmOnly.lab.grainScale == 0.7 && !filmOnly.lab.grainEnabled)
        #expect(filmOnly.lab.negativeFade == true && filmOnly.lab.printFade == false)
        #expect(filmOnly.lensProfileId == base.lensProfileId && filmOnly.aperture == base.aperture && filmOnly.aspect == base.aspect)
        #expect(filmOnly.lab.negativeExposureEV == baseLab.negativeExposureEV)
        #expect(filmOnly.lab.printerLights == baseLab.printerLights)
        #expect(filmOnly.lab.printContrast == baseLab.printContrast)

        let toneOnly = look.applying(to: base, categories: [.tone], lensCatalog: lensCatalog, filmCatalog: filmCatalog)
        #expect(toneOnly.filmStockId == base.filmStockId)
        #expect(toneOnly.lensProfileId == base.lensProfileId && toneOnly.aperture == base.aperture && toneOnly.aspect == base.aspect)
        #expect(toneOnly.lab.negativeExposureEV == 0.6)
        #expect(toneOnly.lab.printerLights == SIMD3<Double>(30, 25, 20))
        #expect(toneOnly.lab.printContrast == 1.3)
        #expect(toneOnly.lab.halationScale == baseLab.halationScale && toneOnly.lab.grainScale == baseLab.grainScale)
        #expect(toneOnly.lab.grainEnabled == baseLab.grainEnabled)

        let lensOnly = look.applying(to: base, categories: [.lens], lensCatalog: lensCatalog, filmCatalog: filmCatalog)
        #expect(lensOnly.lensProfileId == "petzval_85_f17")
        #expect(abs(lensOnly.aperture - 1.7) < 1e-9)
        #expect(lensOnly.aspect == .ratio239)
        #expect(lensOnly.filmStockId == base.filmStockId)
        #expect(lensOnly.lab == base.lab)

        let all = look.applying(to: base, categories: .all, lensCatalog: lensCatalog, filmCatalog: filmCatalog)
        #expect(all.filmStockId == "kodak_portra_800")
        #expect(all.lensProfileId == "petzval_85_f17")
        #expect(all.aspect == .ratio239)
        #expect(all.lab.negativeExposureEV == 0.6)
        #expect(all.lab.halationScale == 1.6)

        // In-memory clipboard copy/paste round-trip.
        CopiedLookClipboard.shared.clear()
        CopiedLookClipboard.shared.copy(look)
        #expect(CopiedLookClipboard.shared.paste() == look)
        CopiedLookClipboard.shared.clear()
        #expect(CopiedLookClipboard.shared.paste() == nil)
    }

    // MARK: - 2. BatchRenderCoordinator

    @MainActor
    private final class MockBatchRunner: BatchRenderRunner {
        var rendered: [String] = []
        var purgeCount = 0
        var failID: String?
        var sleepID: String?
        var sleepDuration: Duration = .milliseconds(2)

        func render(itemID: String, requiresDepth: Bool) async throws {
            rendered.append(itemID)
            if itemID == sleepID {
                try await Task.sleep(for: sleepDuration)
            }
            if itemID == failID {
                struct MockFailure: Error {}
                throw MockFailure()
            }
        }

        func purgeBetweenItems() async {
            purgeCount += 1
        }
    }

    @MainActor
    private final class ProgressRecorder {
        var events: [BatchRenderProgress] = []
        var latest: BatchRenderProgress? { events.last }
    }

    private actor DepthCounter {
        private(set) var loads = 0
        private(set) var unloads = 0
        func recordLoad() { loads += 1 }
        func recordUnload() { unloads += 1 }
        func snapshot() -> (loads: Int, unloads: Int) { (loads, unloads) }
    }

    @Test("BatchRenderCoordinator runs serially, reports progress, handles failure/cancel and unloads depth once")
    @MainActor
    func batchCoordinatorSerialProgressCancelAndDepthTeardown() async throws {
        let counter = DepthCounter()
        let lifecycle = BatchDepthLifecycle(
            load: { await counter.recordLoad() },
            unload: { await counter.recordUnload() }
        )
        let coordinator = BatchRenderCoordinator(depthLifecycle: lifecycle)
        let runner = MockBatchRunner()
        let recorder = ProgressRecorder()
        let items = [
            BatchRenderItem(id: "a", requiresDepth: true),
            BatchRenderItem(id: "b", requiresDepth: true),
            BatchRenderItem(id: "c", requiresDepth: false)
        ]
        let result = await coordinator.run(items: items, runner: runner) { progress in
            recorder.events.append(progress)
        }
        #expect(runner.rendered == ["a", "b", "c"], "strictly serial order")
        #expect(runner.purgeCount == 3)
        #expect(result.completed == 3 && result.total == 3 && result.failedCount == 0)
        #expect(recorder.latest == result)
        let afterSuccess = await counter.snapshot()
        #expect(afterSuccess.loads == 1, "depth loaded once for the whole batch")
        #expect(afterSuccess.unloads == 1, "depth unloaded once after completion")

        // Item failure counts into failedCount and still unloads depth exactly once.
        let failureRunner = MockBatchRunner()
        failureRunner.failID = "b"
        let failureCoordinator = BatchRenderCoordinator(depthLifecycle: lifecycle)
        let failureResult = await failureCoordinator.run(items: items, runner: failureRunner) { _ in }
        #expect(failureResult.completed == 3 && failureResult.failedCount == 1)
        let afterFailure = await counter.snapshot()
        #expect(afterFailure.loads == 2 && afterFailure.unloads == 2)

        // Mid-batch cancellation stops between items and still unloads once.
        let cancelRunner = MockBatchRunner()
        cancelRunner.sleepID = "b"
        cancelRunner.sleepDuration = .seconds(5)
        let cancelCoordinator = BatchRenderCoordinator(depthLifecycle: lifecycle)
        let cancelRecorder = ProgressRecorder()
        let task = Task { @MainActor in
            await cancelCoordinator.run(items: items, runner: cancelRunner) { progress in
                cancelRecorder.events.append(progress)
            }
        }
        while cancelRunner.rendered.count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        let cancelled = await task.value
        #expect(cancelled.completed == 1, "cancellation stopped before finishing remaining items")
        #expect(cancelRunner.rendered == ["a", "b"])
        let afterCancel = await counter.snapshot()
        #expect(afterCancel.loads == 3 && afterCancel.unloads == 3, "depth teardown runs exactly once on cancellation")
    }

    // MARK: - 3. SmartCullEngine

    @Test("SmartCullEngine ranks sharp/high-score frames above blurry ones and never auto-deletes")
    func smartCullDeterministicRankingAndPartition() {
        // Laplacian sharpness: checkerboard edge energy >> flat frame.
        let width = 16
        let height = 16
        let flat = [Float](repeating: 0.5, count: width * height)
        var checker = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                checker[y * width + x] = ((x + y) % 2 == 0) ? 1.0 : 0.0
            }
        }
        let flatVariance = SmartCullMath.laplacianVariance(luma: flat, width: width, height: height)
        let sharpVariance = SmartCullMath.laplacianVariance(luma: checker, width: width, height: height)
        #expect(flatVariance == 0)
        #expect(sharpVariance > 1.0)
        let sharpScore = SmartCullMath.normalizedSharpness(variance: sharpVariance)
        let blurryScore = SmartCullMath.normalizedSharpness(variance: flatVariance)
        #expect(sharpScore > blurryScore)

        let scores = [
            SmartCullScore(id: "blurry", score: 0.21, sharpness: 0.1, faceQuality: 0.2, aesthetics: 0.3),
            SmartCullScore(id: "sharp", score: 0.92, sharpness: 0.95, faceQuality: 0.8, aesthetics: 0.9),
            SmartCullScore(id: "mid", score: 0.55, sharpness: 0.6, faceQuality: 0.5, aesthetics: 0.5),
            SmartCullScore(id: "tie-b", score: 0.55, sharpness: 0.5, faceQuality: 0.5, aesthetics: 0.6),
            SmartCullScore(id: "tie-a", score: 0.55, sharpness: 0.5, faceQuality: 0.5, aesthetics: 0.6)
        ]
        let ranked = SmartCullMath.rank(scores)
        #expect(ranked.map(\.id) == ["sharp", "mid", "tie-a", "tie-b", "blurry"])
        #expect(SmartCullMath.rank(Array(scores.reversed())).map(\.id) == ranked.map(\.id), "stable deterministic tie-break")

        let partition = SmartCullMath.partition(scores, topCount: 2)
        #expect(partition.keepers == ["sharp", "mid"])
        #expect(partition.rejects == ["tie-a", "tie-b", "blurry"])
        #expect(partition.autoDeletes == false, "Smart Pick must never auto-delete")
        #expect(Set(partition.keepers).isDisjoint(with: Set(partition.rejects)))
        #expect(partition.keepers.count + partition.rejects.count == scores.count)
    }

    // MARK: - 4. RuleBasedLookDirector

    @Test("RuleBasedLookDirector maps varied prompts to real catalog IDs within ParameterScale bounds")
    func ruleBasedLookDirectorPrompts() async throws {
        let catalog = LookDirectorCatalog.load()
        let director = RuleBasedLookDirector()
        let prompts = [
            "rainy neon night, green shadows, heavy halation",
            "bright editorial pastel portrait",
            "high contrast gritty B&W street",
            "golden sunset warm memories",
            "anamorphic cinema widescreen"
        ]
        for prompt in prompts {
            let look = try await director.direct(prompt: prompt, catalog: catalog)
            #expect(catalog.stockIDs.contains(look.filmStockId), "stock \(look.filmStockId) missing from catalog")
            if let lens = look.lensProfileId {
                #expect(catalog.lensIDs.contains(lens), "lens \(lens) missing from catalog")
            }
            if let ev = look.negativeExposureEV {
                #expect(ev >= (ParameterScale.negativeExposureEV.values.first ?? -3) && ev <= (ParameterScale.negativeExposureEV.values.last ?? 3))
            }
            if let lights = look.printerLights {
                let range = ParameterScale.printerLight.values
                let low = range.first ?? 0
                let high = range.last ?? 50
                #expect(lights.x >= low && lights.x <= high)
                #expect(lights.y >= low && lights.y <= high)
                #expect(lights.z >= low && lights.z <= high)
            }
            if let contrast = look.printContrast {
                #expect(contrast >= (ParameterScale.printContrast.values.first ?? 0.5) && contrast <= (ParameterScale.printContrast.values.last ?? 1.5))
            }
            #expect(look.halationScale >= (ParameterScale.filmEffectScale.values.first ?? 0) && look.halationScale <= (ParameterScale.filmEffectScale.values.last ?? 2))
            #expect(look.grainScale >= (ParameterScale.filmEffectScale.values.first ?? 0) && look.grainScale <= (ParameterScale.filmEffectScale.values.last ?? 2))
            if let aperture = look.aperture {
                #expect(aperture >= 0.95 && aperture <= 16.0)
            }
            // Deterministic across repeated calls.
            let repeated = try await director.direct(prompt: prompt, catalog: catalog)
            #expect(repeated == look)
        }

        let neon = try await director.direct(prompt: "rainy neon night, green shadows, heavy halation", catalog: catalog)
        #expect(neon.filmStockId == "cinestill_800t")
        #expect(neon.halationScale > 1.0)
        #expect(neon.printerLights == SIMD3<Double>(20, 27, 25))

        let pastel = try await director.direct(prompt: "bright editorial pastel portrait", catalog: catalog)
        #expect(["kodak_portra_400", "fuji_pro_400h", "fuji_astia_soft"].contains(pastel.filmStockId))
        #expect((pastel.printContrast ?? 1.0) <= 1.0)

        let gritty = try await director.direct(prompt: "high contrast gritty B&W street", catalog: catalog)
        #expect(["kodak_trix_400", "ilford_hp5_400", "fuji_acros_100"].contains(gritty.filmStockId))
        #expect((gritty.printContrast ?? 1.0) > 1.0)
        #expect(gritty.grainScale > 1.0)

        let monoPortrait = try await director.direct(prompt: "black and white portrait", catalog: catalog)
        #expect(["kodak_trix_400", "ilford_hp5_400", "fuji_acros_100"].contains(monoPortrait.filmStockId))

        let sunset = try await director.direct(prompt: "golden sunset warm memories", catalog: catalog)
        #expect(["kodak_gold_200", "kodak_ektar_100"].contains(sunset.filmStockId))
        #expect(sunset.printerLights == SIMD3<Double>(28, 25, 21))

        let anamorphic = try await director.direct(prompt: "anamorphic cinema widescreen", catalog: catalog)
        #expect(anamorphic.lensProfileId == "panavision_c_40_t2")
        #expect(anamorphic.aperture == 2.0)
        #expect(["vision3_500t_2383", "vision3_250d_2383", "kodak_vision3_50d_2383"].contains(anamorphic.filmStockId))

        // All 23 catalog stock IDs are covered explicitly and resolve to themselves.
        for stockID in catalog.stockIDs {
            let look = try await director.direct(prompt: stockID, catalog: catalog)
            #expect(look.filmStockId == stockID, "\(stockID) did not resolve to itself: \(look.filmStockId)")
        }

        // Applying a directed look updates DarkroomState fields (and stays within aperture range).
        await MainActor.run {
            let darkroom = DarkroomState(coordinator: nil)
            darkroom.applyDirectedLook(anamorphic)
            #expect(darkroom.selectedFilmStockId == anamorphic.filmStockId)
            #expect(darkroom.selectedLensId == "panavision_c_40_t2")
            #expect(abs(darkroom.aperture - 2.0) < 1e-9)
        }
    }
}
