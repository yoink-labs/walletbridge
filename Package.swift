// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "WalletBridge",
    platforms: [.macOS(.v14), .iOS("17.4")],
    products: [.library(name: "WalletCore", targets: ["WalletCore"])],
    targets: [
        .target(name: "WalletCore"),
        .testTarget(name: "WalletCoreTests", dependencies: ["WalletCore"])
    ]
)
