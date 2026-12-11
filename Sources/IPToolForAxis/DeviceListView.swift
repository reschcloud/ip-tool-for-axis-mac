// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import AxisCore
import SwiftUI

// Main window. Reference: Linux cmd/ip-tool-for-axis/window.go (columns, render, action bar)

struct DeviceListView: View {
    @Environment(DeviceList.self) private var model
    @Environment(AppState.self) private var app
    @Environment(\.openWindow) private var openWindow
    @State private var search = ""
    @State private var sortOrder = [KeyPathComparator(\AxisDevice.ipSortKey)]

    private var rows: [AxisDevice] {
        model.devices.filter { matches($0, search) }.sorted(using: sortOrder)
    }

    var body: some View {
        @Bindable var model = model
        @Bindable var app = app
        DeviceTable(rows: rows, selection: $model.selection, sortOrder: $sortOrder)
            .overlay { emptyState }
            .searchable(text: $search, placement: .toolbar, prompt: searchPrompt)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom, spacing: 0) { StatusBar() }
            .sheet(item: $model.loginRequest) { LoginSheet(request: $0) }
            .sheet(item: $model.passwordRequest) { PasswordSheet(request: $0) }
            .sheet(item: $model.changePasswordRequest) { ChangePasswordSheet(request: $0) }
            .sheet(item: $model.networkRequest) { NetworkSheet(request: $0) }
            .sheet(item: $model.timeRequest) { TimeSheet(request: $0) }
            .sheet(item: $model.subnetHint) { SubnetHintSheet(hint: $0) }
            .sheet(item: $model.confirmation) { ConfirmationSheet(confirmation: $0) }
            .sheet(isPresented: $app.showManual) { ManualSheet() }
            .sheet(isPresented: $app.showAbout) { AboutSheet() }
            .sheet(item: $app.batch) { BatchSheet(b: $0) }
            .sheet(item: $app.firmware) { FirmwareSheet(fw: $0) }
            .alert(tr(format: "Version %@ is available", app.updateTag), isPresented: $app.showUpdateDialog) {
                Button(tr("Release Notes")) { NSWorkspace.shared.open(AppUpdate.releaseURL(app.updateTag)) }
                Button(tr("Don't Show Again for This Version")) { app.dismissUpdate() }
                Button(tr("Close"), role: .cancel) {}
            } message: {
                Text(tr(format: "You are using version %@. Download the new version from the release page and replace the app in the Applications folder; your settings stay.", AppVersion.string))
            }
            .onChange(of: app.updateNotice) { _, n in
                if let n { model.show(n); app.updateNotice = nil }
            }
            .onChange(of: app.liveViewKey) { _, key in
                if key != nil { openWindow(id: "liveview") }
            }
    }

    @ViewBuilder private var emptyState: some View {
        if model.devices.isEmpty {
            ContentUnavailableView {
                Label(tr("Searching for Axis devices …"), systemImage: "video")
            } description: {
                Text(tr("Devices on the local network are found via Bonjour/mDNS and SSDP. Cameras in other networks can be added manually."))
            } actions: {
                Button(tr("Add Cameras Manually …")) { app.showManual = true }
            }
        } else if rows.isEmpty {
            ContentUnavailableView {
                Label(tr("No devices match the filter"), systemImage: "magnifyingglass")
            } description: {
                Text(tr("Change the search text or clear the filter to see all devices."))
            } actions: {
                Button(tr("Clear Filter")) { search = "" }
            }
        }
    }

    private var searchPrompt: String {
        let n = model.devices.count
        let shown = rows.count
        switch n {
        case 0: return tr("Filter by model, serial number, host name, IP …")
        case 1: return tr("1 device – filter …")
        default:
            return shown > 0 && shown < n ? tr(format: "%d of %d devices – filter …", shown, n)
                : tr(format: "%d devices – filter …", n)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.rescan() } label: { Label(tr("Search Again"), systemImage: "arrow.clockwise") }
                .help(tr("Search again (⌘R)"))
            Button { app.showManual = true } label: { Label(tr("Add Cameras"), systemImage: "plus") }
                .help(tr("Add cameras manually"))
            LiveIndicator()
        }
        ToolbarItemGroup(placement: .primaryAction) {
            ActionButton(action: .browser, title: tr("Open Website"), icon: "safari")
            ActionButton(action: .preview, title: tr("Live View"), icon: "video")
            ActionButton(action: .identify, title: tr("Identify"), icon: "light.beacon.max")
            ActionButton(action: .setPassword, title: passwordTitle(model.selectedDevice), icon: "key")
            ActionButton(action: .network, title: tr("Network"), icon: "network")
            ActionButton(action: .dateTime, title: tr("Date & Time"), icon: "clock")
            Button { app.openFirmware(model) } label: {
                Label(tr("Firmware"), systemImage: "arrow.down.circle")
            }
            .help(tr("Compare with axis.com and update the firmware"))
            .disabled(model.selectedDevices.filter(\.online).isEmpty)
            Button { app.openBatch(model) } label: {
                Label(tr("Configure Multiple"), systemImage: "list.bullet.rectangle")
            }
            .help(tr("Configure several devices at once (select at least two)"))
            .disabled(model.selectedDevices.filter(\.online).count < 2)
            if !app.updateTag.isEmpty {
                Button { app.showUpdate() } label: {
                    Label(tr("Update Available"), systemImage: "arrow.up.circle.fill")
                }
                .help(tr(format: "Version %@ of IP Tool for AXIS is available", app.updateTag))
            }
        }
    }
}

