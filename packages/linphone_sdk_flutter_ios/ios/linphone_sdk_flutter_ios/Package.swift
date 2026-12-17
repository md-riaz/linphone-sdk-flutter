// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "linphone_sdk_flutter_ios",
    platforms: [.iOS(.v15)],
    products: [
        .library(
            name: "linphone-sdk-flutter-ios",
            targets: ["linphone_sdk_flutter_ios"]
        ),
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
        .package(
            url: "https://gitlab.linphone.org/BC/public/linphone-sdk-swift-ios.git",
            exact: "5.5.49"
        ),
    ],
    targets: [
        .target(
            name: "linphone_sdk_flutter_ios",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                .product(name: "linphonesw", package: "linphone-sdk-swift-ios"),
            ]
        ),
    ]
)
