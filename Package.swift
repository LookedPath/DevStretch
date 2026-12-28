// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "DevStretch",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "DevStretch", targets: ["DevStretch"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.1")
    ],
    targets: [
        .executableTarget(
            name: "DevStretch",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "DevStretch",
            exclude: [
                "Info.plist",
                "Resources/DevStretch.icns"
            ],
            resources: [
                .copy("Resources/routine.json")
            ]
        ),
        .testTarget(
            name: "DevStretchTests",
            dependencies: ["DevStretch"],
            path: "DevStretchTests"
        )
    ]
)
