// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ShengStatus",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "ShengStatus", targets: ["ShengStatus"])
    ],
    targets: [
        .executableTarget(
            name: "ShengStatus",
            path: "Sources/ShengStatus"
        )
    ]
)
