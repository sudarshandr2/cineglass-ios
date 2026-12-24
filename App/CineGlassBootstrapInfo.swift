import Foundation
import Metal

/// Testable bootstrap constants and live device telemetry for the Stage 0 proof-of-life screen.
struct CineGlassBootstrapInfo: Sendable, Equatable {
    /// Live device facts rendered in the telemetry card.
    struct Telemetry: Sendable, Equatable {
        let gpuName: String
        let physicalMemoryGB: Double
        let osVersion: String

        /// Human-readable RAM string with one fractional digit, e.g. `"8.0 GB"`.
        var physicalMemoryText: String {
            "\(physicalMemoryGB.formatted(.number.precision(.fractionLength(1)))) GB"
        }

        /// Captures the current device's Metal GPU, physical memory, and OS version.
        static func live() -> Telemetry {
            let version = ProcessInfo.processInfo.operatingSystemVersion
            let osVersion = version.patchVersion > 0
                ? "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
                : "\(version.majorVersion).\(version.minorVersion)"

            return Telemetry(
                gpuName: MTLCreateSystemDefaultDevice()?.name ?? "Unavailable",
                physicalMemoryGB: Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0,
                osVersion: osVersion
            )
        }
    }

    let appName: String
    let marketingVersion: String
    let buildNumber: String
    let bundleIdentifier: String
    let stageTitle: String
    let telemetry: Telemetry

    /// Values resolved from the running app bundle.
    static let current = CineGlassBootstrapInfo(
        appName: "CineGlass",
        marketingVersion: bundleString(forKey: "CFBundleShortVersionString", fallback: "0.1.0"),
        buildNumber: bundleString(forKey: "CFBundleVersion", fallback: "1"),
        bundleIdentifier: Bundle.main.bundleIdentifier ?? "com.cineglass.app",
        stageTitle: "STAGE 0 · READY",
        telemetry: .live()
    )

    private static func bundleString(forKey key: String, fallback: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? fallback
    }
}
