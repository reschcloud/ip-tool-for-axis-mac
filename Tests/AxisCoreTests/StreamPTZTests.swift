// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2
// Ported from Linux internal/axis/ptz_test.go and stream tests

import Foundation
import Testing
@testable import AxisCore

@Suite struct StreamPTZTests {
    private let jpeg1 = Data([0xFF, 0xD8, 1, 2, 0xFF, 0xD9])
    private let jpeg2 = Data([0xFF, 0xD8, 3, 0xFF, 0xD9])

    @Test func parserWithLength() throws {
        var p = try #require(MJPEGParser(contentType: "multipart/x-mixed-replace; boundary=--myboundary"))
        let body = Data("--myboundary\r\nContent-Type: image/jpeg\r\nContent-Length: 6\r\n\r\n".utf8) + jpeg1
            + Data("\r\n--myboundary\r\nContent-Length: 5\r\n\r\n".utf8) + jpeg2
        // byte by byte: frames come as soon as they are complete
        var frames: [Data] = []
        for b in body { frames += try p.feed(Data([b])) }
        #expect(frames == [jpeg1, jpeg2])
    }

    @Test func parserWithoutLength() throws {
        var p = try #require(MJPEGParser(contentType: "multipart/x-mixed-replace;boundary=\"b\""))
        let body = Data("--b\r\nContent-Type: image/jpeg\r\n\r\n".utf8) + jpeg1 + Data("\r\n--b\r\n\r\n".utf8) + jpeg2
            + Data("\r\n--b\r\n".utf8)
        #expect(try p.feed(body) == [jpeg1, jpeg2])
        #expect(MJPEGParser(contentType: "image/jpeg") == nil)
    }

    @Test func parsers() {
        #expect(parsePresets("presetposno2=Door\npresetposno1=Home\nother=1") == [PTZPreset(no: 1, name: "Home"), PTZPreset(no: 2, name: "Door")])
        #expect(parsePosition("pan=1.5\nzoom=1200.0\nfocus=30") == PTZPosition(zoom: 1200, focus: 30))
        let (st, has) = parseOpticsSetup(#"<?xml?><opticsSetupState focusPosition="0.28" zoomPosition="0.5" focusOperationInProgress="1"/>"#)
        #expect(st == OpticsState(focus: 0.28, focusMoving: true, zoomPos: 0.5) && has == ["focusPosition", "zoomPosition", "focusOperationInProgress"])
        #expect(parseOpticsSetup("<other/>").0 == nil)
        #expect(stepType(.small, true, legacy: true) == "+minstep" && stepType(.big, false, legacy: false) == "-bigStep")
        var caps = parsePTZSupport(["PTZ.Support.S1.ContinuousPan": "true", "PTZ.Support.S1.AreaZoom": "true"])
        #expect(caps.panTilt && caps.areaZoom && !caps.anyZoom)
        caps = PTZCaps()
        #expect(!caps.any)
    }

    @Test func streamFromCamera() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with { $0.users["root"] = "geheim123" }
        let c = VapixClient(host: "127.0.0.1", port: cam.port, user: "root", password: "geheim123", httpsPort: 1)
        var frames: [Data] = []
        do {
            // 1280 is rejected (400) → device default
            for try await f in try await c.stream(StreamOptions(width: 1280, fps: 15)) { frames.append(f) }
        } catch {} // the fake stream ends after two frames
        #expect(frames.count == 2 && frames.allSatisfy { $0.first == 0xFF })
    }

    @Test func ptzCapabilities() async throws {
        let cam = try await FakeCamera.start()
        defer { cam.stop() }
        cam.with {
            $0.users["root"] = "geheim123"
            $0.params["Properties.PTZ.PTZ"] = "yes"
            for k in ["ContinuousPan", "ContinuousZoom", "ServerPreset", "AreaZoom"] { $0.params["PTZ.Support.S1." + k] = "true" }
        }
        let c = VapixClient(host: "127.0.0.1", port: cam.port, user: "root", password: "geheim123", httpsPort: 1)
        let l = try await c.lensControls()
        #expect(l.ptz.panTilt && l.ptz.zoom && l.presets.map(\.name) == ["Home", "Door"] && l.optics == nil)
        try await c.ptzMove(panTilt: (150, -20))
        try await c.ptzStop(l.ptz)
        let calls = cam.with { $0.calls.filter { $0.hasPrefix("ptz ") } }
        #expect(calls.contains("ptz continuouspantiltmove=100,-20"))
        #expect(calls.contains("ptz continuouspantiltmove=0,0&continuouszoommove=0"))
    }
}
