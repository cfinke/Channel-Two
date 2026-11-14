// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ChannelTwo",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "ChannelTwo", path: "Sources/ChannelTwo")
    ]
)
