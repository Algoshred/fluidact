// swift-tools-version:5.9
import PackageDescription

/// The setting WhisperKit's own Package.swift uses.
let vendored: [SwiftSetting] = [.enableExperimentalFeature("StrictConcurrency")]

let package = Package(
    name: "FluidAct",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "FluidActCore"),
        .target(name: "ArgmaxCore", path: "Vendor/WhisperKit/Sources/ArgmaxCore", swiftSettings: vendored),
        .target(name: "WhisperKit", dependencies: ["ArgmaxCore"], path: "Vendor/WhisperKit/Sources/WhisperKit", swiftSettings: vendored),
        .executableTarget(name: "FluidAct", dependencies: ["FluidActCore", "WhisperKit"]),
        .testTarget(name: "FluidActCoreTests", dependencies: ["FluidActCore"]),
    ]
)
