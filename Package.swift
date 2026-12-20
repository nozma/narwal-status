// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "narwal-status",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "narwal-status", targets: ["NarwalStatus"]),
        .executable(name: "narwal-reader", targets: ["NarwalReaderCLI"]),
        .executable(name: "narwal-dust-bin", targets: ["NarwalDustBin"]),
        .executable(name: "narwal-replace", targets: ["NarwalReplace"]),
        .executable(name: "narwal-control", targets: ["NarwalControlCLI"]),
        .executable(name: "narwal-remote", targets: ["NarwalRemote"])
    ],
    targets: [
        .target(name: "NarwalSupport"),
        .executableTarget(name: "NarwalStatus", dependencies: ["NarwalSupport"]),
        .target(name: "NarwalReader", dependencies: ["NarwalSupport"]),
        .executableTarget(name: "NarwalReaderCLI", dependencies: ["NarwalReader"]),
        .executableTarget(name: "NarwalDustBin", dependencies: ["NarwalReader", "NarwalSupport"]),
        .executableTarget(name: "NarwalReplace", dependencies: ["NarwalReader", "NarwalSupport", "NarwalControl"]),
        .target(name: "NarwalControl", dependencies: ["NarwalReader", "NarwalSupport"]),
        .executableTarget(name: "NarwalControlCLI", dependencies: ["NarwalControl"]),
        .executableTarget(name: "NarwalRemote", dependencies: ["NarwalControl", "NarwalReader", "NarwalSupport"]),
        .testTarget(name: "NarwalStatusTests", dependencies: [
            "NarwalStatus", "NarwalReader", "NarwalSupport", "NarwalDustBin", "NarwalControl"
        ])
    ]
)
