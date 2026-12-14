// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MoneyCore",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "MoneyCore", targets: ["MoneyCore"])
    ],
    targets: [
        .target(
            name: "MoneyCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MoneyCoreTests",
            dependencies: ["MoneyCore"],
            resources: [.copy("CLI/Golden"), .copy("Ask/Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
