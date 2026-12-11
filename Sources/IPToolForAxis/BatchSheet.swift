// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import AxisCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

// Configure several devices: settings → preview (editable) → execution.
// Reference: Linux cmd/ip-tool-for-axis/batch.go

@MainActor @Observable
final class BatchModel {
    enum Step { case settings, preview, run }
    enum NetMode: Hashable { case unchanged, dhcp, sequential }
    enum NTPMode: Hashable { case unchanged, off, dhcp, servers }

    var step = Step.settings
    let devices: [AxisDevice]
    let all: [AxisDevice]
    let creds: [String: Credentials]
    var error: String?

    // Settings
    var user = "root"
    var password = ""
    var repeated = ""
    var initPassword: Bool
    var setup: InitialSetup
    var netMode = NetMode.unchanged
    var startIP = ""
    var mask = "255.255.255.0"
    var gateway = ""
    var dns1 = ""
    var dns2 = ""
    var order = BatchOrder.serial
    var plan: [Batch.PlanRow]?
    var planName = ""
    var setHostnames = false
    var pattern = "camera-##"
    var firstNumber = 1
    var setTimeZone = false
    var timeZone = TimeZone.current.identifier
    var ntpMode = NTPMode.unchanged
    var ntpServers = "pool.ntp.org"

    // Preview / run
    var settings = BatchSettings()
    var assignments: [Assignment] = []
    var progress: [String: String] = [:]
    var failed: Set<String> = []
    var done: Set<String> = []
    var running = false
    var results: [Batch.Result]?
    private var task: Task<Void, Never>?

    init(devices: [AxisDevice], all: [AxisDevice], creds: [String: Credentials], setup: InitialSetup) {
        self.devices = devices
        self.all = all
        self.creds = creds
        self.setup = setup
        initPassword = devices.contains { $0.needsSetup == true }
    }

    var factoryCount: Int { devices.filter { $0.needsSetup == true }.count }
    var loggedInCount: Int { devices.filter { creds[$0.key] != nil }.count }
    var needsPassword: Bool { loggedInCount < devices.count || initPassword }

