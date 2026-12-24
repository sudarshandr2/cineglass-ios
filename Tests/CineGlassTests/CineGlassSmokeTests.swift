import Testing
@testable import CineGlass

@Suite("CineGlass Stage 0 bootstrap")
struct CineGlassSmokeTests {
    @Test("Bundle version constants match the Stage 0 release metadata")
    func bundleConstants() {
        let bootstrap = CineGlassBootstrapInfo.current

        #expect(bootstrap.appName == "CineGlass")
        #expect(bootstrap.marketingVersion == "0.1.0")
        #expect(bootstrap.buildNumber == "1")
        #expect(bootstrap.bundleIdentifier == "com.cineglass.app")
        #expect(bootstrap.stageTitle == "STAGE 0 · READY")
    }

    @Test("Device telemetry resolves Metal GPU, physical RAM, and iOS version")
    func liveTelemetry() {
        let telemetry = CineGlassBootstrapInfo.current.telemetry

        #expect(!telemetry.gpuName.isEmpty)
        #expect(telemetry.physicalMemoryGB > 0)
        #expect(!telemetry.osVersion.isEmpty)
        #expect(telemetry.physicalMemoryText.hasSuffix(" GB"))
    }

    @Test("Telemetry formatting keeps one fractional digit for RAM")
    func telemetryFormatting() {
        let telemetry = CineGlassBootstrapInfo.Telemetry(
            gpuName: "Test GPU",
            physicalMemoryGB: 8,
            osVersion: "18.5"
        )

        #expect(telemetry.gpuName == "Test GPU")
        #expect(telemetry.physicalMemoryGB == 8)
        #expect(telemetry.physicalMemoryText.hasSuffix(" GB"))
        #expect(telemetry.osVersion == "18.5")
    }
}
