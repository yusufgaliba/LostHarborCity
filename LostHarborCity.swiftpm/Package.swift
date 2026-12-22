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
            displayVersion: "1.0",
            bundleVersion: "1",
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
            exclude: [
                "RemoteAssets"
            ],
            resources: [
                .process("GameAssets")
            ]
        )
    ]
)
