// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

let package = Package(
    name: "AxisIPTool",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AxisCore", targets: ["AxisCore"]),
        .executable(name: "AxisIPTool", targets: ["AxisIPTool"]),
        .executable(name: "axisctl", targets: ["axisctl"]),
    ],
    targets: [
        // Device logic without UI: discovery, VAPIX, registry, batch configuration
        .target(name: "AxisCore"),
        // SwiftUI app; the Makefile packages it as “Axis IP Tool.app”
        .executableTarget(name: "AxisIPTool", dependencies: ["AxisCore"]),
        // Command line
        .executableTarget(name: "axisctl", dependencies: ["AxisCore"]),
        // Fixtures/fake-camera.p12: self-signed test certificate (password “test”)
        .testTarget(name: "AxisCoreTests", dependencies: ["AxisCore"], resources: [.copy("Fixtures")]),
    ]
)
