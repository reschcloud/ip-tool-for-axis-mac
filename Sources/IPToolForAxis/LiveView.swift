// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import AxisCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

// Live view: MJPEG stream (snapshot polling as fallback) with a sidebar for PTZ, zoom/focus
// and lens calibration – depending on what the device supports.
// Reference: Linux cmd/ip-tool-for-axis/liveview.go

private let previewWidth = 1280
private let streamFPS = 15

@MainActor @Observable
final class LiveViewModel {
    let key: String
    let title: String
    private let client: VapixClient
    var image: NSImage?
    var jpeg: Data?
    var status = ""
    var family = ""
    var familyTip = ""
    var playing = true
    var lens = LensControls()
    var optics = OpticsState()
    var speed = 50.0
    var zoom = 0.0
    var focus = 0.0
    var moving = ""
    var calibrating = false
    var error: String?
    /// Login needed: the window closes and the model asks for credentials
    var needsLogin = false

    private var streamTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var worker: Task<Void, Never>?
    private let cmds: AsyncStream<@Sendable (VapixClient) async throws -> Void>
    private let cmdsCont: AsyncStream<@Sendable (VapixClient) async throws -> Void>.Continuation
    private var frames = 0
    private var fpsSince = Date()
    private var fps = 0
    private var touched = Date.distantPast
    private var snapshotMode = false

    init(key: String, title: String, client: VapixClient) {
        self.key = key
        self.title = title
        self.client = client
        (cmds, cmdsCont) = AsyncStream.makeStream(of: (@Sendable (VapixClient) async throws -> Void).self)
    }

    /// First image and capabilities, then the stream.
    func start() async {
        status = tr("Connecting …")
        do {
            let img = try await client.snapshot(width: previewWidth)
            show(img, live: false)
        } catch let e as VapixError where e.isAuth {
            needsLogin = true
            return
        } catch {
            self.error = userMessage(for: error, host: client.host)
            return
        }
        // Lens/optics info is optional: some accounts may see the image but not the PTZ API
        lens = (try? await client.lensControls()) ?? LensControls()
        let c = client
        let stream = cmds
        worker = Task { [weak self] in
            // Device commands in order, so a stop never overtakes its start
            for await cmd in stream {
                do { try await cmd(c) } catch {
                    self?.toast(userMessage(for: error, host: c.host))
                }
            }
        }
        startStream()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollOptics()
                await self?.showConnection()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        if lens.ptz.any { let caps = lens.ptz; Task { [client] in try? await client.ptzStop(caps) } }
        streamTask?.cancel()
        pollTask?.cancel()
        worker?.cancel()
        cmdsCont.finish()
    }

    func togglePlay() {
        playing.toggle()
        if playing { startStream() } else {
            streamTask?.cancel()
            status = tr("Paused")
        }
    }

