// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "myM",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "myM",
            path: "Sources/myM",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Quartz"),
                .linkedFramework("NetFS"),
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
