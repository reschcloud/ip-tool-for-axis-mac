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
        status = tr("Connecting…")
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
                    self?.status = tr("Stream ended – reconnecting…")
                } catch VapixError.notSupported {
                    // Firmware without MJPEG: poll still images
                    await self?.pollSnapshots()
                    return
                } catch let e as VapixError where e.isAuth {
                    self?.status = e.localizedDescription
                    return
                } catch {
                    if Task.isCancelled { return }
                    self?.status = tr(format: "Stream interrupted (%@) – reconnecting…", userMessage(for: error, host: c.host))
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
        moving = calibrating ? tr("Calibrating…") : st.moving ? tr("Lens moving…") : ""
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
        moving = tr("Calibrating…")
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
                ZStack {
                    Color.black.ignoresSafeArea()
                    ProgressView(tr("Connecting…"))
                }
                .environment(\.colorScheme, .dark)
            }
        }
        .frame(minWidth: 700, minHeight: 420)
        .task(id: app.liveViewRequest) { await open() }
        // A Window scene keeps its view after closing, so onDisappear is not enough: stop the
        // stream when the window closes
        .background(WindowCloseObserver { close() })
        .onDisappear { close() }
    }

    private func close() {
        guard lv != nil || app.liveViewKey != nil else { return }
        lv?.stop()
        lv = nil
        app.liveViewKey = nil
        app.toolbarGeneration += 1
        // Give the focus back to the device list
        DispatchQueue.main.async {
            if let main = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }) {
                main.makeKeyAndOrderFront(nil)
                main.toolbar?.validateVisibleItems()
            }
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
            model.showError(m.title, e)
        }
    }
}

struct LiveViewContent: View {
    @Bindable var lv: LiveViewModel
    @State private var showControls = true

    var body: some View {
        LiveImage(lv: lv)
            .inspector(isPresented: Binding(get: { showControls && lv.lens.any }, set: { showControls = $0 })) {
                LensSidebar(lv: lv)
                    .inspectorColumnWidth(min: 240, ideal: 280, max: 360)
            }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { lv.togglePlay() } label: {
                        Label(lv.playing ? tr("Pause") : tr("Play"), systemImage: lv.playing ? "pause.fill" : "play.fill")
                    }
                    .help(lv.playing ? tr("Pause the live image") : tr("Resume the live image"))
                    Button { lv.copyImage() } label: { Label(tr("Copy Image"), systemImage: "doc.on.doc") }
                        .keyboardShortcut("c")
                        .help(tr("Copy image"))
                    Button { lv.saveImage() } label: { Label(tr("Save Image…"), systemImage: "square.and.arrow.down") }
                        .keyboardShortcut("s")
                        .help(tr("Save image…"))
                }
                if lv.lens.any {
                    ToolbarItem(placement: .primaryAction) {
                        Button { showControls.toggle() } label: {
                            Label(tr("Camera Controls"), systemImage: "sidebar.trailing")
                        }
                        .help(tr("Show or hide the camera controls"))
                    }
                }
            }
            .navigationTitle(lv.title)
            .navigationSubtitle(lv.status + (lv.family.isEmpty ? "" : " · " + lv.family))
    }
}

/// The image on black; click centers (area zoom), double click zooms in, option-click zooms
/// out. Arrow keys pan/tilt while pressed, + and − zoom.
struct LiveImage: View {
    let lv: LiveViewModel

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                if let img = lv.image {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                        .accessibilityLabel(tr("Live image"))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, coordinateSpace: .local) { p in tap(p, geo.size, zoom: 200) }
            .onTapGesture(count: 1, coordinateSpace: .local) { p in
                tap(p, geo.size, zoom: NSEvent.modifierFlags.contains(.option) ? 50 : 100)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], phases: [.down, .up]) { press in
            guard lv.lens.ptz.panTilt else { return .ignored }
            if press.phase == .up {
                lv.stopMove()
            } else {
                switch press.key {
                case .upArrow: lv.move(pan: 0, tilt: 1)
                case .downArrow: lv.move(pan: 0, tilt: -1)
                case .leftArrow: lv.move(pan: -1, tilt: 0)
                default: lv.move(pan: 1, tilt: 0)
                }
            }
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "+-="), phases: .down) { press in
            guard lv.lens.ptz.anyZoom || lv.lens.optics?.zoom == true else { return .ignored }
            lv.stepZoom(in: press.characters != "-")
            return .handled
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

/// Starts on press, stops on release – a real button (focus, VoiceOver, press state).
struct HoldStyle: ButtonStyle {
    let start: () -> Void
    let stop: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 34, height: 28)
            .background(configuration.isPressed ? AnyShapeStyle(.tint.opacity(0.35)) : AnyShapeStyle(.fill.tertiary),
                        in: .rect(cornerRadius: 7))
            .contentShape(.rect(cornerRadius: 7))
            .onChange(of: configuration.isPressed) { _, pressed in pressed ? start() : stop() }
    }
}

