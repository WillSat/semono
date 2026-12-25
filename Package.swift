// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Semono",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "Semono", targets: ["Semono"])
    ],
    targets: [
        .target(
            name: "WidgetSupport",
            swiftSettings: [.unsafeFlags(["-application-extension"])]
        ),
        .executableTarget(
            name: "Semono",
            dependencies: ["WidgetSupport"],
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedFramework("CoreWLAN")
            ]
        ),
        .executableTarget(
            name: "stats_helper",
            path: "Helpers",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .testTarget(
            name: "SemonoTests",
            dependencies: ["Semono", "stats_helper", "WidgetSupport"]
        )
    ]
)
