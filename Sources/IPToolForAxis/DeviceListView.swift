// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Accessibility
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
    /// Nothing found after 15 s: explain what to check instead of “Searching …” forever
    @State private var searchTimedOut = false

    private var rows: [AxisDevice] {
        model.devices.filter { matches($0, search) }.sorted(using: sortOrder)
    }

    var body: some View {
        @Bindable var model = model
        @Bindable var app = app
        DeviceTable(rows: rows, selection: $model.selection, sortOrder: $sortOrder)
            .overlay { emptyState }
            .searchable(text: $search, placement: .toolbar, prompt: tr("Filter"))
            .toolbar(id: "main") { toolbar }
            .modifier(BottomBar { StatusBar(shown: rows.count) })
            .sheet(item: $model.loginRequest) { LoginSheet(request: $0) }
            .sheet(item: $model.passwordRequest) { PasswordSheet(request: $0) }
            .sheet(item: $model.changePasswordRequest) { ChangePasswordSheet(request: $0) }
            .sheet(item: $model.networkRequest) { NetworkSheet(request: $0) }
            .sheet(item: $model.timeRequest) { TimeSheet(request: $0) }
            .sheet(item: $model.subnetHint) { SubnetHintSheet(hint: $0) }
            .sheet(item: Binding(get: { model.confirmation?.kind == .reset ? model.confirmation : nil },
                                 set: { model.confirmation = $0 })) { ResetSheet(confirmation: $0) }
            .confirmationDialog(tr("Restart device?"),
                                isPresented: Binding(get: { model.confirmation?.kind == .restart },
                                                     set: { if !$0 { model.confirmation = nil } }),
                                presenting: model.confirmation) { c in
                Button(tr("Restart")) { Task { await model.open(.restart, c.key) } }
                Button(tr("Cancel"), role: .cancel) {}
            } message: { c in
                Text(tr(format: "%@ (%@) will be restarted. The device is unavailable for about a minute.", c.title, c.address))
            }
            .sheet(isPresented: $app.showManual) { ManualSheet() }
            .sheet(item: $app.batch) { BatchSheet(b: $0) }
            .sheet(item: $app.firmware) { FirmwareSheet(fw: $0) }
            .alert(tr(format: "Version %@ is available", app.updateTag), isPresented: $app.showUpdateDialog) {
                Button(tr("Release Notes")) { NSWorkspace.shared.open(AppUpdate.releaseURL(app.updateTag)) }
                Button(tr("Don't Show Again for This Version")) { app.dismissUpdate() }
                Button(tr("Close"), role: .cancel) {}
            } message: {
                Text(tr(format: "You are using version %@. Download the new version from the release page and replace the app in the Applications folder; your settings stay.", AppVersion.string))
            }
            .alert(model.errorAlert?.title ?? "", isPresented: Binding(get: { model.errorAlert != nil },
                                                                       set: { if !$0 { model.errorAlert = nil } })) {
                Button(tr("OK"), role: .cancel) {}
            } message: {
                Text(model.errorAlert?.message ?? "")
            }
            .alert(tr("Update check failed"), isPresented: Binding(get: { app.updateError != nil },
                                                                   set: { if !$0 { app.updateError = nil } })) {
                Button(tr("OK"), role: .cancel) {}
            } message: {
                Text(app.updateError ?? "")
            }
            .task(id: model.devices.isEmpty) {
                searchTimedOut = false
                guard model.devices.isEmpty else { return }
                try? await Task.sleep(for: .seconds(15))
                searchTimedOut = model.devices.isEmpty
            }
            .onChange(of: app.updateNotice) { _, n in
                if let n { model.show(n); app.updateNotice = nil }
            }
            .onChange(of: app.liveViewRequest) {
                if app.liveViewKey != nil { openWindow(id: "liveview") }
            }
    }

    @ViewBuilder private var emptyState: some View {
        if model.devices.isEmpty && !searchTimedOut {
            ContentUnavailableView {
                Label(tr("Searching for Axis devices…"), systemImage: "video")
            } description: {
                Text(tr("Devices on the local network are found via Bonjour/mDNS and SSDP. Cameras in other networks can be added manually."))
            } actions: {
                ProgressView().controlSize(.small)
            }
        } else if model.devices.isEmpty {
            ContentUnavailableView {
                Label(tr("No Axis devices found"), systemImage: "video.slash")
            } description: {
                Text(tr("Check that this Mac is on the cameras' network and that local network access is allowed in System Settings › Privacy & Security › Local Network. Cameras in other networks can be added manually."))
            } actions: {
                Button(tr("Search Again")) { model.rescan() }.buttonStyle(.borderedProminent)
                Button(tr("Add Cameras Manually…")) { app.showManual = true }
            }
        } else if rows.isEmpty {
            ContentUnavailableView.search(text: search)
        }
    }

    @ToolbarContentBuilder private var toolbar: some CustomizableToolbarContent {
        navigationItems
        deviceItems
        moreItems
    }

    @ToolbarContentBuilder private var navigationItems: some CustomizableToolbarContent {
        ToolbarItem(id: "rescan", placement: .navigation) {
            Button { model.rescan() } label: { Label(tr("Search Again"), systemImage: "arrow.clockwise") }
                .help(tr("Clear the list and search again"))
        }
        ToolbarItem(id: "add", placement: .navigation) {
            Button { app.showManual = true } label: { Label(tr("Add Cameras"), systemImage: "plus") }
                .help(tr("Add cameras manually"))
        }
    }

    @ToolbarContentBuilder private var deviceItems: some CustomizableToolbarContent {
        ToolbarItem(id: "web", placement: .primaryAction) {
            ActionButton(action: .browser, title: tr("Open Website"), icon: "safari")
        }
        ToolbarItem(id: "live", placement: .primaryAction) {
            ActionButton(action: .preview, title: tr("Live View"), icon: "video")
                .id(app.toolbarGeneration)
        }
        ToolbarItem(id: "identify", placement: .primaryAction) {
            ActionButton(action: .identify, title: tr("Identify"), icon: "light.beacon.max")
        }
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
        ToolbarItem(id: "password", placement: .primaryAction) {
            ActionButton(action: .setPassword, title: tr("Set Password"), icon: "key")
        }
        ToolbarItem(id: "network", placement: .primaryAction) {
            ActionButton(action: .network, title: tr("Network"), icon: "network")
        }
        ToolbarItem(id: "time", placement: .primaryAction) {
            ActionButton(action: .dateTime, title: tr("Date & Time"), icon: "clock")
        }
    }

    @ToolbarContentBuilder private var moreItems: some CustomizableToolbarContent {
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
        ToolbarItem(id: "firmware", placement: .primaryAction) {
            Button { app.openFirmware(model) } label: {
                Label(tr("Firmware"), systemImage: "memorychip")
            }
            .help(tr("Compare with axis.com and update the firmware"))
            .disabled(model.selectedDevices.filter(\.online).isEmpty)
        }
        ToolbarItem(id: "batch", placement: .primaryAction) {
            Button { app.openBatch(model) } label: {
                Label(tr("Configure Multiple"), systemImage: "square.stack.3d.up")
            }
            .help(tr("Configure several devices at once (select at least two)"))
            .disabled(model.selectedDevices.filter(\.online).count < 2)
        }
        ToolbarItem(id: "update", placement: .primaryAction) {
            if !app.updateTag.isEmpty {
                Button { app.showUpdate() } label: {
                    Label(tr("Update Available"), systemImage: "arrow.up.circle.fill")
                }
                .modifier(ProminentGlass())
                .help(tr(format: "Version %@ of IP Tool for AXIS is available", app.updateTag))
            }
        }
    }
}