struct HoldButton: View {
    let icon: String
    let label: String
    let start: () -> Void
    let stop: () -> Void

    var body: some View {
        Button {} label: { Label(label, systemImage: icon).labelStyle(.iconOnly) }
            .buttonStyle(HoldStyle(start: start, stop: stop))
            .help(label)
            .accessibilityAction {
                start()
                Task { try? await Task.sleep(for: .milliseconds(400)); stop() }
            }
    }
}

/// A plain icon button with a VoiceOver name.
private struct IconButton: View {
    let label: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label(label, systemImage: icon).labelStyle(.iconOnly) }
            .help(label)
    }
}

struct LensSidebar: View {
    @Bindable var lv: LiveViewModel
    @State private var confirmCalibration = false

    var body: some View {
        let p = lv.lens.ptz
        let o = lv.lens.optics
        Form {
            if p.panTilt {
                Section {
                    Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                        GridRow {
                            hold("arrow.up.left", tr("Pan Up Left"), -1, 1)
                            hold("arrow.up", tr("Tilt Up"), 0, 1)
                            hold("arrow.up.right", tr("Pan Up Right"), 1, 1)
                        }
                        GridRow {
                            hold("arrow.left", tr("Pan Left"), -1, 0)
                            Button { lv.home() } label: { Label(tr("Home position"), systemImage: "house").labelStyle(.iconOnly) }
                                .buttonStyle(HoldStyle(start: {}, stop: {}))
                                .help(tr("Home position"))
                            hold("arrow.right", tr("Pan Right"), 1, 0)
                        }
                        GridRow {
                            hold("arrow.down.left", tr("Pan Down Left"), -1, -1)
                            hold("arrow.down", tr("Tilt Down"), 0, -1)
                            hold("arrow.down.right", tr("Pan Down Right"), 1, -1)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    LabeledContent(tr("Speed")) { Slider(value: $lv.speed, in: 1...100) }
                } header: {
                    Text(tr("Pan / tilt"))
                } footer: {
                    Note(text: p.areaZoom ? tr("Click in the image to center it there, double-click to zoom in, ⌥-click to zoom out. Arrow keys move the camera.")
                         : tr("Arrow keys move the camera while the image is selected."))
                }
            } else if p.zoom || p.focus || (o == nil && (p.relZoom || p.relFocus)) {
                Section { LabeledContent(tr("Speed")) { Slider(value: $lv.speed, in: 1...100) } }
            }
            if let o, o.zoom {
                Section(tr("Zoom")) {
                    HStack {
                        IconButton(label: tr("Zoom out a step"), icon: "minus.magnifyingglass") { lv.stepZoom(in: false) }
                        Slider(value: $lv.zoom, in: o.legacy ? 0...100 : 1...max(1.01, o.maxMagnification)) { editing in
                            if !editing { lv.setZoom(lv.zoom) }
                        }
                        .accessibilityLabel(tr("Zoom"))
                        IconButton(label: tr("Zoom in a step"), icon: "plus.magnifyingglass") { lv.stepZoom(in: true) }
                    }
                    .buttonStyle(.borderless)
                    LabeledContent(tr("Position"),
                                   value: o.legacy ? String(format: "%.0f %%", lv.zoom) : String(format: "%.1f×", lv.zoom))
                }
            } else if p.anyZoom {
                Section(tr("Zoom")) {
                    HStack {
                        if p.zoom {
                            HoldButton(icon: "minus.magnifyingglass", label: tr("Zoom out (hold)"),
                                       start: { lv.continuousZoom(-1) }, stop: { lv.stopMove() })
                            HoldButton(icon: "plus.magnifyingglass", label: tr("Zoom in (hold)"),
                                       start: { lv.continuousZoom(1) }, stop: { lv.stopMove() })
                        } else {
                            IconButton(label: tr("Zoom out a step"), icon: "minus.magnifyingglass") { lv.stepZoom(in: false) }
                            IconButton(label: tr("Zoom in a step"), icon: "plus.magnifyingglass") { lv.stepZoom(in: true) }
                        }
                    }
                }
            }
            if let o, o.focus {
                Section(tr("Focus")) {
                    HStack {
                        IconButton(label: tr("Focus nearer"), icon: "minus") { lv.stepFocus(far: false) }
                        Slider(value: $lv.focus, in: 0...100) { editing in
                            if !editing { lv.setFocus(lv.focus) }
                        }
                        .accessibilityLabel(tr("Focus"))
                        IconButton(label: tr("Focus farther"), icon: "plus") { lv.stepFocus(far: true) }
                    }
                    .buttonStyle(.borderless)
                    if o.autoFocus {
                        Button(tr("Autofocus")) { lv.autofocus() }
                            .help(tr("Focus automatically on the image center"))
                    }
                    if !lv.moving.isEmpty { Note(text: lv.moving) }
                }
            } else if p.anyFocus || p.autoFocus {
                Section(tr("Focus")) {
                    HStack {
                        if p.focus {
                            HoldButton(icon: "minus", label: tr("Focus nearer (hold)"),
                                       start: { lv.continuousFocus(-1) }, stop: { lv.stopMove() })
                            HoldButton(icon: "plus", label: tr("Focus farther (hold)"),
                                       start: { lv.continuousFocus(1) }, stop: { lv.stopMove() })
                        } else if p.relFocus || p.absFocus {
                            IconButton(label: tr("Focus nearer"), icon: "minus") { lv.stepFocus(far: false) }
                            IconButton(label: tr("Focus farther"), icon: "plus") { lv.stepFocus(far: true) }
                        }
                        Spacer()
                        if p.autoFocus { Button(tr("Autofocus")) { lv.autofocus() } }
                    }
                }
            }
            if !lv.lens.presets.isEmpty {
                Section(tr("Presets")) {
                    Picker(tr("Go to Preset"), selection: Binding<Int?>(get: { nil }, set: { if let n = $0 { lv.gotoPreset(n) } })) {
                        Text(tr("Choose…")).tag(Int?.none)
                        ForEach(lv.lens.presets, id: \.self) { pr in
                            Text(pr.name.isEmpty ? "#\(pr.no)" : pr.name).tag(Int?.some(pr.no))
                        }
                    }
                }
            }
            if let o, o.canCalibrate {
                Section {
                    Button(tr("Calibrate Lens…")) { confirmCalibration = true }
                        .disabled(lv.calibrating)
                } header: {
                    Text(tr("Lens calibration"))
                } footer: {
                    Note(text: tr("Re-establishes the reference positions of the zoom and focus motors, e.g. after the lens was moved by hand or the image stays out of focus. Takes about a minute."))
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(tr("Calibrate lens?"), isPresented: $confirmCalibration) {
            Button(tr("Calibrate")) { lv.calibrate() }
        } message: {
            Text(tr("The zoom and focus motors move to their end positions; the image is blurred meanwhile. Afterwards the focus may need to be set again."))
        }
    }

    private func hold(_ icon: String, _ label: String, _ pan: Int, _ tilt: Int) -> some View {
        HoldButton(icon: icon, label: label, start: { lv.move(pan: pan, tilt: tilt) }, stop: { lv.stopMove() })
    }
}

/// Calls `onClose` when the hosting window closes.
struct WindowCloseObserver: NSViewRepresentable {
    let onClose: () -> Void

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { context.coordinator.attach(to: v.window) }
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        context.coordinator.onClose = onClose
        if context.coordinator.window == nil {
            DispatchQueue.main.async { context.coordinator.attach(to: v.window) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onClose) }

    @MainActor final class Coordinator {
        var onClose: () -> Void
        weak var window: NSWindow?
        private var token: NSObjectProtocol?

        init(_ onClose: @escaping () -> Void) { self.onClose = onClose }

        func attach(to w: NSWindow?) {
            guard let w, w !== window else { return }
            if let token { NotificationCenter.default.removeObserver(token) }
            window = w
            token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w,
                                                           queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onClose() }
            }
        }
    }
}
