// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AxisCore
import Foundation

// `ptz`: shows PTZ/lens capabilities (raw parameters for bug reports) and tests zoom,
// autofocus and calibration. Reference: Linux cmd/ip-tool-for-axis-cli/main.go (cmdPTZ)

func cmdPTZ(_ args: [String]) async throws {
    let a = try Arguments(args, valueFlags: ["u", "zoom", "step"], boolFlags: ["af", "calibrate"])
    let (host, port) = try parseHostPort(try a.single())
    currentHost = host
    guard let step = Int(a["step"] ?? "500"), (1...9999).contains(step) else {
        throw UsageError(tr("-step: 1…9999"))
    }
    let zoom = a["zoom"] ?? ""
    guard ["", "in", "out"].contains(zoom) else { throw UsageError(tr("-zoom: in or out")) }
    let c = try await login(host: host, port: port, user: a["u"] ?? "root")
    print(await c.ptzDiagnostics(), terminator: "")
    let l = try await c.lensControls()
    print("== detected\nPTZ:    \(l.ptz)")
    if let o = l.optics { print("Optics: \(o)") }
    guard !zoom.isEmpty || a.bool("af") || a.bool("calibrate") else { return }
    if (a.bool("af") || a.bool("calibrate")) && l.optics == nil {
        throw VapixError.failed(tr("No motorized lens found"))
    }
    func wait(_ what: String) async throws {
        guard let o = l.optics else { return }
        try await Task.sleep(for: .seconds(1))
        for _ in 0..<120 {
            let st = try await c.opticsState(o)
            if !st.moving {
                print("== after \(what): \(st)")
                return
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw VapixError.failed(tr(format: "%@: lens still moving after 2 minutes", what))
    }
    if a.bool("calibrate"), let o = l.optics {
        print(tr("Calibrating …"))
        try await c.calibrate(o)
        try await wait("calibration")
    }
    if a.bool("af"), let o = l.optics {
        print(tr("Autofocus …"))
        try await c.autofocus(o)
        try await wait("autofocus")
    }
    guard !zoom.isEmpty else { return }
    if let o = l.optics, o.zoom {
        try await c.stepZoom(o, .big, positive: zoom == "in")
        try await wait("zoom " + zoom)
    } else {
        try await c.ptzStepZoom(l.ptz, step: step, in: zoom == "in")
        try await Task.sleep(for: .seconds(2))
        print("== after zoom \(zoom): \((try? await c.ptzPosition()).map { "\($0)" } ?? "?")")
    }
}
