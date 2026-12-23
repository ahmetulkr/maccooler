// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacCooler",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "MacCooler", targets: ["MacCooler"]),
        .library(name: "MacCoolerCore", targets: ["MacCoolerCore"]),
    ],
    targets: [
        .target(name: "MacCoolerCore"),
        .executableTarget(name: "MacCooler", dependencies: ["MacCoolerCore"]),
        .testTarget(name: "MacCoolerCoreTests", dependencies: ["MacCoolerCore"]),
    ],
    swiftLanguageModes: [.v5]
)
