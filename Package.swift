// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Compressor",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Compressor", targets: ["Compressor"])
    ],
    targets: [
        .executableTarget(
            name: "Compressor",
            path: "Compressor",
            exclude: ["Resources/Info.plist", "Resources/AppIcon.icon"],
            resources: [
                .copy("Resources/bin")
            ]
        )
    ]
)
