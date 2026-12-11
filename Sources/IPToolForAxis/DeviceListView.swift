// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import AxisCore
import SwiftUI

struct DeviceListView: View {
    @Environment(DeviceList.self) private var model
    @State private var search = ""
    @State private var sortOrder = [KeyPathComparator(\AxisDevice.ipSortKey)]

    private var rows: [AxisDevice] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let all = model.devices.filter { d in
            q.isEmpty || [d.name, d.hostname, d.ip, d.serial, d.model, d.firmware, model.status(d).label]
                .contains { $0.localizedCaseInsensitiveContains(q) }
        }
        return all.sorted(using: sortOrder)
    }

    var body: some View {
        @Bindable var model = model
        Table(rows, selection: $model.selection, sortOrder: $sortOrder) {
            TableColumn(tr("Name"), value: \.name)
            TableColumn(tr("Host name"), value: \.hostname)
            TableColumn(tr("IP address"), value: \.ipSortKey) { d in
                Text(d.ip).monospacedDigit()
            }
            TableColumn(tr("Serial number"), value: \.serial) { d in
                Text(d.serial).monospaced()
            }
            TableColumn(tr("Model"), value: \.model)
            TableColumn(tr("Firmware"), value: \.firmware)
            TableColumn(tr("Connection"), value: \.connection) { d in
                ConnectionCell(device: d)
            }
            .width(min: 70, ideal: 80)
            TableColumn(tr("Status"), value: \.statusSortKey) { d in
                StatusCell(device: d)
            }
            .width(min: 130, ideal: 170)
        }
        .contextMenu(forSelectionType: String.self) { keys in
            if keys.count == 1, let d = keys.first.flatMap({ model.registry[$0] }) {
                if d.online && d.needsSetup != true {
                    Button(tr("Log In …")) { model.requestLogin(d.key) }
                }
                if d.online && d.needsSetup == true {
                    Button(tr("Set Password …")) { model.requestPassword(d.key) }
                }
                Button(tr("Network …")) { Task { await model.open(.network, d.key) } }
                    .disabled(!d.online)
                Button(tr("Date & Time …")) { Task { await model.open(.dateTime, d.key) } }
                    .disabled(!d.online)
                Button(tr("Open in Browser")) { openInBrowser(d) }
                    .disabled(!d.online)
                Divider()
                Button(tr("Copy IP Address")) { copy(d.ip) }
                Button(tr("Copy Serial Number")) { copy(d.serial) }
                Button(tr("Copy Details")) { copy(details(d)) }
            }
        } primaryAction: { keys in
            if keys.count == 1, let d = keys.first.flatMap({ model.registry[$0] }), d.online { openInBrowser(d) }
        }
        .overlay {
            if model.devices.isEmpty {
                if model.searching {
                    ContentUnavailableView {
                        Label(tr("Searching for devices …"), systemImage: "magnifyingglass")
                    } description: {
                        Text(tr("Bonjour and SSDP only find devices on this network segment."))
                    }
                } else {
                    ContentUnavailableView {
                        Label(tr("No devices found"), systemImage: "video.slash")
                    } description: {
                        Text(tr("Bonjour and SSDP only find devices on this network segment."))
                    } actions: {
                        Button(tr("Refresh")) { model.refresh() }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: tr("Filter by name, IP, serial number …"))
        .toolbar {
            ToolbarItemGroup {
                let usable = model.selectedDevice?.online == true
                Button { model.openSelected(.setPassword) } label: {
                    Label(tr("Set Password …"), systemImage: "person.badge.key")
                }
                .help(tr("Set Password …"))
                .disabled(model.selectedDevice.map { $0.online && $0.needsSetup == true } != true)
                Button { model.openSelected(.network) } label: {
                    Label(tr("Network …"), systemImage: "network")
                }
                .help(tr("Network …"))
                .disabled(!usable)
                Button { model.openSelected(.dateTime) } label: {
                    Label(tr("Date & Time …"), systemImage: "clock")
                }
                .help(tr("Date & Time …"))
                .disabled(!usable)
                Button { model.selectedDevice.map(openInBrowser) } label: {
                    Label(tr("Open in Browser"), systemImage: "safari")
                }
                .help(tr("Open in Browser"))
                .disabled(model.selectedDevice?.online != true)
                Button { model.refresh() } label: {
                    if model.searching {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(tr("Refresh"), systemImage: "arrow.clockwise")
                    }
                }
                .help(tr("Refresh"))
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StatusBar()
        }
        .sheet(item: $model.loginRequest) { req in
            LoginSheet(request: req)
        }
        .sheet(item: $model.passwordRequest) { req in
            PasswordSheet(request: req)
        }
        .sheet(item: $model.networkRequest) { req in
            NetworkSheet(request: req)
        }
        .sheet(item: $model.timeRequest) { req in
            TimeSheet(request: req)
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    private func details(_ d: AxisDevice) -> String {
        formatFields([(tr("Name"), d.name), (tr("Host name"), d.hostname), (tr("IP address"), d.ip),
                      (tr("Serial number"), d.serial), (tr("Model"), d.model), (tr("Firmware"), d.firmware),
                      (tr("Connection"), d.connection), (tr("Status"), model.status(d).label)])
    }
}

extension AxisDevice: Identifiable {
    public var id: String { key }
    /// Sort key for the status column (without the “HTTPS only” setting).
    var statusSortKey: Int { DeviceStatus.allCases.firstIndex(of: status()) ?? 0 }
}

/// Device count and the latest notice.
struct StatusBar: View {
    @Environment(DeviceList.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            let n = model.devices.count
            Text(n == 1 ? tr("1 device") : tr(format: "%d devices", n))
                .foregroundStyle(.secondary)
            Spacer()
            if let notice = model.notice {
                Text(notice.text)
                    .lineLimit(2)
                    .transition(.opacity)
                    .task(id: notice.id) {
                        try? await Task.sleep(for: .seconds(6))
                        withAnimation { model.dismissNotice(notice) }
                    }
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .animation(.default, value: model.notice)
    }
}

struct ConnectionCell: View {
    let device: AxisDevice

    var body: some View {
        switch device.https {
        case true?:
            Label("HTTPS", systemImage: "lock.fill")
                .help(tr("Encrypted (certificate is not verified)"))
        case false?:
            Label("HTTP", systemImage: "lock.open")
                .foregroundStyle(.orange)
                .help(tr("Unencrypted – the device does not offer HTTPS"))
        case nil:
            Text("")
        }
    }
}

struct StatusCell: View {
    @Environment(DeviceList.self) private var model
    let device: AxisDevice

    var body: some View {
        if model.isBusy(device) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(model.checkingLogin.contains(device.key) ? tr("Checking login …") : tr("Querying …"))
                    .foregroundStyle(.secondary)
            }
        } else if model.canClickStatus(device) {
            Button { model.statusClicked(device.key) } label: { content }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
        } else {
            content
        }
    }

    private var status: DeviceStatus { model.status(device) }

    private var content: some View {
        Label(status.label, systemImage: icon)
            .foregroundStyle(color)
            .help(tooltip)
    }

    private var icon: String {
        switch status {
        case .offline: "circle.dashed"
        case .noHTTPS: "lock.slash"
        case .noPassword: "exclamationmark.triangle.fill"
        case .wrongPassword: "key.slash"
        case .linkLocal: "exclamationmark.triangle"
        case .loggedIn: "checkmark.circle.fill"
        case .notLoggedIn: "key"
        }
    }

    private var color: Color {
        switch status {
        case .offline: .secondary
        case .noHTTPS, .noPassword, .linkLocal: .orange
        case .wrongPassword: .red
        case .loggedIn: .green
        case .notLoggedIn: .primary
        }
    }

    private var tooltip: String {
        switch status {
        case .wrongPassword:
            tr("User name or password rejected (or no administrator rights) – click to log in again")
        case .loggedIn:
            tr("Credentials checked")
        case .notLoggedIn:
            tr("The device is set up, password not entered yet – click to log in")
                + (device.isLocked ? "\n" + tr("The device only shows firmware and exact model after logging in.") : "")
        case .noPassword:
            tr("No administrator yet – click to set the initial password")
        default:
            ""
        }
    }
}
