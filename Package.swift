// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WideAwake",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "WideAwake", targets: ["WideAwake"])],
    targets: [.executableTarget(name: "WideAwake")]
)