    private func startStream() {
        streamTask?.cancel()
        let c = client
        streamTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let frames = try await c.stream(StreamOptions(width: previewWidth, fps: streamFPS))
                    for try await f in frames {
                        if Task.isCancelled { break }
                        self?.show(f, live: true)
                    }
                    if Task.isCancelled { return }
                    self?.status = tr("Stream ended – reconnecting …")
                } catch VapixError.notSupported {
                    // Firmware without MJPEG: poll still images
                    await self?.pollSnapshots()
                    return
                } catch let e as VapixError where e.isAuth {
                    self?.status = e.localizedDescription
                    return
                } catch {
                    if Task.isCancelled { return }
                    self?.status = tr(format: "Stream interrupted (%@) – reconnecting …", userMessage(for: error, host: c.host))
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func pollSnapshots() async {
        snapshotMode = true
        while !Task.isCancelled {
            do {
                show(try await client.snapshot(width: previewWidth), live: false)
            } catch {
                status = userMessage(for: error, host: client.host)
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func show(_ data: Data, live: Bool) {
        guard let img = NSImage(data: data) else {
            status = tr("Image not readable")
            return
        }
        image = img
        jpeg = data
        let size = img.representations.first.map { "\($0.pixelsWide) × \($0.pixelsHigh)" } ?? ""
        if live {
            frames += 1
            if Date().timeIntervalSince(fpsSince) >= 1 {
                fps = frames
                frames = 0
                fpsSince = Date()
            }
            status = tr(format: "%@ · %d fps · live", size, fps)
        } else {
            status = tr(format: "%@ · still image as of %@", size, Date().formatted(date: .omitted, time: .standard))
        }
    }

    /// The address family of the VAPIX connection (empty while a dual-stack device hasn't answered).
    private func showConnection() async {
        let host = await client.remoteHost()
        let f = addrFamily(host)
        family = f
        familyTip = f.isEmpty ? "" : tr(format: "VAPIX via %@ (%@)", host, f)
    }

    private func pollOptics() async {
        guard let o = lens.optics else { return }
        guard let st = try? await client.opticsState(o) else { return }
        optics = st
        // Don't move the sliders while the user drags them
        if Date().timeIntervalSince(touched) > 2 {
            zoom = o.legacy ? st.zoomPos * 100 : st.magnification
            focus = st.focus * 100
        }
        if calibrating && !st.moving { calibrating = false }
        moving = calibrating ? tr("Calibrating …") : st.moving ? tr("Lens moving …") : ""
    }

    private func toast(_ s: String) { status = s }

    /// Queues a device command.
    func run(_ f: @escaping @Sendable (VapixClient) async throws -> Void) { cmdsCont.yield(f) }

    var ptzStep: Int { Int(10 * speed) } // 50 % → 500

    // MARK: Controls

    func move(pan: Int, tilt: Int) {
        let s = Int(speed)
        run { try await $0.ptzMove(panTilt: (pan * s, tilt * s)) }
    }

    func stopMove() {
        let caps = lens.ptz
        run { try await $0.ptzStop(caps) }
    }

    func continuousZoom(_ dir: Int) {
        let s = dir * Int(speed)
        run { try await $0.ptzMove(zoom: s) }
    }

    func continuousFocus(_ dir: Int) {
        let s = dir * Int(speed)
        run { try await $0.ptzMove(focus: s) }
    }

    func stepZoom(in zoomIn: Bool) {
        if let o = lens.optics, o.zoom {
            run { try await $0.stepZoom(o, .small, positive: zoomIn) }
        } else {
            let caps = lens.ptz, step = ptzStep
            run { try await $0.ptzStepZoom(caps, step: step, in: zoomIn) }
        }
    }

    func stepFocus(far: Bool) {
        if let o = lens.optics, o.focus {
            run { try await $0.stepFocus(o, .small, positive: far) }
        } else {
            let caps = lens.ptz, step = ptzStep
            run { try await $0.ptzStepFocus(caps, step: step, far: far) }
        }
    }

    func setZoom(_ v: Double) {
        guard let o = lens.optics else { return }
        touched = Date()
        let value = o.legacy ? v / 100 : v
        run { try await $0.setZoom(o, value) }
    }

    func setFocus(_ v: Double) {
        guard let o = lens.optics else { return }
        touched = Date()
        run { try await $0.setFocus(o, v / 100) }
    }

    func autofocus() {
        if let o = lens.optics, o.autoFocus {
            run { try await $0.autofocus(o) }
        } else {
            run { try await $0.ptzAutoFocus(true) }
        }
    }

    func home() { run { try await $0.ptzHome() } }

    func gotoPreset(_ no: Int) { run { try await $0.ptzGotoPreset(no) } }

    func calibrate() {
        guard let o = lens.optics else { return }
        calibrating = true
        moving = tr("Calibrating …")
        run { try await $0.calibrate(o) }
    }

    /// Click in the image: center there (area zoom), zoom factor in percent.
    func areaZoom(x: Int, y: Int, width: Int, height: Int, zoom: Int) {
        run { try await $0.ptzAreaZoom(x: x, y: y, width: width, height: height, zoom: zoom) }
    }

    func saveImage() {
        guard let jpeg else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.jpeg]
        panel.nameFieldStringValue = "\(title)-\(Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))).jpg"
            .replacing(":", with: "-")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? jpeg.write(to: url)
    }

    func copyImage() {
        guard let image else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }
}

/// The live view window; shows the device selected by `AppState.liveViewKey`.
struct LiveViewWindow: View {
    @Environment(DeviceList.self) private var model
    @Environment(AppState.self) private var app
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var lv: LiveViewModel?

    var body: some View {
        Group {
            if let lv {
                LiveViewContent(lv: lv)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 700, minHeight: 420)
        .task(id: app.liveViewKey) { await open() }
        .onDisappear {
            lv?.stop()
            lv = nil
            app.liveViewKey = nil
        }
    }

    private func open() async {
        lv?.stop()
        guard let key = app.liveViewKey, let d = model.registry[key], let c = model.liveClient(key) else {
            lv = nil
            return
        }
        let m = LiveViewModel(key: key, title: label(d), client: c)
        lv = m
        await m.start()
        if m.needsLogin {
            m.stop()
            app.liveViewKey = nil
            dismissWindow(id: "liveview")
            model.liveViewNeedsLogin(key)
        } else if let e = m.error {
            app.liveViewKey = nil
            dismissWindow(id: "liveview")
            model.show("\(m.title): \(e)")
        }
    }
}

struct LiveViewContent: View {
    @Bindable var lv: LiveViewModel

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                LiveImage(lv: lv)
                HStack(spacing: 10) {
                    Button { lv.togglePlay() } label: {
                        Image(systemName: lv.playing ? "pause.fill" : "play.fill")
                    }
                    .help(lv.playing ? tr("Pause the live image") : tr("Resume the live image"))
                    Text(lv.status).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if !lv.family.isEmpty {
                        Text(lv.family).font(.callout.monospaced()).help(lv.familyTip)
                    }
                    Button { lv.copyImage() } label: { Image(systemName: "doc.on.doc") }
                        .help(tr("Copy image"))
                    Button { lv.saveImage() } label: { Image(systemName: "square.and.arrow.down") }
                        .help(tr("Save image …"))
                }
                .buttonStyle(.borderless)
                .padding(8)
                .background(.bar)
            }
            .frame(minWidth: 420)
            if lv.lens.any {
                LensSidebar(lv: lv)
                    .frame(minWidth: 230, idealWidth: 260, maxWidth: 320)
            }
        }
        .navigationTitle(tr(format: "Live View – %@", lv.title))
    }
}

/// The image; click centers (area zoom), double click zooms in, option-click zooms out.
struct LiveImage: View {
    let lv: LiveViewModel

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if let img = lv.image {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, coordinateSpace: .local) { p in tap(p, geo.size, zoom: 200) }
            .onTapGesture(count: 1, coordinateSpace: .local) { p in
                tap(p, geo.size, zoom: NSEvent.modifierFlags.contains(.option) ? 50 : 100)
            }
        }
        .help(lv.lens.ptz.areaZoom ? tr("Click to center the image there, double-click to zoom in, ⌥-click to zoom out") : "")
    }

    private func tap(_ p: CGPoint, _ size: CGSize, zoom: Int) {
        guard lv.lens.ptz.areaZoom, let img = lv.image, let rep = img.representations.first else { return }
        let w = Double(rep.pixelsWide), h = Double(rep.pixelsHigh)
        let scale = min(size.width / w, size.height / h)
        let ox = (size.width - w * scale) / 2, oy = (size.height - h * scale) / 2
        let x = (p.x - ox) / scale, y = (p.y - oy) / scale
        guard x >= 0, y >= 0, x < w, y < h else { return }
        lv.areaZoom(x: Int(x), y: Int(y), width: Int(w), height: Int(h), zoom: zoom)
    }
}

