// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DiskLang",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "DiskCore", targets: ["DiskCore"]),
        .executable(name: "DiskLangApp", targets: ["DiskLangApp"])
    ],
    targets: [
        .target(
            name: "CSMARTBridge",
            path: "Sources/CSMARTBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "DiskCore",
            dependencies: ["CSMARTBridge"],
            path: "Sources/DiskCore",
            linkerSettings: [
                .linkedFramework("DiskArbitration"),
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation")
            ]
        ),
        .executableTarget(
            name: "DiskLangApp",
            dependencies: ["DiskCore"],
            path: "Sources/DiskLangApp"
        ),
        .testTarget(
            name: "DiskCoreTests",
            dependencies: ["DiskCore"],
            path: "Tests/DiskCoreTests"
        )
    ]
)
