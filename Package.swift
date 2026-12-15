// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MRNG",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "MRNGCore", targets: ["MRNGCore"]),
        .executable(name: "mrngprobe", targets: ["mrngprobe"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
    ],
    targets: [
        .target(
            name: "MRNGCore",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux, .windows])),
            ]
        ),
        .executableTarget(name: "mrngprobe", dependencies: ["MRNGCore"]),
        .testTarget(name: "MRNGCoreTests", dependencies: ["MRNGCore"]),
    ]
)
