// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import AxisCore
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// Firmware update: compare with axis.com, download (My Axis sign-in), upload, wait for the
// restart. Reference: Linux cmd/ip-tool-for-axis/firmware.go and myaxis.go

@MainActor @Observable
final class FirmwareRow: Identifiable {
    let key: String
    let title: String
    var installed: String
    var info = ""
    /// 0 = don't update, 1…n = choice, n+1 = local file
    var target = 0
    var choices: [FirmwareChoice] = []
    var product: FirmwareProduct?
    var loaded = false
    var needsLogin = false
    var running = false
    var progress: Double?
    var finished = false

    init(key: String, title: String, installed: String) {
        self.key = key; self.title = title; self.installed = installed
    }

    nonisolated var id: String { key }
}

@MainActor @Observable
final class FirmwareModel: Identifiable {
    let id = UUID()
    var rows: [FirmwareRow]
    var file: URL?
    var factory = FactoryDefaultMode.none
    var session = MyAxisSession.load()
    var showSignIn = false
    var confirm = false
    var error: String?
    private weak var model: DeviceList?

    init(keys: [String], model: DeviceList) {
        self.model = model
        rows = keys.compactMap { k in model.registry[k].map { FirmwareRow(key: k, title: label($0) + " – " + $0.model, installed: $0.firmware) } }
    }

    var running: Int { rows.filter(\.running).count }
    var todo: [FirmwareRow] { rows.filter { $0.target > 0 && !$0.running && !$0.finished } }
    func isFile(_ r: FirmwareRow) -> Bool { file != nil && r.target == r.choices.count + 1 }

    func loadAll() async {
        await withTaskGroup(of: Void.self) { g in
            for r in rows { g.addTask { await self.load(r) } }
        }
    }

    func load(_ r: FirmwareRow) async {
        guard let model, let c = model.liveClient(r.key) else { return }
        guard model.hasCredentials(r.key) else {
            r.needsLogin = true
            r.info = tr("Log in to check")
            return
        }
        r.needsLogin = false
        r.info = tr("checking…")
        do {
            try await c.checkLogin()
            let info = try await c.basicInfo()
            r.installed = info.firmware
            let prod = (try? await c.productNumber()) ?? ""
            do {
                let (p, ch) = try await FirmwareCatalog.shared.choices(models: [prod, info.model], firmware: info.firmware)
                r.product = p
                r.choices = ch
                if p == nil {
                    r.info = tr("no firmware for this model on axis.com")
                } else if ch.isEmpty {
                    r.info = tr("up to date")
                } else {
                    r.info = (FWVersion(info.firmware).map { "\($0.trackName) · " } ?? "")
                        + tr(format: "newer: %@", ch[0].version.description)
                    r.target = 1
                }
            } catch {
                r.info = "axis.com: " + error.localizedDescription
            }
            r.loaded = true
        } catch let e as VapixError where e.isAuth {
            r.needsLogin = true
            r.info = e == .noUser ? tr("No password set – create one first") : tr("Log in to check")
        } catch {
            r.info = userMessage(for: error, host: r.key)
        }
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = tr("Choose firmware file")
        panel.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        file = url
    }

    /// “Update”: sign in if a download is needed, then confirm.
    func start() {
        guard !todo.isEmpty else { return }
        if todo.contains(where: { !isFile($0) }) && session == nil {
            showSignIn = true
            return
        }
        confirm = true
    }

    func run() {
        for r in todo { Task { await run(r) } }
    }

