// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MetalScannerCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MetalScannerCore",
            targets: ["MetalScannerCore"]
        )
    ],
    targets: [
        .target(
            name: "MetalScannerCore"
        ),
        .testTarget(
            name: "MetalScannerCoreTests",
            dependencies: ["MetalScannerCore"]
        )
    ]
)