/// The prominent glass button style on macOS 26, the default before.
struct ProminentGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) { content.buttonStyle(.glassProminent) } else { content }
    }
}

/// The bar at the bottom of the window: a system safe-area bar on macOS 26 (Liquid Glass with
/// the scroll edge effect), a divider and bar material before.
struct BottomBar<Bar: View>: ViewModifier {
    @ViewBuilder var bar: () -> Bar

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.safeAreaBar(edge: .bottom, spacing: 0) {
                bar().padding(.horizontal, 12).padding(.vertical, 6)
            }
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    bar().padding(.horizontal, 12).padding(.vertical, 6)
                }
                .background(.bar)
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
        // “Set Password” in factory state, otherwise “Change Password” (asks for the login first)
        let name = action == .setPassword && d?.canCreateUser == false ? tr("Change Password") : title
        Button {
            if let key = d?.key { Task { await model.open(action, key) } }
        } label: {
            // Always the action's own icon; the login requirement is in the tooltip
            Label(name, systemImage: icon)
        }
        .help(tooltip(name, d))
        .disabled(!(d.map { $0.online && !$0.ip.isEmpty } ?? false) && !(d.map { model.status($0) == .noRoute } ?? false))
    }

    /// The function's name, with the login requirement if the device needs one.
    private func tooltip(_ name: String, _ d: AxisDevice?) -> String {
        guard let d, model.requiresLogin(d) else { return name }
        return action.worksWithoutLogin ? tr(format: "%@ (login may be required)", name)
            : tr(format: "%@ (login required)", name)
    }
}

