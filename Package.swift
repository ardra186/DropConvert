// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DropConvert",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "DropConvert", targets: ["DropConvert"]),
        .library(name: "DropConvertCore", targets: ["DropConvertCore"]),
    ],
    targets: [
        .target(name: "DropConvertCore"),
        .executableTarget(name: "DropConvert", dependencies: ["DropConvertCore"]),
        .testTarget(name: "DropConvertCoreTests", dependencies: ["DropConvertCore"]),
    ]
)