    private func run(_ r: FirmwareRow) async {
        guard let model, model.hasCredentials(r.key), let c = model.liveClient(r.key), let d = model.registry[r.key] else { return }
        r.running = true
        r.progress = 0
        let local = isFile(r)
        let choice = local ? nil : r.choices[r.target - 1]
        let old = r.installed
        let factory = self.factory
        do {
            var path = file
            if let choice, let p = r.product {
                let f = try await FirmwareCatalog.shared.file(p, choice.version)
                r.info = tr(format: "Downloading %@…", f.name)
                path = try await FirmwareCatalog.shared.download(f, session: session?.value ?? "") { done, total in
                    Task { @MainActor in self.progress(r, tr("Downloading"), done, total) }
                }
            }
            guard let path else { return }
            r.info = tr("Uploading to the device…")
            let newVer = try await c.upgradeFirmware(path, factoryDefault: factory) { done, total in
                Task { @MainActor in self.progress(r, tr("Uploading"), done, total) }
            }
            if factory != .none {
                r.info = tr(format: "Installing %@ and resetting to factory defaults – the device restarts", newVer)
            } else {
                r.progress = nil
                try await c.waitForUpgrade(old: old, want: newVer) { s in
                    Task { @MainActor in
                        switch s {
                        case .installing: r.info = tr(format: "Installing %@…", newVer)
                        case .restarting: r.info = tr("Restarting…")
                        case .done: break
                        }
                    }
                }
                r.info = tr(format: "Updated to %@", newVer)
                r.installed = newVer
            }
            r.progress = 1
            r.finished = true
            r.target = 0
        } catch {
            r.progress = nil
            r.info = tr(format: "Failed: %@", userMessage(for: error, host: d.ip))
            if error as? FirmwareError == .myAxisLogin {
                MyAxisSession.forget()
                session = nil
            }
            if let e = error as? VapixError, e.isAuth { model.setAuth(r.key, ok: false) }
        }
        r.running = false
        model.refreshSoon(r.key) // read the new firmware into the list
    }

    private func progress(_ r: FirmwareRow, _ what: String, _ done: Int64, _ total: Int64) {
        guard total > 0 else { return }
        let p = Double(done) / Double(total)
        r.progress = p
        r.info = "\(what) … \(Int(p * 100)) %"
    }
}

