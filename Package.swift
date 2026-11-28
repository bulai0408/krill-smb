// swift-tools-version: 6.2
import PackageDescription

// libsmb2 (LGPL 2.1 or later) and a thin Swift wrapper, shipped as one dynamic framework.
// The C target holds the vendored library untouched (see libsmb2.lock); it is linked into the
// wrapper's dynamic library, so the framework is the only thing an app embeds.
let package = Package(
    name: "KrillSMB",
    platforms: [.iOS(.v18), .tvOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "KrillSMB", type: .dynamic, targets: ["KrillSMB"]),
    ],
    targets: [
        .target(
            name: "CLibSMB2",
            path: "Sources/CLibSMB2",
            exclude: ["libsmb2/COPYING", "libsmb2/LICENCE-LGPL-2.1.txt"],
            sources: ["libsmb2/lib"],
            publicHeadersPath: "shim",
            cSettings: [
                // include/apple/config.h leaves HAVE_LIBKRB5 undefined: no Kerberos, the built-in NTLMSSP only.
                .define("HAVE_CONFIG_H"),
                .define("_U_", to: "__attribute__((unused))"),
                .headerSearchPath("libsmb2/include"),
                .headerSearchPath("libsmb2/include/smb2"),
                .headerSearchPath("libsmb2/include/apple"),
                .headerSearchPath("libsmb2/lib"),
            ],
        ),
        .target(
            name: "KrillSMB",
            dependencies: ["CLibSMB2"],
            swiftSettings: [.swiftLanguageMode(.v6)],
        ),
        .testTarget(
            name: "KrillSMBTests",
            dependencies: ["KrillSMB"],
            swiftSettings: [.swiftLanguageMode(.v6)],
        ),
    ],
)
