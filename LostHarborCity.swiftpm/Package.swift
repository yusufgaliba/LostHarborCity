// swift-tools-version: 5.9

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "LostHarborCity",
    platforms: [
        .iOS("18.0")
    ],
    products: [
        .iOSApplication(
            name: "Lost Harbor City",
            targets: ["AppModule"],
            bundleIdentifier: "com.lostharbor.city",
            displayVersion: "1.1",
            bundleVersion: "2",
            appIcon: .asset("AppIcon"),
            accentColor: .presetColor(.orange),
            supportedDeviceFamilies: [
                .pad,
                .phone
            ],
            supportedInterfaceOrientations: [
                .landscapeLeft,
                .landscapeRight
            ],
            appCategory: .actionGames
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            path: ".",
            resources: [
                .process("GameAssets")
            ]
        )
    ]
)
