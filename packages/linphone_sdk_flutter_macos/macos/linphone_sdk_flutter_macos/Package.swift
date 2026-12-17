// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "linphone_sdk_flutter_macos",
    platforms: [.macOS(.v12)],
    products: [
        .library(
            name: "linphone-sdk-flutter-macos",
            targets: ["linphone_sdk_flutter_macos"]
        ),
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
        .package(
            url: "https://gitlab.linphone.org/BC/public/linphone-sdk-swift-macos.git",
            exact: "5.5.49"
        ),
    ],
    targets: [
        .target(
            name: "linphone_sdk_flutter_macos",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                .product(name: "linphonesw", package: "linphone-sdk-swift-macos"),
            ],
            linkerSettings: [.linkedFramework("AVFoundation")]
        ),
    ]
)
