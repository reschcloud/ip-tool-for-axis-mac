// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

// PTZ (ptz.cgi) and motorized lenses (opticscontrol.cgi, older firmware opticssetup.cgi).
// Reference: Linux internal/axis/ptz.go

/// What ptz.cgi offers for video channel 1 (PTZ.Support.S1.*). Fixed cameras with a
/// motorized lens may report only zoom/focus here.
public struct PTZCaps: Sendable, Equatable {
    public var panTilt = false, zoom = false, relZoom = false, absZoom = false
    public var focus = false, relFocus = false, absFocus = false, autoFocus = false
    public var areaZoom = false, presets = false

    public init() {}

    public var any: Bool { panTilt || anyZoom || anyFocus || autoFocus || areaZoom || presets }
    public var anyZoom: Bool { zoom || relZoom || absZoom }
    public var anyFocus: Bool { focus || relFocus || absFocus }
}

public struct PTZPreset: Sendable, Equatable, Hashable {
    public var no: Int
    public var name: String
}

/// Reply of query=position (only the fields the device reports are set).
public struct PTZPosition: Sendable, Equatable {
    public var zoom: Int?
    public var focus: Int?
}

/// A motorized lens of a fixed camera.
public struct Optics: Sendable, Equatable {
    public var id: String
    /// opticssetup.cgi instead of opticscontrol.cgi
    public var legacy = false
    public var zoom = false, focus = false, autoFocus = false
    public var calibrateZoom = false, calibrateFocus = false
    /// opticscontrol.cgi only; legacy: zoom is a position 0…1
    public var maxMagnification = 0.0

    public var canCalibrate: Bool { calibrateZoom || calibrateFocus }
}

/// Current lens position.
public struct OpticsState: Sendable, Equatable {
    /// 0 (near) … 1 (far)
    public var focus = 0.0
    public var focusMoving = false
    /// opticscontrol.cgi: 1 … maxMagnification, 0 = no zoom
    public var magnification = 0.0
    /// opticssetup.cgi: 0 (wide) … 1 (tele)
    public var zoomPos = 0.0
    public var zoomMoving = false

    public init(focus: Double = 0, focusMoving: Bool = false, magnification: Double = 0, zoomPos: Double = 0,
                zoomMoving: Bool = false) {
        self.focus = focus; self.focusMoving = focusMoving; self.magnification = magnification
        self.zoomPos = zoomPos; self.zoomMoving = zoomMoving
    }

    public var moving: Bool { focusMoving || zoomMoving }
}

/// Relative step size.
public enum OpticsStep: String, Sendable { case small = "smallStep", big = "bigStep" }

/// Everything the live view can control on a device.
public struct LensControls: Sendable, Equatable {
    public var ptz = PTZCaps()
    public var presets: [PTZPreset] = []
    /// First motorized lens, nil = none
    public var optics: Optics?

    public init() {}
    public var any: Bool { ptz.any || optics != nil }
}

extension VapixClient {
    // MARK: - PTZ

    /// PTZ support of channel 1. Devices without PTZ return empty caps.
    public func ptzCapabilities() async throws -> PTZCaps {
        guard try await params("Properties.PTZ")["Properties.PTZ.PTZ"] == "yes" else { return PTZCaps() }
        let caps = parsePTZSupport(try await params("PTZ.Support"))
        if caps.any {
            // Fixed cameras report digital PTZ (view areas) here, but channel 1 is the overview
            // where ptz.cgi refuses everything. Only offer PTZ if the channel reports a position.
            do {
                let data = try await ptz([("query", "position")])
                if parsePosition(data).zoom == nil && !data.contains("pan=") { return PTZCaps() }
            } catch let e as VapixError where e.isAuth {
                throw e
            } catch {
                return PTZCaps()
            }
        }
        return caps
    }

    /// Sends a ptz.cgi command for channel 1. Commas stay unescaped – some firmware doesn't
    /// decode %2C in values like “10,-20”.
    func ptz(_ q: [(String, String)]) async throws -> String {
        let query = formEncode(q + [("camera", "1")]).replacing("%2C", with: ",")
        let s = text(try await request("GET", "/axis-cgi/com/ptz.cgi?" + query, auth: true).data)
        if s.lowercased().hasPrefix("error") { throw VapixError.failed(s) }
        return s
    }

