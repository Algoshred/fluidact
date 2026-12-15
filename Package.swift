// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "FluidAct",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "FluidActCore"),
        .executableTarget(name: "FluidAct", dependencies: ["FluidActCore"]),
        .testTarget(name: "FluidActCoreTests", dependencies: ["FluidActCore"]),
    ]
)
