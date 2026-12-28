// swift-tools-version: 6.0
import PackageDescription
import AppleProductTypes

let package = Package(
    name: "DepthPro2",
    platforms: [.iOS("18.0")],
    products: [
        .iOSApplication(
            name: "DepthPro2",
            targets: ["AppModule"],
            bundleIdentifier: "com.retasu.depthpro2",
            teamIdentifier: "",
            displayVersion: "2.0",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .camera),
            accentColor: .presetColor(.blue),
            supportedDeviceFamilies: [.phone, .pad],
            supportedInterfaceOrientations: [.portrait, .landscapeLeft, .landscapeRight],
            capabilities: [
                .camera(purposeString: "深度推定と3Dスキャンのためにカメラを使用します"),
                .photoLibraryAdd(purposeString: "深度画像を写真に保存します"),
            ]
        )
    ],
    targets: [
        .executableTarget(name: "AppModule", path: ".", exclude: ["Package.swift"])
    ]
)