    /// Starts (or with 0 values stops) continuous movements; speeds -100…100 (pan right,
    /// tilt up, zoom in, focus far are positive). Only the non-nil values are sent.
    public func ptzMove(panTilt: (Int, Int)? = nil, zoom: Int? = nil, focus: Int? = nil) async throws {
        func c(_ v: Int) -> Int { max(-100, min(100, v)) }
        var q: [(String, String)] = []
        if let pt = panTilt { q.append(("continuouspantiltmove", "\(c(pt.0)),\(c(pt.1))")) }
        if let zoom { q.append(("continuouszoommove", String(c(zoom)))) }
        if let focus { q.append(("continuousfocusmove", String(c(focus)))) }
        if !q.isEmpty { _ = try await ptz(q) }
    }

    /// Stops all continuous movements.
    public func ptzStop(_ caps: PTZCaps) async throws {
        try await ptzMove(panTilt: caps.panTilt ? (0, 0) : nil, zoom: caps.zoom ? 0 : nil, focus: caps.focus ? 0 : nil)
    }

    public func ptzHome() async throws { _ = try await ptz([("move", "home")]) }

    /// Centers the image on (x, y) of an image of size w×h and zooms by zoom/100.
    public func ptzAreaZoom(x: Int, y: Int, width: Int, height: Int, zoom: Int) async throws {
        _ = try await ptz([("areazoom", "\(x),\(y),\(zoom)"), ("imagewidth", String(width)), ("imageheight", String(height))])
    }

    public func ptzPosition() async throws -> PTZPosition { parsePosition(try await ptz([("query", "position")])) }

    /// Zooms one step in or out with whatever the device supports. step is 1…9999.
    public func ptzStepZoom(_ caps: PTZCaps, step: Int, in zoomIn: Bool) async throws {
        let s = zoomIn ? step : -step
        if caps.relZoom {
            _ = try await ptz([("rzoom", String(max(-9999, min(9999, s))))])
        } else if caps.absZoom {
            guard let z = try await ptzPosition().zoom else { throw VapixError.failed(tr("The device reports no zoom position")) }
            _ = try await ptz([("zoom", String(max(1, min(9999, z + s))))])
        } else {
            throw VapixError.notSupported
        }
    }

    /// Moves the focus one step far (positive) or near.
    public func ptzStepFocus(_ caps: PTZCaps, step: Int, far: Bool) async throws {
        let s = far ? step : -step
        if caps.relFocus {
            _ = try await ptz([("rfocus", String(max(-9999, min(9999, s))))])
        } else if caps.absFocus {
            guard let f = try await ptzPosition().focus else { throw VapixError.failed(tr("The device reports no focus position")) }
            _ = try await ptz([("focus", String(max(1, min(9999, f + s))))])
        } else {
            throw VapixError.notSupported
        }
    }

    public func ptzAutoFocus(_ on: Bool) async throws { _ = try await ptz([("autofocus", on ? "on" : "off")]) }

    public func ptzPresets() async throws -> [PTZPreset] { parsePresets(try await ptz([("query", "presetposcam")])) }

    public func ptzGotoPreset(_ no: Int) async throws { _ = try await ptz([("gotoserverpresetno", String(no))]) }

    /// Raw PTZ/optics parameters for bug reports (CLI `ptz`).
    public func ptzDiagnostics() async -> String {
        var out = ""
        for g in ["Properties.PTZ", "PTZ.Support", "PTZ.Various", "Properties.API", "Properties.Image", "ImageSource.I0"] {
            out += "== param.cgi group=\(g)\n"
            do {
                let p = try await params(g)
                for k in p.keys.sorted() { out += "\(k)=\(p[k]!)\n" }
            } catch {
                out += "error: \(error.localizedDescription)\n"
            }
        }
        for (title, q) in [("query=position", [("query", "position")]), ("info=1", [("info", "1")])] {
            out += "== ptz.cgi \(title)\n"
            do { out += try await ptz(q) + "\n" } catch { out += "error: \(error.localizedDescription)\n" }
        }
        out += "== opticssetup.cgi?monitor=poll\n"
        do { out += String(try await opticsSetup("monitor=poll").prefix(600)) + "\n" } catch { out += "error: \(error.localizedDescription)\n" }
        out += "== opticscontrol.cgi getCapabilities\n"
        do { out += "\(try await opticsCapabilities())\n" } catch { out += "error: \(error.localizedDescription)\n" }
        return out
    }

    // MARK: - Optics

    @discardableResult
    private func optics<T: Decodable>(_ method: String, _ params: [String: Any]? = nil, as: T.Type = Empty.self) async throws -> T? {
        do {
            return try await jsonCall("opticscontrol.cgi", method, params: params, auth: true, version: "1", as: T.self)
        } catch let VapixError.api(m, msg, 2105) {
            // known firmware behavior: admin methods fail while anonymous viewing is allowed
            throw VapixError.failed(tr(format: "%@: %@ – disable “Allow anonymous viewers” on the device", m, msg))
        }
    }

