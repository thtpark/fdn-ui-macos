// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "FoundationDesktop",
  platforms: [.macOS(.v14), .iOS(.v17)],
  products: [
    .library(name: "FoundationCore", targets: ["FoundationCore"]),
    .executable(name: "FoundationDesktop", targets: ["FoundationDesktop"]),
  ],
  targets: [
    .target(name: "FoundationCore"),
    .target(name: "FoundationUI", dependencies: ["FoundationCore"]),
    .executableTarget(name: "FoundationDesktop", dependencies: ["FoundationUI", "FoundationCore"]),
    .testTarget(name: "FoundationCoreTests", dependencies: ["FoundationCore"]),
    .testTarget(name: "FoundationUITests", dependencies: ["FoundationUI", "FoundationCore"]),
  ]
)
