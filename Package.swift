// swift-tools-version: 6.0
//
// Local Windows (Metal Developer Tools) + WSL2 xtool build manifest for CineGlass.
//
// This package is ONLY used by the local wireless-deploy workflow
// (`Scripts/build-local-windows.ps1`). XcodeGen (`project.yml`) remains the single
// source of truth for the `macos-26` GitHub Actions CI build and Simulator tests.
//
// Mirrors project.yml's CineGlass app target:
//   - iOS deployment target 18.0
//   - Swift 6 language mode (complete strict concurrency is the Swift 6 default)
//   - single library product (xtool requires `.library`, not `.executable`)
//   - `App/` + `Sources/` sources, excluding Metal shader sources (compiled separately
//     by metal.exe into `build/metal/default.metallib`) and App bundle metadata
//     (`Info.plist`, `Assets.xcassets` — delivered through `xtool.yml` instead).
//   - `Resources/` JSON catalogs are delivered as root folder references via
//     `xtool.yml` so `Bundle.main` lookups match the Xcode build layout exactly.

import PackageDescription

let package = Package(
    name: "CineGlass",
    platforms: [
        .iOS(.v18),
    ],
    products: [
        .library(
            name: "CineGlass",
            targets: ["CineGlass"]
        ),
    ],
    targets: [
        .target(
            name: "CineGlass",
            path: ".",
            exclude: [
                "App/Info.plist",
                "App/Assets.xcassets",
                "Sources/Camera/Shaders",
                "Sources/FilmEngine/Shaders",
                "Sources/FilmEngine/SpectralV3/Shaders",
                "Sources/OpticalEngine/Shaders",
            ],
            sources: [
                "App",
                "Sources",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
