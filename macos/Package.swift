// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FocusOn",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "FocusOn", targets: ["FocusOn"]),
               .executable(name: "FocusGazeDebug", targets: ["FocusGazeDebug"])],
    dependencies: [.package(url: "https://github.com/jpsim/Yams.git", exact: "6.2.2")],
    targets: [
        .target(name: "FocusCore"),
        .target(name: "FocusVision", dependencies: ["FocusCore", .product(name: "Yams", package: "Yams")]),
        .executableTarget(name: "FocusOn", dependencies: ["FocusCore", "FocusVision"],
                          exclude: ["Resources/phase-pet.png"],
                          resources: [.copy("Resources/phase-peek.png")]),
        .executableTarget(name: "FocusGazeDebug", dependencies: ["FocusCore", "FocusVision"]),
        .executableTarget(name: "FocusCoreChecks", dependencies: ["FocusCore"], path: "Tests/FocusCoreTests"),
        .executableTarget(name: "FocusSemanticChecks", dependencies: ["FocusCore", "FocusVision"], path: "Tests/FocusSemanticTests")
    ]
)
