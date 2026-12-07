// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FocusOn",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "FocusOn", targets: ["FocusOn"]),
               .executable(name: "FocusReplay", targets: ["FocusReplay"]),
               .executable(name: "FocusGazeDebug", targets: ["FocusGazeDebug"])],
    dependencies: [.package(url: "https://github.com/jpsim/Yams.git", exact: "6.2.2")],
    targets: [
        .target(name: "FocusCore", resources: [.copy("Resources/scene-modes.json")]),
        .target(name: "FocusConfiguration", dependencies: [.product(name: "Yams", package: "Yams")]),
        .target(name: "FocusInference", dependencies: ["FocusCore", "FocusConfiguration"]),
        .target(name: "FocusSignals", dependencies: ["FocusCore"]),
        .target(name: "FocusStorage", dependencies: ["FocusCore"]),
        .target(name: "FocusRecording", dependencies: ["FocusCore", "FocusStorage", "FocusInference", "FocusSignals"]),
        .executableTarget(name: "FocusReplay", dependencies: ["FocusCore", "FocusStorage"]),
        .target(name: "FocusVision", dependencies: ["FocusCore", "FocusConfiguration"]),
        .executableTarget(name: "FocusOn", dependencies: ["FocusCore", "FocusVision", "FocusRecording", "FocusSignals", "FocusStorage", "FocusInference", "FocusConfiguration"],
                          exclude: ["Resources/phase-pet.png"],
                          resources: [.copy("Resources/phase-peek.png")]),
        .executableTarget(name: "FocusGazeDebug", dependencies: ["FocusCore", "FocusVision"]),
        .executableTarget(name: "FocusSceneEval", dependencies: ["FocusCore", "FocusConfiguration", "FocusInference"]),
        .executableTarget(name: "FocusSceneChecks", dependencies: ["FocusCore", "FocusSignals", "FocusStorage", "FocusInference", "FocusConfiguration", "FocusVision", "FocusRecording"], path: "Tests/FocusSceneChecks"),
        .executableTarget(name: "FocusCoreChecks", dependencies: ["FocusCore"], path: "Tests/FocusCoreTests"),
        .executableTarget(name: "FocusRecordingChecks", dependencies: ["FocusCore", "FocusStorage", "FocusRecording"],
                          path: "Tests/FocusRecordingChecks"),
        .executableTarget(name: "FocusSemanticChecks", dependencies: ["FocusCore", "FocusVision"], path: "Tests/FocusSemanticTests")
    ]
)
