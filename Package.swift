// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SignOnce",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "SignOnce"),
        .testTarget(name: "SignOnceTests", dependencies: ["SignOnce"])
    ]
)
