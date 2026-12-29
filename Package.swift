// swift-tools-version: 6.0
import PackageDescription

// Compilation conditions for every target.
var conditions: [SwiftSetting] = []
var hostDependencies: [Target.Dependency] = ["RemoteProtocol", "RemoteMedia"]
var viewerDependencies: [Target.Dependency] = ["RemoteProtocol", "RemoteMedia", "RemoteClient"]

let package = Package(
    name: "Skyhand",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        // RemoteProtocol, RemoteMedia and RemoteClient are platform-neutral; the iOS app (iOS/) uses them.
        .library(name: "RemoteProtocol", targets: ["RemoteProtocol"]),
        .library(name: "RemoteMedia", targets: ["RemoteMedia"]),
        .library(name: "RemoteClient", targets: ["RemoteClient"]),
        .executable(name: "SkyhandHost", targets: ["SkyhandHost"]),
        .executable(name: "SkyhandViewer", targets: ["SkyhandViewer"]),
    ],
    targets: [
        .target(name: "RemoteProtocol", swiftSettings: conditions),
        .target(name: "RemoteMedia", dependencies: ["RemoteProtocol"], swiftSettings: conditions),
        .target(name: "RemoteClient", dependencies: ["RemoteProtocol", "RemoteMedia"], swiftSettings: conditions),
        .executableTarget(name: "SkyhandHost", dependencies: hostDependencies, swiftSettings: conditions),
        .executableTarget(name: "SkyhandViewer", dependencies: viewerDependencies, swiftSettings: conditions),
        .testTarget(name: "RemoteProtocolTests", dependencies: ["RemoteProtocol", "RemoteMedia"], swiftSettings: conditions),
        .testTarget(name: "HostTests", dependencies: ["SkyhandHost", "RemoteProtocol"], swiftSettings: conditions),
    ],
    swiftLanguageModes: [.v5]
)
