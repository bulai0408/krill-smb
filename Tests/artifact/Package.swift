// swift-tools-version: 6.2
import PackageDescription

// The repository's tests, linked against the built framework instead of the sources.
// Scripts/test.sh --artifact copies this manifest to build/artifact-test and links Tests/ beside it.
// It is a package of its own because a module built from a .swiftinterface cannot be loaded by
// code of the package it was built in.
let package = Package(
    name: "KrillSMBArtifactTests",
    platforms: [.macOS(.v15)],
    targets: [
        .binaryTarget(name: "KrillSMB", path: "../KrillSMB.xcframework"),
        .testTarget(
            name: "KrillSMBTests",
            dependencies: ["KrillSMB"],
            path: "Tests/KrillSMBTests",
            swiftSettings: [.swiftLanguageMode(.v6)],
        ),
    ],
)
