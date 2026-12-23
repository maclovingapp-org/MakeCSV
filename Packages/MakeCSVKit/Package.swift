// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MakeCSVKit",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "MakeCSVKit", targets: ["MakeCSVKit"]),
        .executable(name: "makecsv", targets: ["makecsv"]),
    ],
    targets: [
        .target(
            name: "MakeCSVKit",
            // PaddleOCR PP-OCRv6 small, compiled for Core ML (Apache-2.0; see Scripts/paddleocr).
            resources: [.copy("Resources/PaddleOCR")]
        ),
        .executableTarget(name: "makecsv", dependencies: ["MakeCSVKit"]),
        .testTarget(
            name: "MakeCSVKitTests",
            dependencies: ["MakeCSVKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
