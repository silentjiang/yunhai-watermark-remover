// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "YunHai",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "YunHai",
            path: "Sources/YunHai"
        )
    ]
)
