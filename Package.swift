// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Steady",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "SteadyCore", targets: ["SteadyCore"]),
        .executable(name: "steady", targets: ["steady"]),
    ],
    targets: [
        .target(name: "SteadyCore"),
        .executableTarget(name: "steady", dependencies: ["SteadyCore"]),
        // The tests run the real `steady` binary, so it has to be built with them.
        .testTarget(name: "SteadyCoreTests", dependencies: ["SteadyCore", "steady"]),
    ]
)
