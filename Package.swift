// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LogicChat",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "LogicChat", targets: ["LogicChat"])],
    targets: [.executableTarget(name: "LogicChat")]
)
