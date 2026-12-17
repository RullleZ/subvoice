// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SubVoice",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SubVoice", targets: ["SubVoice"])
    ],
    dependencies: [],
    targets: [
        .executableTarget(
            name: "SubVoice",
            dependencies: [],
            path: "Sources/SubVoice"
        )
    ]
)
