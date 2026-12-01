// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "UnRealConsole",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "UnRealConsole",
            resources: [
                .copy("Resources/device_bridge.py"),
                .copy("Resources/remote_rpc.py"),
                .copy("Resources/remote_server.py"),
                .copy("Resources/remote_access.py"),
                .copy("Resources/remote_pairing.py"),
                .copy("Resources/RemoteWeb"),
                .copy("Resources/VERSION"),
                .copy("Resources/Fonts"),
                .copy("Resources/default-track.kmz"),
            ]
        ),
        .testTarget(name: "UnRealConsoleTests", dependencies: ["UnRealConsole"])
    ]
)
