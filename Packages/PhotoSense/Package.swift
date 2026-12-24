// swift-tools-version: 6.0
import PackageDescription

// Photo analysis shared by LightTable Mac and Mobile: Foundation, CoreGraphics, CoreImage, ImageIO and Vision only.
let package = Package(
    name: "PhotoSense",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "PhotoSense", targets: ["PhotoSense"])],
    targets: [
        .target(name: "PhotoSense"),
        .testTarget(name: "PhotoSenseTests", dependencies: ["PhotoSense"]),
    ],
    swiftLanguageModes: [.v5]
)
