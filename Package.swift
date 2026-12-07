// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "uview",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "uview", path: "Sources/uview")
    ]
)
