// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "cascade-kit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        // Products define the executables and libraries a package produces, making them visible to other
        // packages.
        .library(
            name: "CascadeKit",
            targets: ["CascadeKit"]
        ),
        .library(
            name: "CascadeTestingKit",
            targets: ["CascadeTestingKit"]
        )
    ],
    targets: [
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .target(
            name: "CascadeKit"
        ),
        .target(
            name: "CascadeTestingKit",
            dependencies: ["CascadeKit"]
        ),
        .testTarget(
            name: "CascadeKitTests",
            dependencies: ["CascadeKit"]
        ),
        .testTarget(
            name: "CascadeTestingKitTests",
            dependencies: ["CascadeKit", "CascadeTestingKit"]
        )
    ],
    swiftLanguageModes: [.v6]
)
