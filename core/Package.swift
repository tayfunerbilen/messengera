// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EraCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        // The only product the iPhone app uses.
        .library(name: "EraCore", targets: ["EraCore"]),
        .executable(name: "era", targets: ["era"]),
    ],
    targets: [
        .target(name: "EraCore"),
        // macOS: what is said and understood in a call, and how risky an action is.
        .target(name: "EraVoice", dependencies: ["EraCore"]),
        // macOS: requests, sessions, ringing, push, socket.
        .target(name: "EraService", dependencies: ["EraCore", "EraVoice"]),
        .executableTarget(name: "era", dependencies: ["EraService"]),
        .testTarget(name: "EraCoreTests", dependencies: ["EraCore"]),
        .testTarget(name: "EraVoiceTests", dependencies: ["EraVoice"]),
        .testTarget(name: "EraServiceTests", dependencies: ["EraService"]),
    ]
)