    /// Builds the settings and the plan (“Next”).
    func next() async {
        error = nil
        do {
            var s = BatchSettings()
            s.user = user.trimmingCharacters(in: .whitespaces)
            s.password = password
            s.initPassword = initPassword
            if needsPassword {
                guard !s.user.isEmpty, !s.password.isEmpty else { throw ConfigError(tr("User name and password required")) }
                if initPassword {
                    try validateInitialPassword(user: s.user, password: password, repeated: repeated)
                }
            }
            if initPassword { s.setup = setup }
            switch netMode {
            case .unchanged: break
            case .dhcp: s.setNetwork = true; s.dhcp = true
            case .sequential:
                s.setNetwork = true
                s.startIP = startIP.trimmingCharacters(in: .whitespaces)
                s.prefix = try parsePrefix(mask)
                s.gateway = gateway.trimmingCharacters(in: .whitespaces)
            }
            s.dns = [dns1, dns2].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            for d in s.dns where ipv4Value(d) == nil { throw ConfigError(tr(format: "Invalid DNS server “%@”", d)) }
            s.order = order
            if setHostnames {
                s.hostnamePattern = pattern.trimmingCharacters(in: .whitespaces)
                s.firstNumber = firstNumber
            }
            if setTimeZone {
                guard TimeZone(identifier: timeZone) != nil else { throw ConfigError(tr("Unknown time zone")) }
                s.timeZone = timeZone
            }
            switch ntpMode {
            case .unchanged: break
            case .off: s.setNTP = true; s.ntp = NTPConfig(enabled: false)
            case .dhcp: s.setNTP = true; s.ntp = NTPConfig(enabled: true, fromDHCP: true)
            case .servers:
                s.setNTP = true
                s.ntp = NTPConfig(enabled: true, servers: ntpServers.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
                try s.ntp.validate()
            }
            if let plan, !s.setNetwork, plan.contains(where: { !$0.ip.isEmpty }) {
                throw ConfigError(tr("The CSV plan contains IP addresses – choose “static, sequential” with a start address and mask (prefix and range check)"))
            }
            if !s.setNetwork && !s.setNTP && s.timeZone.isEmpty && s.hostnamePattern.isEmpty && plan == nil && !s.initPassword {
                throw ConfigError(tr("Nothing selected to change"))
            }
            var a = try Batch.plan(devices, s, all: all)
            if let plan {
                let missing = Batch.apply(plan, to: &a)
                if !missing.isEmpty { error = tr(format: "%d CSV row(s) don't match any selected device", missing.count) }
            }
            for i in a.indices { a[i].credentials = creds[a[i].device.key] }
            Batch.check(&a, s, all: all)
            await Batch.markUsedAddresses(&a)
            settings = s
            assignments = a
            step = .preview
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Re-checks after an edit in the preview.
    func recheck() {
        Batch.check(&assignments, settings, all: all)
    }

    func loadPlan() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            plan = try Batch.parsePlan(Data(contentsOf: url))
            planName = url.lastPathComponent
            error = nil
        } catch {
            plan = nil
            self.error = error.localizedDescription
        }
    }

    func start(httpsOnly: Bool, onDone: @escaping @MainActor () -> Void) {
        step = .run
        running = true
        let a = assignments, s = settings
        for x in a { progress[x.id] = tr("waiting") }
        task = Task {
            let res = await Batch.run(a, s, httpsOnly: httpsOnly) { e in
                Task { @MainActor in
                    let id = a[e.index].id
                    if !e.done {
                        self.progress[id] = e.step + " …"
                    } else if let err = e.error {
                        self.progress[id] = err
                        self.failed.insert(id)
                    } else {
                        self.progress[id] = tr("done")
                        self.done.insert(id)
                    }
                }
            }
            results = res
            running = false
            onDone()
        }
    }

    func cancel() { task?.cancel() }

    func saveLog() {
        guard let results else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "batch-log.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? Batch.resultsCSV(results).write(to: url, atomically: true, encoding: .utf8)
    }
}

struct BatchSheet: View {
    @Environment(DeviceList.self) private var model
    @Environment(AppState.self) private var app
    @Bindable var b: BatchModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(tr("Configure Multiple Devices")).font(.headline)
                Text(stepText).font(.subheadline).foregroundStyle(.secondary)
            }
            switch b.step {
            case .settings: settings
            case .preview: preview
            case .run: run
            }
            if let e = b.error {
                Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .padding(20)
        .frame(minWidth: 720, idealWidth: 760, minHeight: 520, idealHeight: 640)
        .sheetSizing(page: true)
    }

    private var stepText: String {
        switch b.step {
        case .settings: tr(format: "Step %d of 3 – %@", 1, tr("Settings"))
        case .preview: tr(format: "Step %d of 3 – %@", 2, tr("Check the plan"))
        case .run:
            b.running ? tr(format: "Step %d of 3 – %@", 3, tr("Configuring"))
                : tr(format: "%d of %d devices configured", b.done.count, b.assignments.count)
        }
    }