    private func opticsParams(_ id: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        ["optics": [extra.merging(["opticsId": id]) { a, _ in a }]]
    }

    /// Sends an opticssetup.cgi command. The device expects a literal “+” in “+minstep”.
    func opticsSetup(_ query: String) async throws -> String {
        let s: String
        do {
            s = text(try await request("GET", "/axis-cgi/opticssetup.cgi?" + query, auth: true).data)
        } catch VapixError.http(503, _) {
            throw VapixError.failed(tr("Lens busy or camera temperature out of range – try again later"))
        } catch VapixError.http(400, _) {
            throw VapixError.failed(tr(format: "opticssetup.cgi: %@ rejected", query))
        }
        if s.lowercased().contains("error") { throw VapixError.failed("opticssetup.cgi: " + s) }
        return s
    }

    /// The controllable lenses. Devices without the API throw `notSupported`, devices without
    /// motorized lens return an empty list.
    public func opticsCapabilities() async throws -> [Optics] {
        struct D: Decodable {
            struct O: Decodable { var opticsId: String?; var capabilities: [String]?; var maxMagnification: Double? }
            var optics: [O]?
        }
        let d: D?
        do {
            d = try await optics("getCapabilities", as: D.self)
        } catch VapixError.notSupported {
            // older firmware: opticssetup.cgi
            do {
                let (_, has) = parseOpticsSetup(try await opticsSetup("monitor=poll"))
                guard let has, has.contains("focusPosition") else { throw VapixError.notSupported }
                return [Optics(id: "opticssetup", legacy: true, zoom: has.contains("zoomPosition"), focus: true,
                               autoFocus: true, calibrateZoom: has.contains("zoomPosition"), calibrateFocus: true)]
            } catch let e as VapixError where e.isAuth {
                throw e
            } catch {
                throw VapixError.notSupported
            }
        }
        var out: [Optics] = []
        for o in d?.optics ?? [] {
            var x = Optics(id: o.opticsId ?? "", maxMagnification: o.maxMagnification ?? 0)
            for c in o.capabilities ?? [] {
                switch c {
                case "zoom": x.zoom = true
                case "focus": x.focus = true; x.autoFocus = true
                case "calibrateZoom": x.calibrateZoom = true
                case "calibrateFocus": x.calibrateFocus = true
                default: break
                }
            }
            if x.zoom && x.maxMagnification < 1 { x.maxMagnification = 1 }
            if x.zoom || x.focus || x.canCalibrate { out.append(x) }
        }
        return out
    }

    /// The current lens position.
    public func opticsState(_ o: Optics) async throws -> OpticsState {
        if o.legacy {
            guard let st = parseOpticsSetup(try await opticsSetup("monitor=poll")).0 else {
                throw VapixError.invalidResponse("opticssetup.cgi")
            }
            return st
        }
        struct D: Decodable {
            struct O: Decodable {
                var opticsId: String?; var focusPosition: Double?; var focusMoving: Bool?
                var magnification: Double?; var zoomMoving: Bool?
            }
            var optics: [O]?
        }
        guard let x = try await optics("getOptics", as: D.self)?.optics?.first(where: { $0.opticsId == o.id }) else {
            throw VapixError.failed(tr(format: "Optics “%@” not found", o.id))
        }
        return OpticsState(focus: x.focusPosition ?? 0, focusMoving: x.focusMoving ?? false,
                           magnification: x.magnification ?? 0, zoomMoving: x.zoomMoving ?? false)
    }

    /// Zooms to the magnification (1 … max) or, legacy, the position 0 (wide) … 1 (tele).
    public func setZoom(_ o: Optics, _ v: Double) async throws {
        if o.legacy { _ = try await opticsSetup("azoom=" + fmtPos(v)); return }
        try await optics("setMagnification", opticsParams(o.id, ["magnification": max(1, v)]))
    }

    /// Moves the focus to a position 0 (near) … 1 (far).
    public func setFocus(_ o: Optics, _ pos: Double) async throws {
        if o.legacy { _ = try await opticsSetup("afocus=" + fmtPos(pos)); return }
        try await optics("setFocus", opticsParams(o.id, ["position": max(0, min(1, pos))]))
    }

    public func stepZoom(_ o: Optics, _ step: OpticsStep, positive: Bool) async throws {
        if o.legacy { _ = try await opticsSetup("rzoom=" + stepType(step, positive, legacy: true)); return }
        try await optics("setRelativeMagnification", opticsParams(o.id, ["type": stepType(step, positive, legacy: false)]))
    }