struct FirmwareSheet: View {
    // Sheet over the main window
    @Environment(DeviceList.self) private var model
    @Environment(AppState.self) private var app
    @Bindable var fw: FirmwareModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Firmware")).font(.headline)
            Form {
                Section(tr("Download")) {
                    LabeledContent("My Axis") {
                        if let s = fw.session {
                            Text(s.savedAt.map { tr(format: "Signed in (%@)", $0.formatted(date: .abbreviated, time: .omitted)) } ?? tr("Signed in"))
                                .foregroundStyle(.secondary)
                            Button(tr("Sign Out")) {
                                MyAxisSession.forget()
                                fw.session = nil
                                Task { await WKWebsiteDataStore.default().removeData(ofTypes: [WKWebsiteDataTypeCookies], modifiedSince: .distantPast) }
                            }
                        } else {
                            Button(tr("Sign In…")) { fw.showSignIn = true }
                        }
                    }
                    LabeledContent(tr("Local firmware file")) {
                        Text(fw.file?.lastPathComponent ?? tr("Optional – instead of a download from axis.com"))
                            .foregroundStyle(.secondary).lineLimit(1)
                        Button(tr("Choose…")) { fw.chooseFile() }
                    }
                }
                Section {
                    EmptyView()
                } footer: {
                    if fw.session == nil {
                        Note(text: tr("Not signed in – needed to download firmware from axis.com"))
                    }
                }
                Section(tr("Devices")) {
                    ForEach(fw.rows) { r in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(r.title)
                                    Text(tr(format: "Installed %@", r.installed.isEmpty ? "–" : r.installed) + " · " + r.info)
                                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                                Spacer()
                                if r.needsLogin {
                                    Button(tr("Log In…")) { model.requestLogin(r.key, then: .firmware) }
                                } else {
                                    Picker("", selection: Bindable(r).target) {
                                        Text(tr("Don't update")).tag(0)
                                        ForEach(Array(r.choices.enumerated()), id: \.offset) { i, c in
                                            Text(verbatim: "\(c.version) – \(c.label)").tag(i + 1)
                                        }
                                        if let f = fw.file {
                                            Text(tr(format: "File: %@", f.lastPathComponent)).tag(r.choices.count + 1)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(maxWidth: 260)
                                    .disabled(r.running || (!r.loaded && fw.file == nil))
                                }
                            }
                            if r.running || r.progress != nil {
                                if let p = r.progress { ProgressView(value: p) } else { ProgressView().progressViewStyle(.linear) }
                            }
                        }
                    }
                }
                Section(tr("Options")) {
                    Picker(tr("Settings after the update"), selection: $fw.factory) {
                        Text(tr("Keep all settings")).tag(FactoryDefaultMode.none)
                        Text(tr("Factory defaults, keep network settings")).tag(FactoryDefaultMode.soft)
                        Text(tr("Factory defaults (everything)")).tag(FactoryDefaultMode.hard)
                    }
                    Note(text: tr("The device verifies the firmware signature before installing it. Downloads are checked against the SHA-256 checksum from axis.com and kept in the cache."))
                }
            }
            .formStyle(.grouped)
            HStack {
                if fw.running > 0 { ProgressView().controlSize(.small) }
                Spacer()
                Button(tr("Close")) { app.firmware = nil }
                    .keyboardShortcut(.cancelAction)
                    .disabled(fw.running > 0)
                    .help(fw.running > 0 ? tr("Wait until the updates have finished") : "")
                Button(fw.todo.count > 1 ? tr(format: "Update %d Devices", fw.todo.count) : tr("Update")) { fw.start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(fw.todo.isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 720, idealWidth: 760, minHeight: 520, idealHeight: 620)
        .sheetSizing(page: true)
        .task { await fw.loadAll() }
        .onChange(of: model.loginRequest == nil) { _, closed in
            if closed { Task { for r in fw.rows where r.needsLogin { await fw.load(r) } } }
        }
        .sheet(isPresented: $fw.showSignIn) {
            MyAxisSignIn { s in
                fw.session = s
                fw.showSignIn = false
                model.show(tr("Signed in to My Axis"))
            } cancel: {
                fw.showSignIn = false
            }
        }
        .confirmationDialog(tr("Update firmware?"), isPresented: $fw.confirm) {
            Button(tr("Update"), role: .destructive) { fw.run() }
        } message: {
            Text(tr(format: "%d device(s) will install the new firmware and restart. They are unavailable for several minutes.", fw.todo.count)
                 + (fw.factory == .none ? "" : "\n\n" + tr("All settings are reset to factory defaults – the device has no password afterwards.")))
        }
        .dialogSeverity(fw.factory == .none ? .standard : .critical)
    }
}

// MARK: - My Axis sign-in

/// The Axis sign-in page (incl. MFA) in a web view; the app only reads the session cookie.
struct MyAxisSignIn: View {
    let done: (MyAxisSession) -> Void
    let cancel: () -> Void
    @State private var status = ""

    var body: some View {
        VStack(spacing: 0) {
            SignInWebView(status: $status, done: done)
            Divider()
            HStack {
                Text(status.isEmpty ? tr("Sign in with your Axis account. The app only keeps the session cookie (in your user folder, readable only by you) to download firmware.") : status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(tr("Cancel"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 560, idealHeight: 680)
        .sheetSizing(page: true)
    }
}

struct SignInWebView: NSViewRepresentable {
    @Binding var status: String
    let done: (MyAxisSession) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let v = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        v.navigationDelegate = context.coordinator
        v.load(URLRequest(url: MyAxis.loginURL))
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {}

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: SignInWebView
        var finished = false
        init(_ p: SignInWebView) { parent = p }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // Ask for the cookie once a page of www.axis.com outside the login has loaded
            guard let url = webView.url, url.host == "www.axis.com", !url.path.contains("login") else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                guard !self.finished, let c = cookies.first(where: { $0.name == MyAxis.cookie && $0.domain.hasSuffix("axis.com") })
                else { return }
                Task { @MainActor in
                    self.parent.status = tr("Checking the session…")
                    do {
                        try await FirmwareCatalog.shared.checkSession(c.value)
                        let s = MyAxisSession(value: c.value, expires: c.expiresDate)
                        try s.save()
                        self.finished = true
                        self.parent.done(MyAxisSession.load() ?? s)
                    } catch {
                        self.parent.status = error.localizedDescription
                    }
                }
            }
        }
    }
}
