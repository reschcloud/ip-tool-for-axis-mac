// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AxisCore
import SwiftUI

// Dialogs for initial password, network and date & time.
// Reference: Linux cmd/ip-tool-for-axis/actions.go (passwordAction, changePassword, networkDialog,
// timeDialog) and setup.go (commissioning)

/// A dialog: one grouped form (title, the caller's sections, error) and the Cancel/confirm row
/// on the same inset grid. The confirm button runs `action` and shows its error.
struct ConfigSheet<Content: View>: View {
    let title: String
    var subtitle: String?
    let applyTitle: String
    var canApply = true
    var width: CGFloat = 480
    let cancel: () -> Void
    let action: () async throws -> Void
    @ViewBuilder let content: Content

    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    content
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline).foregroundStyle(.primary)
                        if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    .textCase(nil)
                    .padding(.bottom, 4)
                }
                if let error {
                    Section {
                        Label {
                            Text(error).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
            .disabled(busy)
            DialogButtons(busy: busy, applyTitle: applyTitle, canApply: canApply, cancel: cancel, apply: run)
        }
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .sheetSizing()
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

/// Cancel and confirm at the bottom trailing edge (macOS convention).
struct DialogButtons: View {
    var busy = false
    let applyTitle: String
    var canApply = true
    var destructive = false
    let cancel: () -> Void
    let apply: () -> Void

    var body: some View {
        HStack {
            if busy { ProgressView().controlSize(.small) }
            Spacer()
            Button(tr("Cancel"), role: .cancel, action: cancel)
                .keyboardShortcut(.cancelAction)
            Button(applyTitle, role: destructive ? .destructive : nil, action: apply)
                .keyboardShortcut(destructive ? nil : .defaultAction)
                .disabled(busy || !canApply)
        }
        .padding([.horizontal, .bottom], 20)
        .padding(.top, 4)
    }
}

extension View {
    /// Form-sized sheets on macOS 15+; the fixed width does it before.
    func sheetSizing(page: Bool = false) -> some View {
        modifier(SheetSizing(page: page))
    }
}

private struct SheetSizing: ViewModifier {
    let page: Bool
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            if page { content.presentationSizing(.page) } else { content.presentationSizing(.form) }
        } else {
            content
        }
    }
}

/// Explanatory text (section footers, notes). A warning gets a colored glyph, the text stays
/// secondary so that it stays readable.
struct Note: View {
    let text: String
    var warning = false

