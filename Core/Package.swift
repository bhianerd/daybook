// swift-tools-version:5.9
// Pure logic shared by the watch and iPhone apps. No Apple-only frameworks, so
// `swift test` runs on Linux CI too (cheap), and the apps compile these files directly.
import PackageDescription

let package = Package(
    name: "DaybookCore",
    products: [.library(name: "DaybookCore", targets: ["DaybookCore"])],
    targets: [
        .target(name: "DaybookCore"),
        .testTarget(name: "DaybookCoreTests", dependencies: ["DaybookCore"]),
    ]
)
