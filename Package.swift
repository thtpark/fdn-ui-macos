// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "FoundationDesktop",
  platforms: [.macOS(.v14), .iOS(.v17)],
  products: [
    .library(name: "FoundationCore", targets: ["FoundationCore"]),
    .executable(name: "FoundationDesktop", targets: ["FoundationDesktop"]),
    .executable(name: "FoundationLiveAcceptance", targets: ["FoundationLiveAcceptance"]),
  ],
  dependencies: [
    .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.10.1")
  ],
  targets: [
    .target(name: "FoundationCore"),
    .target(
      name: "FoundationUI",
      dependencies: [
        "FoundationCore",
        .product(name: "SwiftTerm", package: "SwiftTerm", condition: .when(platforms: [.macOS])),
      ]),
    .executableTarget(name: "FoundationDesktop", dependencies: ["FoundationUI", "FoundationCore"]),
    .executableTarget(
      name: "FoundationLiveAcceptance", dependencies: ["FoundationUI", "FoundationCore"]),
    .testTarget(name: "FoundationCoreTests", dependencies: ["FoundationCore"]),
    .testTarget(name: "FoundationUITests", dependencies: ["FoundationUI", "FoundationCore"]),
  ]
)