/// “Monitoring” indicator: discovery keeps running in the background.
struct LiveIndicator: View {
    @Environment(DeviceList.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if model.running {
            Label {
                Text(tr("Monitoring"))
            } icon: {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .symbolEffect(.variableColor.iterative, options: .repeating.speed(0.3),
                                  isActive: !reduceMotion)
            }
            .foregroundStyle(.secondary)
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

/// Monitoring, device count, selection and the latest notice.
struct StatusBar: View {
    @Environment(DeviceList.self) private var model
    /// Devices shown with the current filter
    let shown: Int
    @State private var hoveringNotice = false

    var body: some View {
        HStack(spacing: 12) {
            LiveIndicator()
            let n = model.devices.count
            Text(shown < n ? tr(format: "%d of %d devices", shown, n) : n == 1 ? tr("1 device") : tr(format: "%d devices", n))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if model.selection.count > 1 {
                Text(tr(format: "%d selected", model.selection.count)).foregroundStyle(.secondary)
            }
            Spacer()
            if let notice = model.notice {
                NoticeText(notice: notice, hovering: $hoveringNotice)
                    .transition(.opacity)
                    .task(id: notice.id) {
                        AccessibilityNotification.Announcement(notice.text).post()
                        try? await Task.sleep(for: .seconds(notice.seconds))
                        // Stays while the pointer is on it (the explanation is being read)
                        while hoveringNotice { try? await Task.sleep(for: .milliseconds(500)) }
                        withAnimation { model.dismissNotice(notice) }
                    }
                if let title = notice.actionTitle {
                    Button(title) { model.noticeAction(notice) }
                        .controlSize(.small)
                }
            }
        }
        .font(.callout)
        .animation(.default, value: model.notice)
    }
}

/// The notice text. With an explanation, an info symbol follows and the explanation opens
/// right away on hover (a tooltip takes too long) or on click.
struct NoticeText: View {
    let notice: Notice
    @Binding var hovering: Bool
    @State private var showDetail = false

    var body: some View {
        HStack(spacing: 4) {
            Text(notice.text)
                .lineLimit(2)
                .textSelection(.enabled)
            if notice.detail != nil {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(tr("More Information"))
            }
        }
        .help(notice.detail == nil ? notice.text : "")
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if notice.detail != nil { showDetail = inside }
        }
        .onTapGesture { if notice.detail != nil { showDetail.toggle() } }
        .onDisappear { hovering = false }
        .popover(isPresented: $showDetail, arrowEdge: .top) {
            Text(notice.detail ?? "")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 360, alignment: .leading)
                .padding()
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(notice.detail ?? "")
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
