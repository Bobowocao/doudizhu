// swift-tools-version: 5.9
// Alpha v0.3 core package: Models, Vision, Tracking, Automation, Storage.
import PackageDescription

let package = Package(
    name: "DoudizhuCounterCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "DoudizhuCounterCore",
            targets: ["DoudizhuCounterCore"]
        ),
    ],
    targets: [
        .target(
            name: "DoudizhuCounterCore",
            path: ".",
            exclude: [
                "App",
                "Views",
                "PiP",
                "Input",
                "AppIntents",
                "BroadcastExtension",
                "ShareExtension",
                "Resources/Assets.xcassets",
                "Resources/DoudizhuCounter.entitlements",
                "Resources/Info.plist",
                "Resources/known_layout_v1.bin",
                "Resources/known_layout_v1_meta.json",
                "Tests",
                "BUILD_AND_TEST_ON_MAC.md",
                "README_IOS.md",
                "project.yml",
            ],
            sources: [
                "Models",
                "Vision",
                "Tracking",
                "Automation",
                "Storage",
            ],
            resources: [
                .copy("Resources/DouZeroWeights"),
                .copy("Resources/DouZeroResNet"),
                .copy("Resources/CardVisionCNN"),
                .copy("Resources/GameCatalog.json"),
            ]
        ),
        .testTarget(
            name: "DoudizhuCounterCoreTests",
            dependencies: ["DoudizhuCounterCore"],
            path: "Tests",
            sources: [
                "CrossLanguageContractTests.swift",
                "VisionConsistencyTests.swift",
                "AlphaV03PipelineTests.swift",
                "MissingPlayExclusionTests.swift",
                "V071RegressionTests.swift",
                "V072RegressionTests.swift",
                "V073AtomicLedgerTests.swift",
                "V080ReleaseTests.swift",
                "V081RegressionTests.swift",
                "V082ReleaseTests.swift",
                "V084ReleaseTests.swift",
                "V090DouZeroTests.swift",
                "V091DouZeroRealWeightsTests.swift",
                "V092FreeLeadAndTurnAuditTests.swift",
                "V093StabilityAndVisibilityTests.swift",
                "V094ForensicTraceTests.swift",
                "V095UpgradeAndAuditTests.swift",
                "V0951HotfixRegressionTests.swift",
                "V096WPParityAuditTests.swift",
                "V096UpgradeAndFixTests.swift",
                "V0961HotfixRegressionTests.swift",
                "V100ResNetBrainTests.swift",
                "V101VoiceAndPiPIntentTests.swift",
                "V102StateMachineHotfixTests.swift",
                "CoreMLVFXRescueTests.swift",
                "V111HotfixRegressionTests.swift",
                "BrainAuditTests.swift",
                "EndgameExactSolverTests.swift",
                "V122AntiSelfLockoutTests.swift",
                "V200GoldenReplayTests.swift",
                "V201CleanupAuditTests.swift",
                "V210MultiGameCounterTests.swift",
                "GameCatalogTests.swift",
                "V220MultiGamePlatformTests.swift",
            ],
            resources: [
                .copy("Fixtures"),
            ]
        ),
    ]
)