    public func stepFocus(_ o: Optics, _ step: OpticsStep, positive: Bool) async throws {
        if o.legacy { _ = try await opticsSetup("rfocus=" + stepType(step, positive, legacy: true)); return }
        try await optics("setRelativeFocus", opticsParams(o.id, ["type": stepType(step, positive, legacy: false)]))
    }

    /// Starts the autofocus; the lens reports focusMoving until it is done.
    public func autofocus(_ o: Optics) async throws {
        // nonblocking: otherwise the reply only comes when the lens is done
        if o.legacy { _ = try await opticsSetup("autofocus=perform&nonblocking=yes"); return }
        try await optics("performAutofocus", opticsParams(o.id))
    }

    /// Recalibrates the reference positions of the zoom and/or focus motor (~50 s).
    public func calibrate(_ o: Optics) async throws {
        guard o.canCalibrate else { throw VapixError.notSupported }
        if o.legacy {
            let parts = (o.calibrateFocus ? ["focus"] : []) + (o.calibrateZoom ? ["zoom"] : [])
            _ = try await opticsSetup("calibrate=" + parts.joined(separator: ",") + "&nonblocking=yes")
            return
        }
        try await optics("calibrate", opticsParams(o.id, ["zoom": o.calibrateZoom, "focus": o.calibrateFocus]))
    }

    /// PTZ and lens support. Missing APIs are not an error; only authentication errors are thrown.
    public func lensControls() async throws -> LensControls {
        var l = LensControls()
        do { l.ptz = try await ptzCapabilities() } catch let e as VapixError where e.isAuth { throw e } catch {}
        if l.ptz.presets { l.presets = (try? await ptzPresets()) ?? [] }
        do { l.optics = try await opticsCapabilities().first } catch let e as VapixError where e.isAuth { throw e } catch {}
        return l
    }

    func resetChallenge() { challenge = nil }
}

func parsePTZSupport(_ p: [String: String]) -> PTZCaps {
    func s(_ k: String) -> Bool { p["PTZ.Support.S1." + k] == "true" }
    var c = PTZCaps()
    c.panTilt = s("ContinuousPan") || s("ContinuousTilt")
    c.zoom = s("ContinuousZoom"); c.relZoom = s("RelativeZoom"); c.absZoom = s("AbsoluteZoom")
    c.focus = s("ContinuousFocus"); c.relFocus = s("RelativeFocus"); c.absFocus = s("AbsoluteFocus")
    c.autoFocus = s("AutoFocus"); c.areaZoom = s("AreaZoom"); c.presets = s("ServerPreset")
    return c
}

func parsePosition(_ s: String) -> PTZPosition {
    var p = PTZPosition()
    for line in s.split(whereSeparator: \.isNewline) {
        let kv = line.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
        guard kv.count == 2, let f = Double(kv[1]) else { continue }
        if kv[0] == "zoom" { p.zoom = Int(f) } else if kv[0] == "focus" { p.focus = Int(f) }
    }
    return p
}

/// Lines like “presetposno1=Home”, sorted by number.
func parsePresets(_ s: String) -> [PTZPreset] {
    s.split(whereSeparator: \.isNewline).compactMap { line -> PTZPreset? in
        let kv = line.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
        guard kv.count == 2, kv[0].hasPrefix("presetposno"), let n = Int(kv[0].dropFirst(11)) else { return nil }
        return PTZPreset(no: n, name: String(kv[1]))
    }.sorted { $0.no < $1.no }
}

/// `<opticsSetupState focusPosition="0.28" zoomPosition="0" …/>` → state and the attributes present.
func parseOpticsSetup(_ xml: String) -> (OpticsState?, Set<String>?) {
    guard let r = xml.range(of: "<opticsSetupState") else { return (nil, nil) }
    var tag = xml[r.lowerBound...]
    if let e = tag.firstIndex(of: ">") { tag = tag[..<e] }
    var st = OpticsState()
    var has = Set<String>()
    for m in tag.matches(of: /(\w+)="([^"]*)"/) {
        guard let f = Double(m.output.2) else { continue }
        has.insert(String(m.output.1))
        switch m.output.1 {
        case "focusPosition": st.focus = f
        case "zoomPosition": st.zoomPos = f
        case "focusOperationInProgress": st.focusMoving = f != 0
        case "zoomOperationInProgress": st.zoomMoving = f != 0
        default: break
        }
    }
    return (st, has)
}

func fmtPos(_ v: Double) -> String { String(format: "%.4f", max(0, min(1, v))) }

func stepType(_ step: OpticsStep, _ positive: Bool, legacy: Bool) -> String {
    let s = legacy ? (step == .small ? "minstep" : "bigstep") : step.rawValue
    return (positive ? "+" : "-") + s
}