    var body: some View {
        if warning {
            Label {
                Text(text)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The password would be sent unencrypted.
struct HTTPWarning: View {
    var body: some View {
        Note(text: tr("This device is only reachable via HTTP. The password is sent unencrypted and can be read on the local network."),
             warning: true)
    }
}

/// Inline hint while the repeated password differs.
struct PasswordMismatch: View {
    let password: String
    let repeated: String

    var body: some View {
        if !repeated.isEmpty && repeated != password {
            Label {
                Text(tr("Passwords do not match"))
            } icon: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Password

struct PasswordSheet: View {
    @Environment(DeviceList.self) private var model
    let request: PasswordRequest
    @State private var user = "root"
    @State private var password = ""
    @State private var repeated = ""
    @State private var frequency: Int
    @State private var mount: Mount?
    @State private var ipv6: Bool

    init(request: PasswordRequest) {
        self.request = request
        _frequency = State(initialValue: request.setup.powerFrequency)
        _mount = State(initialValue: request.setup.mount)
        _ipv6 = State(initialValue: request.setup.ipv6 ?? true)
    }

    var body: some View {
        ConfigSheet(title: tr("Set Password"), subtitle: request.title, applyTitle: tr("Set Password"),
                    canApply: !password.isEmpty && password == repeated, cancel: { model.passwordRequest = nil }) {
            try await model.setInitialPassword(request, user: user, password: password, repeated: repeated,
                                               setup: InitialSetup(powerFrequency: frequency, mount: mount, ipv6: ipv6))
        } content: {
            Group {
                TextField(tr("User name"), text: $user)
                SecureField(tr("Password"), text: $password)
                SecureField(tr("Repeat password"), text: $repeated)
                PasswordMismatch(password: password, repeated: repeated)
                Note(text: tr("Creates the first administrator on a device in factory state. From AXIS OS 10 on, a user name other than “root” is possible."))
                if request.unencrypted { HTTPWarning() }
            }
            Section {
                Picker(tr("Power line frequency"), selection: $frequency) {
                    Text("50 Hz").tag(50)
                    Text("60 Hz").tag(60)
                    Text(tr("don't change")).tag(0)
                }
                Picker(tr("Mounting position"), selection: $mount) {
                    ForEach(Mount.allCases, id: \.self) { Text($0.label).tag(Mount?.some($0)) }
                    Text(tr("don't change")).tag(Mount?.none)
                }
                Toggle(tr("Enable IPv6"), isOn: $ipv6)
            } header: {
                Text(tr("Commissioning"))
            } footer: {
                Note(text: tr("The power line frequency prevents flicker under artificial light. IPv6 is recommended."))
            }
        }
    }
}

struct ChangePasswordSheet: View {
    @Environment(DeviceList.self) private var model
    let request: ChangePasswordRequest
    @State private var user: String
    @State private var password = ""
    @State private var repeated = ""

    init(request: ChangePasswordRequest) {
        self.request = request
        _user = State(initialValue: request.user)
    }

    var body: some View {
        ConfigSheet(title: tr("Change Password"), subtitle: request.title, applyTitle: tr("Change Password"),
                    canApply: !password.isEmpty && password == repeated, cancel: { model.changePasswordRequest = nil }) {
            try await model.changePassword(request, user: user, password: password, repeated: repeated)
        } content: {
            TextField(tr("User name"), text: $user)
            SecureField(tr("New password"), text: $password)
            SecureField(tr("Repeat password"), text: $repeated)
            PasswordMismatch(password: password, repeated: repeated)
            Note(text: tr("Changes the password of an existing user. Administrator rights are required."))
            if request.unencrypted { HTTPWarning() }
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
    @State private var ipv6: Bool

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
        _ipv6 = State(initialValue: c.ipv6 ?? false)
    }

    var body: some View {
        ConfigSheet(title: tr("Network"), subtitle: request.title, applyTitle: tr("Apply"),
                    cancel: { model.networkRequest = nil }) {
            try await model.applyNetwork(request, try config())
        } content: {
            Picker(tr("Configure IPv4"), selection: $dhcp) {
                Text(tr("Using DHCP")).tag(true)
                Text(tr("Manually")).tag(false)
            }
            Group {
                TextField(tr("IP address"), text: $address)
                TextField(tr("Subnet mask / prefix"), text: $mask)
                TextField(tr("Default gateway"), text: $gateway)
            }
            .font(.body.monospacedDigit())
            .disabled(dhcp)
            Section {
                Toggle(tr("Enable IPv6"), isOn: $ipv6)
                    .disabled(request.config.ipv6 == nil)
            } header: {
                Text("IPv6")
            } footer: {
                Note(text: request.config.ipv6 == nil ? tr("This firmware doesn't offer the setting")
                     : tr("Lets clients reach the camera via IPv6 (recommended)"))
            }
            Section(tr("Host name")) {
                Toggle(tr("Host name via DHCP"), isOn: $hostnameFromDHCP)
                TextField(tr("Host name"), text: $hostname).disabled(hostnameFromDHCP)
            }
            Section {
                Toggle(tr("DNS servers via DHCP"), isOn: $dnsFromDHCP)
                Group {
                    TextField(tr("DNS server 1"), text: $dns1)
                    TextField(tr("DNS server 2"), text: $dns2)
                }
                .font(.body.monospacedDigit())
                .disabled(dnsFromDHCP)
            } header: {
                Text("DNS")
            } footer: {
                if request.config.legacy { Note(text: tr("Older firmware: configuration via param.cgi")) }
            }
        }
    }

    private func config() throws -> NetworkConfig {
        var n = request.config
        n.dhcp = dhcp
        n.hostnameFromDHCP = hostnameFromDHCP
        n.hostname = hostname.trimmingCharacters(in: .whitespaces)
        n.dnsFromDHCP = dnsFromDHCP
        if request.config.ipv6 != nil { n.ipv6 = ipv6 }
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
        ConfigSheet(title: tr("Date & Time"), subtitle: request.title, applyTitle: tr("Apply"),
                    canApply: validTimeZone, cancel: { model.timeRequest = nil }) {
            var n = request.ntp
            n.enabled = ntpOn
            n.fromDHCP = ntpDHCP
            n.servers = [ntp1, ntp2].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            try await model.applyTime(request, timeZone: timeZone, ntp: n, syncNow: setClock)
        } content: {
            TimeZoneField(text: $timeZone)
            if !validTimeZone { Note(text: tr("Unknown time zone"), warning: true) }
            Section {
                if let error = request.ntpError {
                    Note(text: tr(format: "NTP settings could not be read: %@", error))
                } else {
                    Toggle(tr("Synchronize the clock via NTP"), isOn: $ntpOn)
                    Toggle(tr("Obtain NTP servers via DHCP"), isOn: $ntpDHCP).disabled(!ntpOn)
                    TextField(tr("NTP server 1"), text: $ntp1).disabled(!ntpOn || ntpDHCP)
                    TextField(tr("NTP server 2"), text: $ntp2).disabled(!ntpOn || ntpDHCP)
                }
            } header: {
                Text(tr("Time synchronization (NTP)"))
            } footer: {
                if ntpUsable && !ntpInfo.isEmpty { Note(text: ntpInfo) }
            }
            Section {
                Toggle(tr("Set the clock from this Mac now"), isOn: $setClock)
                    .disabled(ntpUsable && ntpOn)
            } footer: {
                Note(text: tr("Only useful without NTP"))
            }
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

/// Time zone entry with completions from the known IANA names (macOS 15+).
struct TimeZoneField: View {
    @Binding var text: String

    var body: some View {
        let field = TextField(tr("Time zone"), text: $text, prompt: Text("Europe/Vienna"))
        if #available(macOS 15, *) {
            field.textInputSuggestions {
                ForEach(matches, id: \.self) { Text($0).textInputCompletion($0) }
            }
        } else {
            field
        }
    }

    private var matches: [String] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty, TimeZone(identifier: text) == nil else { return [] }
        return Array(TimeZone.knownTimeZoneIdentifiers.filter { $0.lowercased().contains(q) }.prefix(20))
    }
}
