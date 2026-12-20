// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "HealthDayCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [.library(name: "HealthDayCore", targets: ["HealthDayCore"])],
    targets: [
        .target(name: "HealthDayCore", path: "Sources/Core"),
        .testTarget(name: "HealthDayCoreTests", dependencies: ["HealthDayCore"], path: "CoreTests")
    ]
)
