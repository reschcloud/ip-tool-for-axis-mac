// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

let package = Package(
    name: "AxisIPTool",
    defaultLocalization: "de",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AxisCore", targets: ["AxisCore"]),
        .executable(name: "AxisIPTool", targets: ["AxisIPTool"]),
        .executable(name: "axisctl", targets: ["axisctl"]),
    ],
    targets: [
        // Geräte-Logik ohne UI: Suche, VAPIX, Registry, Mehrfachkonfiguration
        .target(name: "AxisCore"),
        // SwiftUI-App; das Makefile packt sie zu „Axis IP Tool.app“
        .executableTarget(name: "AxisIPTool", dependencies: ["AxisCore"]),
        // Kommandozeile
        .executableTarget(name: "axisctl", dependencies: ["AxisCore"]),
        // Fixtures/fake-camera.p12: selbst signiertes Testzertifikat (Passwort „test“)
        .testTarget(name: "AxisCoreTests", dependencies: ["AxisCore"], resources: [.copy("Fixtures")]),
    ]
)
