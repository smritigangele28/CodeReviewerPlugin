// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CodeReviewerPlugin",
    platforms: [.macOS(.v13), .iOS(.v13)],
    products: [
        .executable(name: "demo-app", targets: ["DemoApp"]),
        .executable(name: "CodeReviewerPluginCLI", targets: ["CodeReviewerPluginCLI"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-syntax.git", from: "509.0.0")
    ],
    targets: [
        .executableTarget(
            name: "CodeReviewerPluginCLI",
            dependencies: [
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax")
            ]
        ),
        .executableTarget(
            name: "DemoApp",
            plugins: [
                .plugin(name: "CodeReviewerPlugin")
            ]
        ),
        .plugin(
            name: "CodeReviewerPlugin",
            capability: .buildTool(),
            dependencies: ["CodeReviewerPluginCLI"],
            path: "Plugin/CodeReviewerPlugin"
        )
    ]
)
