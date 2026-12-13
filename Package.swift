// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TransportLab",
    platforms: [.macOS(.v12)],
    products: [.library(name: "TransportKit", targets: ["TransportKit"])],
    targets: [
        .target(name: "TransportKit", path: "Modules/TransportKit"),
        .testTarget(name: "TransportKitTests", dependencies: ["TransportKit"], path: "Tests/TransportKitTests")
    ]
)
