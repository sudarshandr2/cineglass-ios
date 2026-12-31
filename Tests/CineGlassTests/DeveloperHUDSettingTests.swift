import Foundation
import Testing
@testable import CineGlass

@Suite("Developer HUD preference & Live Depth quick toggle preference")
struct DeveloperHUDSettingTests {
    @Test("developerHUDEnabled defaults to false and persists across reads")
    func developerHUDDefaultsOffAndPersists() throws {
        let suiteName = "DeveloperHUDSettingTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Fresh domain: absent key must read as false (default OFF).
        #expect(defaults.object(forKey: DeveloperHUDSetting.defaultsKey) == nil)
        #expect(DeveloperHUDSetting.isEnabled(in: defaults) == false)

        // Toggle ON persists to UserDefaults under the canonical key.
        DeveloperHUDSetting.setEnabled(true, in: defaults)
        #expect(DeveloperHUDSetting.isEnabled(in: defaults) == true)
        #expect(defaults.bool(forKey: DeveloperHUDSetting.defaultsKey) == true)

        // Toggle OFF persists as well.
        DeveloperHUDSetting.setEnabled(false, in: defaults)
        #expect(DeveloperHUDSetting.isEnabled(in: defaults) == false)
        #expect(defaults.bool(forKey: DeveloperHUDSetting.defaultsKey) == false)

        // The canonical key is namespaced to the app.
        #expect(DeveloperHUDSetting.defaultsKey == "cineglass.developerHUD.enabled")
    }

    @Test("Live Depth quick toggle remembers the last non-off engine and defaults to AI Depth")
    func liveDepthQuickPreferencePersists() throws {
        let suiteName = "LiveDepthQuickPreferenceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Fresh domain defaults to the canonical AI Depth engine.
        #expect(LiveDepthQuickPreference.load(from: defaults) == .depthPro2S)

        // Saving a non-off engine persists it.
        LiveDepthQuickPreference.save(.hardwareDepth, to: defaults)
        #expect(LiveDepthQuickPreference.load(from: defaults) == .hardwareDepth)

        LiveDepthQuickPreference.save(.compactDepthPro2S, to: defaults)
        #expect(LiveDepthQuickPreference.load(from: defaults) == .compactDepthPro2S)

        // `.off` is ignored so the toggle always has an engine to return to.
        LiveDepthQuickPreference.save(.off, to: defaults)
        #expect(LiveDepthQuickPreference.load(from: defaults) == .compactDepthPro2S)

        // Corrupt or `.off` raw values fall back to AI Depth.
        defaults.set(LiveDepthApproach.off.rawValue, forKey: LiveDepthQuickPreference.defaultsKey)
        #expect(LiveDepthQuickPreference.load(from: defaults) == .depthPro2S)
        defaults.set("not-an-engine", forKey: LiveDepthQuickPreference.defaultsKey)
        #expect(LiveDepthQuickPreference.load(from: defaults) == .depthPro2S)
    }

    @Test("Film index card specs keep stock codes and subtitles compact for the drawer cards")
    func filmStockCardSpecsAreCompact() throws {
        let catalog = FilmStockLoader.loadCatalog(from: .main)
        #expect(catalog.count == 23)
        var pairs = Set<String>()
        for stock in catalog {
            let spec = FilmStockCardSpec.spec(for: stock)
            #expect(!spec.code.isEmpty, "\(stock.id) code empty")
            #expect(spec.code.count <= 7, "\(stock.id) code too long: \(spec.code)")
            #expect(!spec.subtitle.isEmpty, "\(stock.id) subtitle empty")
            #expect(spec.subtitle.count <= 10, "\(stock.id) subtitle too long: \(spec.subtitle)")
            #expect(spec.keyHex != nil)
            #expect(spec.tileKeyHexes.count == 3)
            #expect(spec.tileValue.contains(spec.code))
            pairs.insert("\(spec.code)|\(spec.subtitle)")
        }
        // Every one of the 23 catalog stocks has a unique, instantly legible (code, subtitle) pair
        // (no duplicate `100F E-6` or `400 B&W` labels).
        #expect(pairs.count == 23, "duplicate film index labels: \(pairs.count) unique of 23")
        let provia = catalog.first { $0.id == "fuji_provia_100f" }.map { FilmStockCardSpec.spec(for: $0) }
        let astia = catalog.first { $0.id == "fuji_astia_soft" }.map { FilmStockCardSpec.spec(for: $0) }
        #expect(provia?.code == "PROVIA" && provia?.subtitle == "100F E-6")
        #expect(astia?.code == "ASTIA" && astia?.subtitle == "100F E-6")
        #expect(FilmStockCardSpec.none.tileValue == "None")
        #expect(FilmStockCardSpec.none.subtitle.isEmpty)
    }
}
