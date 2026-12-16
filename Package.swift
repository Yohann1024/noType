// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ShuoXie",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "ShuoXie",
            path: "Sources/ShuoXie",
            swiftSettings: [.unsafeFlags(["-swift-version", "5"])]
        )
    ]
)
