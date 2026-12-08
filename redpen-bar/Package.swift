// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "redpen-bar",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "RedpenBarCore"),
        .executableTarget(
            name: "RedpenBar",
            dependencies: ["RedpenBarCore"]
        ),
        .testTarget(
            name: "RedpenBarCoreTests",
            dependencies: ["RedpenBarCore"]
        ),
        .testTarget(
            name: "RedpenBarTests",
            dependencies: ["RedpenBar", "RedpenBarCore"]
        ),
    ]
)
