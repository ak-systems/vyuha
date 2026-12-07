// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Vyuha",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "VyuhaCore"),
        .executableTarget(name: "Vyuha", dependencies: ["VyuhaCore"]),
        .executableTarget(name: "VyuhaCoreTests", dependencies: ["VyuhaCore"], path: "Tests/VyuhaCoreTests"),
    ]
)
