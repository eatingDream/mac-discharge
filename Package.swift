// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "mac-discharge",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "IPCProtocol", targets: ["IPCProtocol"]),
        .library(name: "WatchdogCore", targets: ["WatchdogCore"]),
        .executable(name: "mac-discharge-daemon", targets: ["mac-discharge-daemon"]),
        .executable(name: "mac-discharge", targets: ["mac-discharge"]),
        .executable(name: "MacDischarge", targets: ["MacDischarge"])
    ],
    targets: [
        .target(
            name: "CSMCBridge",
            path: "Sources/CSMCBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "IPCProtocol",
            path: "Sources/IPCProtocol"
        ),
        .target(
            name: "WatchdogCore",
            dependencies: [
                "CSMCBridge",
                "IPCProtocol"
            ],
            path: "Sources/WatchdogCore",
            linkerSettings: [
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "mac-discharge-daemon",
            dependencies: [
                "WatchdogCore",
                "CSMCBridge",
                "IPCProtocol"
            ],
            path: "Sources/Daemon"
        ),
        .executableTarget(
            name: "mac-discharge",
            dependencies: [
                "IPCProtocol"
            ],
            path: "Sources/CLI"
        ),
        .executableTarget(
            name: "MacDischarge",
            dependencies: [
                "IPCProtocol"
            ],
            path: "Sources/MenuBarApp",
            exclude: [
                "Info.plist"
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .testTarget(
            name: "WatchdogCoreTests",
            dependencies: [
                "WatchdogCore",
                "IPCProtocol"
            ],
            path: "Tests/WatchdogCoreTests"
        )
    ]
)
