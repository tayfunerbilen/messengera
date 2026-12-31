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
        // macOS, Objective-C: the screen of a simulator.
        .target(name: "EraSim"),
        // macOS: requests, sessions, ringing, push, socket.
        .target(name: "EraService", dependencies: ["EraCore", "EraVoice", "EraSim"]),
        // macOS shows the texts of Info.plist when it asks the user for a permission.
        .executableTarget(name: "era", dependencies: ["EraService"], exclude: ["Info.plist"], linkerSettings: [
            .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker", "\(Context.packageDirectory)/Sources/era/Info.plist"]),
        ]),
        .testTarget(name: "EraCoreTests", dependencies: ["EraCore"]),
        .testTarget(name: "EraVoiceTests", dependencies: ["EraVoice"]),
        .testTarget(name: "EraServiceTests", dependencies: ["EraService"]),
    ]
)
