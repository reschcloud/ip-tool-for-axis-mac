// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AxisCore
import SwiftUI

// Dialogs for initial password, network and date & time.
// Reference: Linux cmd/ip-tool-for-axis/actions.go (onPassword, networkDialog, timeDialog)

/// Title, content, error line and Cancel/Apply buttons; Apply runs `action` and shows its error.
struct ConfigSheet<Content: View>: View {
    let title: String
    let applyTitle: String
    var canApply = true
    let cancel: () -> Void
    let action: () async throws -> Void
    @ViewBuilder let content: Content

    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(tr("Cancel"), role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(applyTitle) { run() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || !canApply)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func run() {
        busy = true
        error = nil
        Task {
            do {
                try await action()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

/// Explanatory text below a form.
struct Note: View {
    let text: String
    var warning = false

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(warning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Initial password

struct PasswordSheet: View {
    @Environment(DeviceList.self) private var model
    let request: PasswordRequest
    @State private var user = "root"
    @State private var password = ""
    @State private var repeated = ""

    var body: some View {
        if request.alreadySetUp {
            VStack(alignment: .leading, spacing: 12) {
                Text(tr(format: "Password – %@", request.title)).font(.headline)
                Note(text: tr("This device already has a user. To change the password, use the web interface or reset the device."))
                HStack {
                    Spacer()
                    Button(tr("Close")) { model.passwordRequest = nil }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 480)
        } else {
            ConfigSheet(title: tr(format: "Password – %@", request.title), applyTitle: tr("Set"),
                        canApply: !password.isEmpty, cancel: { model.passwordRequest = nil }) {
                try await model.setInitialPassword(request, user: user, password: password, repeated: repeated)
            } content: {
                Note(text: tr("Creates the first administrator on a device in factory state. From AXIS OS 10 on, a user name other than “root” is possible."))
                if request.unencrypted {
                    Note(text: tr("⚠ This device is only reachable via HTTP. The password is sent unencrypted and can be read on the local network."),
                         warning: true)
                }
                Form {
                    TextField(tr("User name"), text: $user)
                    SecureField(tr("Password"), text: $password)
                    SecureField(tr("Repeat password"), text: $repeated)
                }
            }
        }
    }
}

// MARK: - Network

struct NetworkSheet: View {
    @Environment(DeviceList.self) private var model
    let request: NetworkRequest
    @State private var dhcp: Bool
    @State private var address: String
    @State private var mask: String
    @State private var gateway: String
    @State private var hostnameFromDHCP: Bool
    @State private var hostname: String
    @State private var dnsFromDHCP: Bool
    @State private var dns1: String
    @State private var dns2: String

    init(request: NetworkRequest) {
        self.request = request
        let c = request.config
        _dhcp = State(initialValue: c.dhcp)
        _address = State(initialValue: c.address)
        _mask = State(initialValue: prefixToMask(c.prefix))
        _gateway = State(initialValue: c.gateway)
        _hostnameFromDHCP = State(initialValue: c.hostnameFromDHCP)
        _hostname = State(initialValue: c.hostname)
        _dnsFromDHCP = State(initialValue: c.dnsFromDHCP)
        _dns1 = State(initialValue: c.dns.first ?? "")
        _dns2 = State(initialValue: c.dns.dropFirst().first ?? "")
    }

    var body: some View {
        ConfigSheet(title: tr(format: "Network – %@", request.title), applyTitle: tr("Apply"),
                    cancel: { model.networkRequest = nil }) {
            try await model.applyNetwork(request, try config())
        } content: {
            Form {
                Section("IPv4") {
                    Toggle(tr("Obtain IPv4 via DHCP"), isOn: $dhcp)
                    TextField(tr("IP address"), text: $address).disabled(dhcp)
                    TextField(tr("Subnet mask / prefix"), text: $mask).disabled(dhcp)
                    TextField(tr("Default gateway"), text: $gateway).disabled(dhcp)
                }
                Section(tr("Host name")) {
                    Toggle(tr("Host name via DHCP"), isOn: $hostnameFromDHCP)
                    TextField(tr("Host name"), text: $hostname).disabled(hostnameFromDHCP)
                }
                Section("DNS") {
                    Toggle(tr("DNS servers via DHCP"), isOn: $dnsFromDHCP)
                    TextField(tr("DNS server 1"), text: $dns1).disabled(dnsFromDHCP)
                    TextField(tr("DNS server 2"), text: $dns2).disabled(dnsFromDHCP)
                }
            }
            .formStyle(.grouped)
            if request.config.legacy {
                Note(text: tr("Older firmware: configuration via param.cgi"))
            }
        }
    }

    private func config() throws -> NetworkConfig {
        var n = request.config
        n.dhcp = dhcp
        n.hostnameFromDHCP = hostnameFromDHCP
        n.hostname = hostname.trimmingCharacters(in: .whitespaces)
        n.dnsFromDHCP = dnsFromDHCP
        n.dns = dnsFromDHCP ? [] : [dns1, dns2].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !dhcp {
            n.address = address.trimmingCharacters(in: .whitespaces)
            n.gateway = gateway.trimmingCharacters(in: .whitespaces)
            n.prefix = try parsePrefix(mask)
        }
        return n
    }
}

// MARK: - Date & time

struct TimeSheet: View {
    @Environment(DeviceList.self) private var model
    let request: TimeRequest
    @State private var timeZone: String
    @State private var ntpOn: Bool
    @State private var ntpDHCP: Bool
    @State private var ntp1: String
    @State private var ntp2: String
    @State private var setClock: Bool

    init(request: TimeRequest) {
        self.request = request
        let n = request.ntp
        _timeZone = State(initialValue: request.timeZone)
        _ntpOn = State(initialValue: n.enabled)
        _ntpDHCP = State(initialValue: n.fromDHCP)
        _ntp1 = State(initialValue: n.servers.first ?? (n.enabled ? "" : "pool.ntp.org"))
        _ntp2 = State(initialValue: n.servers.dropFirst().first ?? "")
        _setClock = State(initialValue: !n.enabled)
    }

    private var ntpUsable: Bool { request.ntpError == nil }
    private var validTimeZone: Bool { TimeZone(identifier: timeZone.trimmingCharacters(in: .whitespaces)) != nil }

    var body: some View {
        ConfigSheet(title: tr(format: "Date & Time – %@", request.title), applyTitle: tr("Apply"),
                    canApply: validTimeZone, cancel: { model.timeRequest = nil }) {
            var n = request.ntp
            n.enabled = ntpOn
            n.fromDHCP = ntpDHCP
            n.servers = [ntp1, ntp2].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            try await model.applyTime(request, timeZone: timeZone, ntp: n, syncNow: setClock)
        } content: {
            Form {
                Section(tr("Time zone")) {
                    TextField(tr("Time zone (IANA, e.g. Europe/Vienna)"), text: $timeZone)
                    if !validTimeZone {
                        Note(text: tr("Unknown time zone"), warning: true)
                    }
                }
                Section(tr("Time synchronization (NTP)")) {
                    if let error = request.ntpError {
                        Note(text: tr(format: "NTP settings could not be read: %@", error))
                    } else {
                        Toggle(tr("Synchronize the clock via NTP"), isOn: $ntpOn)
                        Toggle(tr("Obtain NTP servers via DHCP"), isOn: $ntpDHCP).disabled(!ntpOn)
                        TextField(tr("NTP server 1"), text: $ntp1).disabled(!ntpOn || ntpDHCP)
                        TextField(tr("NTP server 2"), text: $ntp2).disabled(!ntpOn || ntpDHCP)
                        if !ntpInfo.isEmpty { Note(text: ntpInfo) }
                    }
                }
                Section(tr("Manual")) {
                    Toggle(tr("Set the clock from this Mac now"), isOn: $setClock)
                        .disabled(ntpUsable && ntpOn)
                    Note(text: tr("Only useful without NTP"))
                }
            }
            .formStyle(.grouped)
        }
    }

    private var ntpInfo: String {
        let n = request.ntp
        var lines: [String] = []
        if n.enabled && !n.active.isEmpty {
            lines.append(tr(format: "Servers in use: %@", n.active.joined(separator: ", ")))
        }
        if n.enabled, let synced = n.synced {
            lines.append(synced ? tr("The clock is synchronized.") : tr("The clock is not synchronized yet."))
        }
        if n.legacy { lines.append(tr("Older firmware: only one NTP server via param.cgi.")) }
        return lines.joined(separator: "\n")
    }
}
