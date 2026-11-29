// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "WhereTheGBs",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "WhereTheGBs", targets: ["WhereTheGBs"])
    ],
    targets: [
        .systemLibrary(
            name: "CSQLite",
            path: "Sources/CSQLite"
        ),
        .executableTarget(
            name: "WhereTheGBs",
            dependencies: ["CSQLite"],
            path: "Sources/WhereTheGBs"
        ),
        .testTarget(
            name: "WhereTheGBsTests",
            dependencies: ["WhereTheGBs", "CSQLite"],
            path: "Tests/WhereTheGBsTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