/// The filter predicate.
func matches(_ d: AxisDevice, _ query: String) -> Bool {
    let q = query.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return true }
    return [d.model, d.serial, d.hostname, d.ip, d.ipv4, d.preferredIPv6, d.iface, d.firmware, d.name,
            d.status().label, d.connection, routeText(d)]
        .contains { $0.localizedCaseInsensitiveContains(q) }
}

/// A toolbar button for one device action; a lock in the help text shows that it asks for a
/// login first.
struct ActionButton: View {
    @Environment(DeviceList.self) private var model
    let action: DeviceAction
    let title: String
    let icon: String

    var body: some View {
        let d = model.selectedDevice
        let locked = d.map { model.requiresLogin($0) && !action.worksWithoutLogin } ?? false
        Button {
            if let key = d?.key { Task { await model.open(action, key) } }
        } label: {
            // The function's icon stays; a small lock shows that a login comes first
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon)
                    .overlay(alignment: .bottomTrailing) {
                        if locked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8, weight: .bold))
                                .padding(1.5)
                                .background(.background, in: Circle())
                                .offset(x: 5, y: 4)
                        }
                    }
            }
        }
        .help(locked ? (action == .setPassword ? tr("Log in required – then the password can be changed")
                                               : tr("Log in required – click to log in")) : help)
        .disabled(!(d.map { $0.online && !$0.ip.isEmpty } ?? false) && !(d.map { model.status($0) == .noRoute } ?? false))
    }

    private var help: String {
        switch action {
        case .browser: tr("Opens the web interface – log in there if required")
        case .preview: tr("Tries anonymous access; asks for a login only if the camera requires it")
        case .identify: tr(format: "Flashes the status LED for %d s (some models also play a sound)",
                           Int(Identify.duration.components.seconds))
        case .setPassword: model.selectedDevice?.canCreateUser == false
            ? tr("Change the password of a user") : tr("Create the first administrator (factory state)")
        default: title
        }
    }
}

/// “Monitoring” indicator: discovery keeps running in the background.
struct LiveIndicator: View {
    @Environment(DeviceList.self) private var model

    var body: some View {
        if model.running {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(tr("Monitoring")).foregroundStyle(.secondary)
            }
            .help(tooltip)
        }
    }

    private var tooltip: String {
        var tip = tr(format: "Devices are monitored continuously: ping every %d s, query every %d s. Offline after %d s without a reply (%d s if the device never answers pings).",
                     2, 10, Int(Monitoring.maxAge), Int(Monitoring.maxAgeNoPing))
        if let t = model.lastReply {
            tip += "\n" + tr(format: "Last reply: %@", t.formatted(date: .omitted, time: .standard))
        }
        return tip
    }
}

/// Device count and the latest notice.
struct StatusBar: View {
    @Environment(DeviceList.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            let n = model.devices.count
            Text(n == 1 ? tr("1 device") : tr(format: "%d devices", n))
                .foregroundStyle(.secondary)
            if !model.selection.isEmpty && model.selection.count > 1 {
                Text(tr(format: "%d selected", model.selection.count)).foregroundStyle(.secondary)
            }
            Spacer()
            if let notice = model.notice {
                Text(notice.text)
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .transition(.opacity)
                    .task(id: notice.id) {
                        try? await Task.sleep(for: .seconds(notice.seconds))
                        withAnimation { model.dismissNotice(notice) }
                    }
                if let title = notice.actionTitle {
                    Button(title) { model.noticeAction(notice) }
                        .controlSize(.small)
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

extension AxisDevice: Identifiable {
    public var id: String { key }
}

/// Copies text to the clipboard.
@MainActor
func copyToClipboard(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}
