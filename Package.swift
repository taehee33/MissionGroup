// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MissionGroup",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "MissionGroup",
            path: "Sources/MissionGroup"
        )
    ]
)