    private var settings: some View {
        Form {
            Section {
                DisclosureGroup {
                    ForEach(b.devices) { d in
                        LabeledContent(label(d), value: d.ip).monospacedDigit()
                    }
                } label: {
                    LabeledContent(tr("Devices"), value: b.factoryCount > 0
                                   ? tr(format: "%d (%d in factory state)", b.devices.count, b.factoryCount)
                                   : String(b.devices.count))
                }
            }
            Section(tr("Access")) {
                if b.loggedInCount == b.devices.count {
                    Note(text: tr("All devices are logged in – their stored credentials are used."))
                } else if b.loggedInCount > 0 {
                    Note(text: tr(format: "%d of %d devices are logged in and use their stored credentials; the others use these:",
                                  b.loggedInCount, b.devices.count))
                }
                TextField(tr("User name"), text: $b.user)
                SecureField(tr("Password"), text: $b.password)
                Toggle(tr("Set initial password on devices in factory state"), isOn: $b.initPassword)
                if b.initPassword {
                    SecureField(tr("Repeat password"), text: $b.repeated)
                    PasswordMismatch(password: b.password, repeated: b.repeated)
                    Picker(tr("Also set power line frequency"), selection: $b.setup.powerFrequency) {
                        Text("50 Hz").tag(50); Text("60 Hz").tag(60); Text(tr("don't change")).tag(0)
                    }
                    Picker(tr("Also set mounting position"), selection: $b.setup.mount) {
                        ForEach(Mount.allCases, id: \.self) { Text($0.label).tag(Mount?.some($0)) }
                        Text(tr("don't change")).tag(Mount?.none)
                    }
                    Toggle(tr("Enable IPv6"), isOn: Binding(get: { b.setup.ipv6 ?? true }, set: { b.setup.ipv6 = $0 }))
                }
            }
            Section(tr("Network")) {
                Picker("IPv4", selection: $b.netMode) {
                    Text(tr("don't change")).tag(BatchModel.NetMode.unchanged)
                    Text(tr("via DHCP")).tag(BatchModel.NetMode.dhcp)
                    Text(tr("static, sequential")).tag(BatchModel.NetMode.sequential)
                }
                if b.netMode == .sequential {
                    TextField(tr("Start IP address"), text: $b.startIP)
                    TextField(tr("Subnet mask / prefix"), text: $b.mask)
                    TextField(tr("Default gateway"), text: $b.gateway)
                    Picker(tr("Order of address assignment"), selection: $b.order) {
                        Text(tr("by serial number")).tag(BatchOrder.serial)
                        Text(tr("by current IP")).tag(BatchOrder.ip)
                        Text(tr("by name")).tag(BatchOrder.name)
                    }
                }
                TextField(tr("DNS server 1 (empty = don't change)"), text: $b.dns1)
                TextField(tr("DNS server 2"), text: $b.dns2)
                HStack {
                    VStack(alignment: .leading) {
                        Text(tr("Assignment from CSV file"))
                        Text(b.plan.map { tr(format: "%@ – %d rows", b.planName, $0.count) }
                             ?? tr("Columns: serial number; IP; host name – overrides range and pattern"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if b.plan != nil { Button(tr("Remove")) { b.plan = nil } }
                    Button(tr("Load…")) { b.loadPlan() }
                }
            }
            Section(tr("Host name")) {
                Toggle(tr("Set host names"), isOn: $b.setHostnames)
                if b.setHostnames {
                    TextField(tr("Pattern"), text: $b.pattern)
                    Stepper(value: $b.firstNumber, in: 0...9999) {
                        Text(tr(format: "Start value for #: %d", b.firstNumber))
                    }
                    Note(text: tr("#  sequential number – ## gives 01, 02 …, ### gives 001, 002 …\n@  last number of the IP address (10.0.0.20 → 20)"))
                    let ex = b.devices.prefix(3).enumerated().map {
                        Batch.expandHostname(b.pattern, number: b.firstNumber + $0.offset, ip: $0.element.ip)
                    }
                    Text(tr("Example:") + " " + ex.joined(separator: ", ")).font(.callout.monospaced())
                }
            }
            Section(tr("Date & Time")) {
                Toggle(tr("Set time zone"), isOn: $b.setTimeZone)
                if b.setTimeZone { TextField(tr("Time zone (IANA)"), text: $b.timeZone) }
                Picker("NTP", selection: $b.ntpMode) {
                    Text(tr("don't change")).tag(BatchModel.NTPMode.unchanged)
                    Text(tr("off")).tag(BatchModel.NTPMode.off)
                    Text(tr("servers via DHCP")).tag(BatchModel.NTPMode.dhcp)
                    Text(tr("these servers")).tag(BatchModel.NTPMode.servers)
                }
                if b.ntpMode == .servers {
                    TextField(tr("NTP servers (comma-separated)"), text: $b.ntpServers)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Note(text: tr("Addresses and host names can still be changed individually here. Problems are checked again after every change."))
            Table($b.assignments) {
                TableColumn(tr("Device")) { $a in Text(label(a.device)) }
                TableColumn(tr("Current IP")) { $a in Text(a.device.ip).monospacedDigit() }
                TableColumn(tr("New IP")) { $a in
                    TextField(tr("New IP"), text: $a.ip).labelsHidden().monospacedDigit().onSubmit { b.recheck() }
                        .disabled(!b.settings.setNetwork || b.settings.dhcp)
                }
                TableColumn(tr("Host name")) { $a in
                    TextField(tr("Host name"), text: $a.hostname).labelsHidden().onSubmit { b.recheck() }
                }
                TableColumn(tr("Note")) { $a in
                    if a.ok {
                        CellLabel(text: tr("Ready"), icon: "checkmark.circle.fill", tint: .green, secondary: true)
                    } else {
                        CellLabel(text: a.problems.joined(separator: "; "), icon: "exclamationmark.triangle.fill", tint: .orange)
                            .help(a.problems.joined(separator: "\n"))
                    }
                }
                .width(min: 160, ideal: 240)
            }
            .onChange(of: b.assignments.map(\.ip) + b.assignments.map(\.hostname)) { b.recheck() }
            Text(tr("Set on every device:") + " " + summary).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var summary: String {
        let s = b.settings
        var parts: [String] = []
        if s.initPassword { parts.append(tr("initial password in factory state") + (s.setup.isEmpty ? "" : " (\(s.setup.summary))")) }
        if s.setNetwork { parts.append(s.dhcp ? tr("IPv4 via DHCP") : tr(format: "static IPv4 /%d, gateway %@", s.prefix, s.gateway.isEmpty ? "–" : s.gateway)) }
        if !s.dns.isEmpty { parts.append("DNS " + s.dns.joined(separator: ", ")) }
        if !s.timeZone.isEmpty { parts.append(tr("time zone") + " " + s.timeZone) }
        if s.setNTP { parts.append("NTP " + describeNTP(s.ntp)) }
        parts.append(tr("host name as in the table (if given)"))
        return parts.joined(separator: " · ")
    }

    private var run: some View {
        List(b.assignments) { a in
            HStack {
                Group {
                    if b.failed.contains(a.id) {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                    } else if b.done.contains(a.id) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    } else if b.progress[a.id] == tr("waiting") {
                        Image(systemName: "circle.dotted").foregroundStyle(.tertiary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: 18)
                VStack(alignment: .leading) {
                    Text(label(a.device))
                    Text("\(a.device.ip) → \(a.ip.isEmpty ? a.device.ip : a.ip) · \(b.progress[a.id] ?? "")")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack {
            if b.running { ProgressView().controlSize(.small) }
            Spacer()
            switch b.step {
            case .settings:
                Button(tr("Cancel"), role: .cancel) { app.batch = nil }.keyboardShortcut(.cancelAction)
                Button(tr("Next")) { Task { await b.next() } }.keyboardShortcut(.defaultAction)
            case .preview:
                Button(tr("Cancel"), role: .cancel) { app.batch = nil }.keyboardShortcut(.cancelAction)
                Button(tr("Back")) { b.step = .settings }
                Button(tr("Configure")) {
                    b.start(httpsOnly: model.httpsOnly) { model.rescan() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(b.assignments.contains { !$0.ok })
            case .run:
                if b.running {
                    Button(tr("Stop")) { b.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Button(tr("Save Log…")) { b.saveLog() }
                    Button(tr("Close")) { app.batch = nil }.keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}
extension BatchModel: Identifiable {}