/// A button that runs `start` while pressed and `stop` when released.
struct HoldButton: View {
    let icon: String
    let help: String
    let start: () -> Void
    let stop: () -> Void
    @State private var pressed = false

    var body: some View {
        Image(systemName: icon)
            .frame(width: 30, height: 26)
            .background(pressed ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.15),
                        in: RoundedRectangle(cornerRadius: 6))
            .help(help)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if !pressed { pressed = true; start() } }
                .onEnded { _ in pressed = false; stop() })
    }
}

struct LensSidebar: View {
    @Bindable var lv: LiveViewModel
    @State private var confirmCalibration = false

    var body: some View {
        let p = lv.lens.ptz
        let o = lv.lens.optics
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if p.panTilt {
                    Text(tr("Pan / tilt")).font(.headline)
                    Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                        GridRow {
                            hold("arrow.up.left", -1, 1); hold("arrow.up", 0, 1); hold("arrow.up.right", 1, 1)
                        }
                        GridRow {
                            hold("arrow.left", -1, 0)
                            Button { lv.home() } label: { Image(systemName: "house").frame(width: 30, height: 26) }
                                .buttonStyle(.borderless).help(tr("Home position"))
                            hold("arrow.right", 1, 0)
                        }
                        GridRow {
                            hold("arrow.down.left", -1, -1); hold("arrow.down", 0, -1); hold("arrow.down.right", 1, -1)
                        }
                    }
                    if p.areaZoom {
                        Note(text: tr("Click in the image to center it there, double-click to zoom in, ⌥-click to zoom out."))
                    }
                }
                if p.panTilt || p.zoom || p.focus || (o == nil && (p.relZoom || p.relFocus)) {
                    LabeledContent(tr("Speed")) {
                        Slider(value: $lv.speed, in: 1...100)
                    }
                }
                if let o, o.zoom {
                    Text(tr("Zoom")).font(.headline)
                    HStack {
                        Button { lv.stepZoom(in: false) } label: { Image(systemName: "minus.magnifyingglass") }
                            .help(tr("Zoom out a step"))
                        Slider(value: $lv.zoom, in: o.legacy ? 0...100 : 1...max(1.01, o.maxMagnification)) { editing in
                            if !editing { lv.setZoom(lv.zoom) }
                        }
                        Button { lv.stepZoom(in: true) } label: { Image(systemName: "plus.magnifyingglass") }
                            .help(tr("Zoom in a step"))
                    }
                    Text(o.legacy ? String(format: "%.0f %%", lv.zoom) : String(format: "%.1f×", lv.zoom))
                        .font(.caption).foregroundStyle(.secondary)
                } else if p.anyZoom {
                    Text(tr("Zoom")).font(.headline)
                    HStack {
                        if p.zoom {
                            HoldButton(icon: "minus.magnifyingglass", help: tr("Zoom out (hold)"),
                                       start: { lv.continuousZoom(-1) }, stop: { lv.stopMove() })
                            HoldButton(icon: "plus.magnifyingglass", help: tr("Zoom in (hold)"),
                                       start: { lv.continuousZoom(1) }, stop: { lv.stopMove() })
                        } else {
                            Button { lv.stepZoom(in: false) } label: { Image(systemName: "minus.magnifyingglass") }
                                .help(tr("Zoom out a step"))
                            Button { lv.stepZoom(in: true) } label: { Image(systemName: "plus.magnifyingglass") }
                                .help(tr("Zoom in a step"))
                        }
                    }
                }
                if let o, o.focus {
                    Text(tr("Focus")).font(.headline)
                    HStack {
                        Button { lv.stepFocus(far: false) } label: { Image(systemName: "minus") }
                            .help(tr("Focus nearer"))
                        Slider(value: $lv.focus, in: 0...100) { editing in
                            if !editing { lv.setFocus(lv.focus) }
                        }
                        Button { lv.stepFocus(far: true) } label: { Image(systemName: "plus") }
                            .help(tr("Focus farther"))
                    }
                    if o.autoFocus {
                        Button(tr("Autofocus")) { lv.autofocus() }
                            .help(tr("Focus automatically on the image center"))
                    }
                } else if p.anyFocus || p.autoFocus {
                    Text(tr("Focus")).font(.headline)
                    HStack {
                        if p.focus {
                            HoldButton(icon: "minus", help: tr("Focus nearer (hold)"),
                                       start: { lv.continuousFocus(-1) }, stop: { lv.stopMove() })
                            HoldButton(icon: "plus", help: tr("Focus farther (hold)"),
                                       start: { lv.continuousFocus(1) }, stop: { lv.stopMove() })
                        } else if p.relFocus || p.absFocus {
                            Button { lv.stepFocus(far: false) } label: { Image(systemName: "minus") }.help(tr("Focus nearer"))
                            Button { lv.stepFocus(far: true) } label: { Image(systemName: "plus") }.help(tr("Focus farther"))
                        }
                        if p.autoFocus {
                            Button(tr("Autofocus")) { lv.autofocus() }
                        }
                    }
                }
                if !lv.moving.isEmpty {
                    Note(text: lv.moving)
                }
                if !lv.lens.presets.isEmpty {
                    Text(tr("Presets")).font(.headline)
                    Menu(tr("Go to Preset")) {
                        ForEach(lv.lens.presets, id: \.self) { pr in
                            Button(pr.name.isEmpty ? "#\(pr.no)" : pr.name) { lv.gotoPreset(pr.no) }
                        }
                    }
                }
                if let o, o.canCalibrate {
                    Text(tr("Lens calibration")).font(.headline)
                    Note(text: tr("Re-establishes the reference positions of the zoom and focus motors, e.g. after the lens was moved by hand or the image stays out of focus. Takes about a minute."))
                    Button(tr("Calibrate Lens …")) { confirmCalibration = true }
                        .disabled(lv.calibrating)
                }
            }
            .padding(14)
        }
        .confirmationDialog(tr("Calibrate lens?"), isPresented: $confirmCalibration) {
            Button(tr("Calibrate")) { lv.calibrate() }
        } message: {
            Text(tr("The zoom and focus motors move to their end positions; the image is blurred meanwhile. Afterwards the focus may need to be set again."))
        }
    }

    private func hold(_ icon: String, _ pan: Int, _ tilt: Int) -> some View {
        HoldButton(icon: icon, help: tr("Hold to move"), start: { lv.move(pan: pan, tilt: tilt) }, stop: { lv.stopMove() })
    }
}
