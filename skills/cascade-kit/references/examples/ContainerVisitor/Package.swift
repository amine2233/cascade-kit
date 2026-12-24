// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ContainerVisitorExample",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(name: "cascade-kit", path: "../../../../..")
    ],
    targets: [
        .executableTarget(
            name: "container-visitor",
            dependencies: [.product(name: "CascadeKit", package: "cascade-kit")]
        ),
        .testTarget(
            name: "ContainerVisitorExampleTests",
            dependencies: ["container-visitor", .product(name: "CascadeKit", package: "cascade-kit")]
        )
    ],
    swiftLanguageModes: [.v6]
)
