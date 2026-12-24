// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CollageKit",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "CollageKit", targets: ["CollageKit"])],
    targets: [
        .target(name: "CollageKit"),
        .testTarget(name: "CollageKitTests", dependencies: ["CollageKit"]),
    ],
    swiftLanguageModes: [.v5]
)
