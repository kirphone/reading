// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DjVuKit",
    platforms: [
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "DjVuKit",
            targets: ["DjVuKit"]
        )
    ],
    targets: [
        .target(
            name: "CDjVuDec",
            path: "Sources/CDjVuDec",
            publicHeadersPath: "include"
        ),
        .target(
            name: "DjVuKit",
            dependencies: ["CDjVuDec"],
            path: "Sources/DjVuKit"
        )
    ]
)
