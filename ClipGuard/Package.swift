// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "check-clipboard",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "clipguard", targets: ["clipguard"]),
    ],
    targets: [
        // Detection (做法1 swizzle + 做法2 XPC + poll), health checks, TeamViewer prefetch.
        .target(name: "ClipGuardCore", path: "Sources/ClipGuardCore"),
        .executableTarget(name: "clipguard", dependencies: ["ClipGuardCore"], path: "Sources/clipguard"),
        // Test helpers: write to a NAMED pasteboard / simulate TeamViewer's lazy promise.
        .executableTarget(name: "cg-writer", dependencies: ["ClipGuardCore"], path: "Sources/cg-writer"),
        .executableTarget(name: "cg-promiser", dependencies: ["ClipGuardCore"], path: "Sources/cg-promiser"),
        .testTarget(name: "ClipGuardCoreTests", dependencies: ["ClipGuardCore"], path: "Tests/ClipGuardCoreTests"),
        // Spawns the built executables; depending on them makes `swift test` build them.
        .testTarget(name: "ScenarioTests", dependencies: ["clipguard", "cg-writer", "cg-promiser"],
                    path: "Tests/ScenarioTests"),
    ]
)
