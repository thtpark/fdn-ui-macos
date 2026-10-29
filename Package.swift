// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "FoundationDesktop",
  platforms: [.macOS(.v14)],
  products: [.executable(name: "FoundationDesktop", targets: ["FoundationDesktop"])],
  targets: [
    .target(name: "FoundationCore"),
    .target(name: "FoundationUI", dependencies: ["FoundationCore"]),
    .executableTarget(name: "FoundationDesktop", dependencies: ["FoundationUI"]),
    .testTarget(name: "FoundationCoreTests", dependencies: ["FoundationCore"]),
    .testTarget(name: "FoundationUITests", dependencies: ["FoundationUI", "FoundationCore"]),
  ]
)
