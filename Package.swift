// swift-tools-version: 6.0
// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import PackageDescription

let package = Package(
    name: "IPToolForAxis",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AxisCore", targets: ["AxisCore"]),
        .executable(name: "IPToolForAxis", targets: ["IPToolForAxis"]),
        // The product name is the binary name
        .executable(name: "ip-tool-for-axis-cli", targets: ["IPToolForAxisCLI"]),
    ],
    targets: [
        // Device logic without UI: discovery, VAPIX, registry, batch configuration
        .target(name: "AxisCore"),
        // SwiftUI app; the Makefile packages it as “IP Tool for AXIS.app”
        .executableTarget(name: "IPToolForAxis", dependencies: ["AxisCore"]),
        // Command line
        .executableTarget(name: "IPToolForAxisCLI", dependencies: ["AxisCore"]),
        // Fixtures/fake-camera.p12: self-signed test certificate (password “test”)
        .testTarget(name: "AxisCoreTests", dependencies: ["AxisCore"], resources: [.copy("Fixtures")]),
    ]
)
