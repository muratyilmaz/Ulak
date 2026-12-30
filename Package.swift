// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Ulak",
    platforms: [.iOS("16.4"), .macOS(.v13)],
    products: [
        .library(name: "UlakCore", targets: ["UlakCore"]),
        .library(name: "Ulak", targets: ["Ulak"]),
        .library(name: "UlakLogging", targets: ["UlakLogging"]),
        .library(name: "UlakTesting", targets: ["UlakTesting"])
    ],
    targets: [
        .target(name: "UlakCore"),
        .target(name: "Ulak", dependencies: ["UlakCore"]),
        .target(name: "UlakLogging", dependencies: ["UlakCore"]),
        .target(name: "UlakTesting", dependencies: ["UlakCore"]),
        .target(name: "FeatureFixtures", dependencies: ["UlakCore"], path: "Tests/FeatureFixtures"),
        .testTarget(
            name: "UlakTests", dependencies: ["Ulak", "UlakCore", "UlakLogging", "UlakTesting", "FeatureFixtures"]
        )
    ],
    swiftLanguageModes: [.v6]
)
