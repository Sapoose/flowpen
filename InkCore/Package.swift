// swift-tools-version:5.9
import PackageDescription

// Pure, Foundation-only ink engine core for FlowPen. The iOS app compiles Sources/InkCore directly;
// this package exists so the core builds and tests on Linux/macOS with `swift build` / `swift test`.
let package = Package(
    name: "InkCore",
    products: [
        .library(name: "InkCore", targets: ["InkCore"]),
    ],
    targets: [
        .target(name: "InkCore", path: "Sources/InkCore"),
        .testTarget(name: "InkCoreTests", dependencies: ["InkCore"], path: "Tests/InkCoreTests"),
    ],
    swiftLanguageVersions: [.v5]
)
