// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwiftGraphValidationExample",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(name: "cascade-kit", path: "../../../../.."),
        .package(url: "https://github.com/davecom/SwiftGraph.git", exact: "4.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "swiftgraph-validation",
            dependencies: [
                .product(name: "CascadeKit", package: "cascade-kit"),
                .product(name: "SwiftGraph", package: "SwiftGraph"),
            ]
        ),
        .testTarget(
            name: "SwiftGraphValidationExampleTests",
            dependencies: [
                "swiftgraph-validation",
                .product(name: "CascadeKit", package: "cascade-kit"),
                .product(name: "SwiftGraph", package: "SwiftGraph"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
