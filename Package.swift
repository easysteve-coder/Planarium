// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Planarium",
    platforms: [
        .macOS(.v12), .iOS(.v15)
    ],
    products: [
        .executable(name: "planarium-preset-tool", targets: ["PlanariumPresetTool"]),
        .library(name: "PlanariumInput", targets: ["PlanariumInput"]),
        .library(name: "PlanariumMIDI", targets: ["PlanariumMIDI"]),
        .library(name: "PlanariumApplication", targets: ["PlanariumApplication"]),
        .library(name: "PlanariumScannerCore", targets: ["PlanariumScannerCore"]),
        .library(name: "PlanariumScannerDeviceModel", targets: ["PlanariumScannerDeviceModel"]),
        .library(name: "PlanariumScannerMacTransport", targets: ["PlanariumScannerMacTransport"]),
        .library(name: "PlanariumSimulationLink", targets: ["PlanariumSimulationLink"]),
        .library(name: "PlanariumSimulationBroadcast", targets: ["PlanariumSimulationBroadcast"]),
        .library(name: "PlanariumSimulationControl", targets: ["PlanariumSimulationControl"]),
        .library(name: "PlanariumScannerActiveControl", targets: ["PlanariumScannerActiveControl"]),
        .library(name: "PlanariumMusicCore", targets: ["PlanariumMusicCore"]),
        .library(name: "PlanariumControllerCore", targets: ["PlanariumControllerCore"]),
        .library(name: "PlanariumDomain", targets: ["PlanariumDomain"]),
        .library(name: "PlanariumSoundCore", targets: ["PlanariumSoundCore"]),
        .library(name: "PlanariumRuntime", targets: ["PlanariumRuntime"]),
        .library(name: "PlanariumAudio", targets: ["PlanariumAudio"]),
        .library(name: "PlanariumKit", targets: ["PlanariumKit"]),
        .library(name: "PlanariumScannerControlCore", targets: ["PlanariumScannerControlCore"]),

        .library(name: "PlanariumScannerCommissioning", targets: ["PlanariumScannerCommissioning"]),
        .library(name: "PlanariumScannerCommissioningControl", targets: ["PlanariumScannerCommissioningControl"]),
        .library(name: "PlanariumScannerSetupControl", targets: ["PlanariumScannerSetupControl"]),

        .library(name: "PlanariumPresets", targets: ["PlanariumPresets"]),
        .library(name: "PlanariumPatchAssistant", targets: ["PlanariumPatchAssistant"]),
        .library(name: "PlanariumPolarBenchmark", targets: ["PlanariumPolarBenchmark"]),
        .executable(name: "planarium-polar-bench", targets: ["PlanariumPolarBenchmarkCLI"]),
        .executable(name: "planarium-scanner-diag", targets: ["PlanariumScannerDiagnosticCLI"]),
        .executable(name: "Planarium", targets: ["Planarium"]),
        .executable(name: "PlanariumScannerSetup", targets: ["PlanariumScannerSetup"])
    ],
    targets: [
        .target(name: "LegacyPresetTestSupport", dependencies: ["PlanariumDomain", "PlanariumPresets", "PlanariumScannerControlCore", "PlanariumKit"], path: "Tests/LegacyPresetTestSupport"),
        .executableTarget(name: "PlanariumPresetTool", dependencies: ["PlanariumDomain", "PlanariumPresets", "PlanariumScannerControlCore"]),
        .target(name: "PlanariumScannerCore"),
        .testTarget(name: "PlanariumScannerCoreTests", dependencies: ["PlanariumScannerCore"]),
        .target(name: "PlanariumScannerDeviceModel", dependencies: ["PlanariumScannerCore"]),
        .testTarget(name: "PlanariumScannerDeviceModelTests", dependencies: ["PlanariumScannerCore", "PlanariumScannerDeviceModel"]),
        .target(name: "PlanariumScannerMacTransport", dependencies: ["PlanariumScannerCore"]),
        .target(name: "PlanariumSimulationLink", dependencies: ["PlanariumScannerCore"]),
        .target(name: "PlanariumSimulationBroadcast", dependencies: ["PlanariumScannerCore", "PlanariumScannerDeviceModel", "PlanariumSimulationLink"]),
        .target(name: "PlanariumSimulationControl", dependencies: ["PlanariumInput", "PlanariumScannerCommissioning", "PlanariumScannerCore", "PlanariumScannerMacTransport", "PlanariumKit", "PlanariumSimulationLink"], path: "Sources/PlanariumSimulationControl"),
        .testTarget(
            name: "PlanariumSimulationControlTests",
            dependencies: ["PlanariumInput", "PlanariumScannerUI", "PlanariumScannerCommissioning", "PlanariumScannerCore", "PlanariumScannerDeviceModel", "PlanariumScannerMacTransport", "PlanariumKit", "PlanariumSimulationBroadcast", "PlanariumSimulationControl", "PlanariumSimulationLink"]
        ),
        .testTarget(name: "PlanariumScannerMacTransportTests", dependencies: ["PlanariumScannerCore", "PlanariumScannerMacTransport"]),
        .testTarget(name: "PlanariumSimulationLinkTests", dependencies: ["PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumSimulationLink"]),
        .testTarget(name: "PlanariumSimulationBroadcastTests", dependencies: ["PlanariumInput", "PlanariumScannerUI", "PlanariumScannerCore", "PlanariumScannerDeviceModel", "PlanariumKit", "PlanariumSimulationBroadcast", "PlanariumSimulationControl", "PlanariumSimulationLink"]),
        .target(name: "PlanariumScannerActiveControl", dependencies: ["PlanariumScannerCore", "PlanariumScannerMacTransport"]),
        .testTarget(name: "PlanariumScannerActiveControlTests", dependencies: ["PlanariumScannerActiveControl", "PlanariumScannerCore", "PlanariumScannerMacTransport"]),
        .executableTarget(
            name: "PlanariumScannerDiagnosticCLI",
            dependencies: ["PlanariumScannerActiveControl", "PlanariumScannerCore", "PlanariumScannerMacTransport"]
        ),
        .testTarget(
            name: "PlanariumScannerDiagnosticCLITests",
            dependencies: ["PlanariumScannerActiveControl", "PlanariumScannerCore", "PlanariumScannerDiagnosticCLI", "PlanariumScannerMacTransport"]
        ),
        .target(name: "PlanariumScannerValues", dependencies: ["PlanariumScannerCore"]),
        .target(name: "PlanariumScannerControlCore", dependencies: ["PlanariumScannerValues", "PlanariumScannerCore"]),
        .testTarget(name: "PlanariumScannerControlCoreTests", dependencies: ["PlanariumScannerControlCore", "PlanariumScannerCore"]),
        .testTarget(name: "PlanariumScannerUITests", dependencies: ["PlanariumApplication", "PlanariumAudio", "PlanariumDomain", "PlanariumInput", "PlanariumMIDI", "PlanariumPresets", "PlanariumRuntime", "PlanariumScannerUI", "PlanariumScannerActiveControl", "PlanariumScannerCommissioning", "PlanariumScannerCommissioningControl", "PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumScannerMacTransport", "PlanariumKit", "PlanariumSimulationControl", "PlanariumSimulationLink"], path: "Tests/PlanariumScannerUITests"),
        .testTarget(name: "PlanariumPresetValuesTests", dependencies: ["LegacyPresetTestSupport", "PlanariumDomain", "PlanariumPresets"], path: "Tests/PlanariumPresetValuesTests"),
        .testTarget(name: "PlanariumPitchDomainTests", dependencies: ["PlanariumDomain"], path: "Tests/PlanariumPitchDomainTests"),
        .testTarget(name: "PlanariumMIDIContractTests", dependencies: ["PlanariumDomain", "PlanariumMIDI", "PlanariumRuntime"], path: "Tests/PlanariumMIDIContractTests"),
        .testTarget(name: "PlanariumApplicationTests", dependencies: ["PlanariumApplication", "PlanariumControllerInput", "PlanariumAudio", "PlanariumDomain", "PlanariumInput", "PlanariumMIDI", "PlanariumRuntime", "PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumScannerMacTransport", "PlanariumKit", "PlanariumPresets"]),
        // One-time move of the user's data from the pre-Planarium names (Foundation only).
        .target(name: "PlanariumDataMigration"),
        .testTarget(name: "PlanariumDataMigrationTests", dependencies: ["PlanariumDataMigration"]),
        // Scanner-free music and output values (no device, transport or geometry).
        .target(name: "PlanariumMusicCore"),
        .target(name: "PlanariumDomain", dependencies: ["PlanariumScannerValues", "PlanariumControllerCore", "PlanariumMusicCore", "PlanariumScannerCore"]),
        // Game controllers as playing sources: elements, assignments, their own note ledger.
        .target(name: "PlanariumControllerCore", dependencies: ["PlanariumMusicCore"]),
        // The one game controller device owner (GameController framework, RX only).
        .target(name: "PlanariumControllerInput", dependencies: ["PlanariumControllerCore", "PlanariumMusicCore"],
                linkerSettings: [.linkedFramework("GameController")]),
        .testTarget(name: "PlanariumControllerCoreTests", dependencies: ["PlanariumControllerCore", "PlanariumMusicCore"]),
        .target(name: "PlanariumHostClockDSP"),
        // Scanner-free output routing, note scheduling, clocks and arpeggios.
        .target(name: "PlanariumSoundCore", dependencies: ["PlanariumHostClockDSP", "PlanariumMusicCore"]),
        .target(name: "PlanariumRuntime", dependencies: ["PlanariumControllerCore", "PlanariumDomain", "PlanariumHostClockDSP", "PlanariumSoundCore"]),
        .target(name: "PlanariumInput", dependencies: ["PlanariumDomain", "PlanariumRuntime", "PlanariumScannerCommissioning", "PlanariumScannerCore", "PlanariumScannerMacTransport"]),
        .target(name: "PlanariumScannerUI", dependencies: ["PlanariumInput", "PlanariumScannerCommissioning", "PlanariumScannerCommissioningControl", "PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumScannerMacTransport", "PlanariumKit"]),
        .target(name: "PlanariumMIDI", dependencies: ["PlanariumMusicCore", "PlanariumSoundCore"]),
        .target(name: "PlanariumApplication", dependencies: ["PlanariumAudio", "PlanariumControllerInput", "PlanariumDomain", "PlanariumInput", "PlanariumMIDI", "PlanariumRuntime", "PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumScannerMacTransport", "PlanariumKit", "PlanariumPresets"]),
        .target(name: "PlanariumFadeDSP"),
        .target(name: "PlanariumObjCCatch"),
        .target(name: "PlanariumAudio", dependencies: ["PlanariumFadeDSP", "PlanariumHostClockDSP", "PlanariumMusicCore", "PlanariumObjCCatch", "PlanariumSoundCore"]),
        .testTarget(name: "PlanariumAudioTests", dependencies: ["PlanariumAudio", "PlanariumDomain", "PlanariumFadeDSP", "PlanariumRuntime", "PlanariumMIDI"]),
        .testTarget(name: "PlanariumRuntimeTests", dependencies: ["PlanariumDomain", "PlanariumRuntime", "PlanariumScannerControlCore"]),
        .testTarget(name: "PlanariumDomainTests", dependencies: ["PlanariumDomain", "PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumKit", "PlanariumSimulationLink"]),
        .target(name: "PlanariumKit", dependencies: ["PlanariumDomain", "PlanariumInput", "PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumScannerMacTransport"]),

        .testTarget(
            name: "PlanariumKitTests",
            dependencies: ["LegacyPresetTestSupport", "PlanariumApplication", "PlanariumDomain", "PlanariumInput", "PlanariumMIDI", "PlanariumPresets", "PlanariumRuntime", "PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumScannerMacTransport", "PlanariumKit", "PlanariumSimulationLink"]
        ),
        .target(name: "PlanariumPolarBenchmark", dependencies: ["PlanariumDomain", "PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumKit"]),
        .testTarget(name: "PlanariumPolarBenchmarkTests", dependencies: ["PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumKit", "PlanariumPolarBenchmark"]),
        .executableTarget(
            name: "PlanariumPolarBenchmarkCLI",
            dependencies: ["PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumKit", "PlanariumPolarBenchmark"]
        ),

        .executableTarget(name: "Planarium", dependencies: ["PlanariumApplication", "PlanariumAudio", "PlanariumControllerInput", "PlanariumDomain", "PlanariumInput", "PlanariumMIDI", "PlanariumPatchAssistant", "PlanariumPresets", "PlanariumRuntime", "PlanariumScannerUI", "PlanariumScannerCommissioning", "PlanariumScannerCommissioningControl", "PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumScannerMacTransport", "PlanariumKit", "PlanariumScannerSetupControl", "PlanariumSimulationControl", "PlanariumSimulationLink", "PlanariumDataMigration"]),
        // Kleiner, eigenständiger Diagnosehelfer für den belegten
        // 9600→38400→MMK-Ablauf. Er besitzt keine Audio-, MIDI-,
        // Zonen- oder Performance-Abhängigkeit und sendet nie ohne
        // ausdrückliche Bedienhandlung.
        .executableTarget(
            name: "PlanariumScannerSetup",
            dependencies: ["PlanariumScannerActiveControl", "PlanariumScannerCommissioning", "PlanariumScannerCore", "PlanariumScannerMacTransport", "PlanariumScannerSetupControl", "PlanariumDataMigration"],
            path: "Sources/PlanariumScannerSetup",
            exclude: [
                "SetupConsoleModel.swift", "HexTelegramInput.swift",
                "SafeScannerSetupWorkflow.swift",
                "HeadlessBaudSetup.swift"
            ],
            sources: ["PlanariumScannerSetupApp.swift"]
        ),
        .testTarget(
            name: "PlanariumAppTests",
            dependencies: ["PlanariumApplication", "PlanariumAudio", "PlanariumControllerCore", "PlanariumDomain", "PlanariumInput", "PlanariumMIDI", "PlanariumPatchAssistant", "PlanariumPresets", "PlanariumRuntime", "PlanariumScannerUI", "PlanariumScannerCommissioning", "PlanariumScannerCommissioningControl", "PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumScannerMacTransport", "Planarium", "PlanariumKit", "PlanariumScannerSetupControl", "PlanariumSimulationControl", "PlanariumSimulationLink"],
            exclude: ["Fixtures"]
        ),
        .target(
            name: "PlanariumScannerSetupControl",
            dependencies: ["PlanariumScannerActiveControl", "PlanariumScannerCommissioning", "PlanariumScannerCore", "PlanariumScannerMacTransport"],
            path: "Sources/PlanariumScannerSetup",
            exclude: ["PlanariumScannerSetupApp.swift"],
            sources: [
                "SetupConsoleModel.swift", "HexTelegramInput.swift",
                "SafeScannerSetupWorkflow.swift",
                "HeadlessBaudSetup.swift"
            ]
        ),
        .testTarget(
            name: "PlanariumScannerSetupTests",
            dependencies: ["PlanariumScannerActiveControl", "PlanariumScannerCommissioning", "PlanariumScannerCore", "PlanariumScannerMacTransport", "PlanariumScannerSetupControl"]
        ),
        // SICK-037: versioniertes Presetformat, Auflösung in geprüfte
        // Domänenwerte, atomare Ablage und das Bedienmodell, das erst
        // löst, dann setzt und nie startet.
        .target(
            name: "PlanariumPresets",
            dependencies: ["PlanariumDomain", "PlanariumScannerControlCore"],
            resources: [.copy("Resources")]
        ),
        // Point 7: the patch assistant core — prompt, strict answer reading, checked proposal.
        // Foundation only; no network, key store, UI or audio here.
        .target(
            name: "PlanariumPatchAssistant",
            dependencies: ["PlanariumPresets"],
            resources: [.copy("Resources")]
        ),
        .testTarget(
            name: "PlanariumPatchAssistantTests",
            dependencies: ["PlanariumPatchAssistant", "PlanariumPresets", "PlanariumDomain"]
        ),
        .testTarget(
            name: "PlanariumPresetsTests",
            dependencies: ["LegacyPresetTestSupport", "PlanariumApplication", "PlanariumAudio", "PlanariumDomain", "PlanariumInput", "PlanariumMIDI", "PlanariumPresets", "PlanariumRuntime", "PlanariumScannerUI", "PlanariumScannerControlCore", "PlanariumScannerCore", "PlanariumScannerMacTransport", "PlanariumKit"],
            resources: [.copy("Fixtures")]
        ),

        // SICK-036b: der einzige Ort, der CoreMIDI importiert.

        // SICK-033b: das Bedienmodell des Audio-Unit-Racks. Es kennt
        // Katalog und Dienst, aber weder SwiftUI noch Scanner, Steuerweg
        // oder Lebenszyklus der Ausgabe -- Auswahl lädt nichts, Laden
        // nur auf ausdrücklichen Klick, Bypass ohne Graphmutation.

        // Schritt 1 der SICK-030-Folge: die prüfbaren Fachverträge des
        // Scanner-Commissionings. **Frameworkfrei** -- kein Foundation,
        // kein SwiftUI, kein AVFoundation, kein CoreMIDI, kein
        // `PlanariumKit`, kein Audio. **Keine I/O-Schleife und kein
        // Portzugriff**; die entstehen erst in SICK-031.
        .target(
            name: "PlanariumScannerCommissioning",
            dependencies: ["PlanariumScannerValues", "PlanariumScannerActiveControl", "PlanariumScannerCore", "PlanariumScannerMacTransport"]
        ),
        .testTarget(
            name: "PlanariumScannerCommissioningTests",
            dependencies: ["PlanariumInput", "PlanariumScannerActiveControl", "PlanariumScannerCommissioning", "PlanariumScannerCore", "PlanariumScannerMacTransport"]
        ),

        // SICK-032a: der sichtbare Commissioning-Bedienpfad (Auflage E3).
        // Er liegt bewusst **nicht** in dem früheren Performance-Session-Modul --
        // dort ist `PlanariumScannerActiveControl` verboten, das zum Bau des
        // realen Transports aber gebraucht wird -- und **nicht** im
        // App-Ziel, das kein Testziel hat. Kein SwiftUI: die Ansicht
        // komponiert nur.
        .target(
            name: "PlanariumScannerCommissioningControl",
            dependencies: ["PlanariumInput", "PlanariumScannerActiveControl", "PlanariumScannerCommissioning", "PlanariumScannerCore", "PlanariumScannerMacTransport"]
        ),
        .testTarget(
            name: "PlanariumScannerCommissioningControlTests",
            dependencies: ["PlanariumInput", "PlanariumPresets", "PlanariumScannerUI", "PlanariumScannerActiveControl", "PlanariumScannerCommissioning", "PlanariumScannerCommissioningControl", "PlanariumScannerCore", "PlanariumScannerMacTransport", "PlanariumKit"]
        )
    ],
    cxxLanguageStandard: .cxx17
)
