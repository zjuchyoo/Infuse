// swift-tools-version:5.9
// 纯逻辑代码（不依赖 UIKit / AVFoundation），可以在 Linux 上用 `swift test` 测试。
// 同一批源文件也直接编进 App（见 project.yml），所以这里只能 import Foundation。
import PackageDescription

let package = Package(
    name: "InfuseCore",
    targets: [
        .target(name: "InfuseCore", path: "Sources/InfuseCore"),
        .testTarget(
            name: "InfuseCoreTests",
            dependencies: ["InfuseCore"],
            path: "Tests/InfuseCoreTests"
        ),
    ]
)
