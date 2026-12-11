// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import AxisCore
import SwiftUI

// Device table. Reference: Linux cmd/ip-tool-for-axis/window.go (columns, render, onRowMenu)

// Cells get the model passed in instead of reading it from the environment: when the filter
// removes the last row, SwiftUI updates the cells being torn down without the environment
// object and traps (crash when typing a non-matching search text).
struct DeviceTable: View {
    @Environment(DeviceList.self) private var model
    @Environment(AppState.self) private var app
    let rows: [AxisDevice]
    @Binding var selection: Set<String>
    @Binding var sortOrder: [KeyPathComparator<AxisDevice>]
    /// Hidden/reordered columns (View › column headers' context menu), kept per window
    @SceneStorage("deviceColumns") private var columns = TableColumnCustomization<AxisDevice>()

    var body: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder, columnCustomization: $columns) {
            Group {
                TableColumn(tr("Model"), value: \AxisDevice.model) { d in
                    Text(d.model.isEmpty ? d.name : d.model).help(d.name)
                }
                .width(min: 120, ideal: 200)
                .customizationID("model")
                TableColumn(tr("Serial number"), value: \AxisDevice.serial) { d in Text(d.serial).monospaced() }
                    .width(min: 90, ideal: 110)
                    .customizationID("serial")
                TableColumn(tr("Host name"), value: \AxisDevice.hostname)
                    .customizationID("hostname")
                TableColumn(tr("IPv4 address"), value: \AxisDevice.ipSortKey) { d in Text(d.ipv4).monospacedDigit() }
                    .width(min: 90, ideal: 110)
                    .customizationID("ipv4")
                TableColumn(tr("IPv6 address"), value: \AxisDevice.preferredIPv6) { d in IPv6Cell(device: d) }
                    .customizationID("ipv6")
                TableColumn(tr("Interface"), value: \AxisDevice.iface)
                    .width(min: 50, ideal: 60)
                    .customizationID("iface")
            }
            Group {
                TableColumn(tr("Firmware"), value: \AxisDevice.firmware) { d in FirmwareCell(app: app, device: d) }
                    .customizationID("firmware")
                TableColumn(tr("Route"), value: \AxisDevice.route) { d in RouteCell(model: model, device: d) }
                    .width(min: 40, ideal: 50)
                    .customizationID("route")
                TableColumn(tr("Ping"), value: \AxisDevice.pingSortKey) { d in PingCell(device: d) }
                    .width(min: 60, ideal: 70)
                    .customizationID("ping")
                TableColumn(tr("Connection"), value: \AxisDevice.connection) { d in ConnectionCell(device: d) }
                    .width(min: 70, ideal: 85)
                    .customizationID("connection")
                TableColumn(tr("Status"), value: \AxisDevice.statusSortKey) { d in StatusCell(model: model, device: d) }
                    .width(min: 130, ideal: 170)
                    .customizationID("status")
            }
        }
        .contextMenu(forSelectionType: String.self) { keys in
            if keys.count == 1, let key = keys.first, let d = model.registry[key] {
                DeviceMenu(model: model, app: app)
                Divider()
                Button(tr("Copy IPv4 Address")) { copyToClipboard(d.ipv4) }.disabled(d.ipv4.isEmpty)
                if !d.preferredIPv6.isEmpty {
                    Button(tr("Copy IPv6 Address")) { copyToClipboard(d.preferredIPv6) }
                }
                Button(tr("Copy Serial Number")) { copyToClipboard(d.serial) }.disabled(d.serial.isEmpty)
                Button(tr("Copy Details")) { copyToClipboard(details(d)) }
                if let spec = model.manualSpec(key) {
                    Divider()
                    Button(spec == d.ip ? tr("Remove from List") : tr(format: "Remove Manual Entry %@", spec)) {
                        model.removeManual(spec)
                    }
                }
            } else if keys.count > 1 {
                Button(tr("Copy IPv4 Addresses")) {
                    copyToClipboard(model.devices.filter { keys.contains($0.key) }.map(\.ipv4).filter { !$0.isEmpty }.joined(separator: "\n"))
                }
                Divider()
                Button(tr("Firmware…")) { app.openFirmware(model) }
                Button(tr("Configure Multiple…")) { app.openBatch(model) }
            }
        } primaryAction: { keys in
            // Double click: network settings (like on Linux); a device in a foreign subnet
            // shows the hint instead
            guard keys.count == 1, let key = keys.first else { return }
            Task { await model.open(.network, key) }
        }
    }

    private func details(_ d: AxisDevice) -> String {
        formatFields([(tr("Name"), d.name), (tr("Model"), d.model), (tr("Serial number"), d.serial),
                      (tr("Host name"), d.hostname), (tr("IPv4 address"), d.ipv4),
                      (tr("IPv6 address"), d.preferredIPv6), (tr("Interface"), d.iface),
                      (tr("Firmware"), d.firmware), (tr("Connection"), d.connection),
                      (tr("Status"), model.status(d).label), ("URL", d.ip.isEmpty ? "" : d.webURLString())])
    }
}

extension AxisDevice {
    /// Sort key for the status column (without the “HTTPS only” setting).
    var statusSortKey: Int { DeviceStatus.allCases.firstIndex(of: status()) ?? 0 }
    /// Ping in ms; no reply and never pinged sort last.
    var pingSortKey: Double {
        guard let p = ping else { return pingAt == nil ? .infinity : 1e9 }
        return Double(p.components.seconds) * 1000 + Double(p.components.attoseconds) / 1e15
    }
}

struct IPv6Cell: View {
    let device: AxisDevice

    var body: some View {
        Text(device.preferredIPv6).monospacedDigit().help(tooltip)
    }

    private var tooltip: String {
        guard !device.preferredIPv6.isEmpty else { return tr("No IPv6 address known") }
        let tip = tr("Context menu: open the web interface via IPv6")
        return device.ipv6.count > 1
            ? tr("All IPv6 addresses:") + "\n" + device.ipv6.joined(separator: "\n") + "\n\n" + tip : tip
    }
}

/// A cell label: only the glyph carries the color, the text stays primary/secondary so that it
/// stays readable on selected rows.
struct CellLabel: View {
    let text: String
    let icon: String
    var tint: Color? = nil
    var secondary = false

    var body: some View {
        Label {
            Text(text).foregroundStyle(secondary ? .secondary : .primary)
        } icon: {
            Image(systemName: icon)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
        }
    }
}

struct FirmwareCell: View {
    let app: AppState
    let device: AxisDevice

    var body: some View {
        Group {
            if let hint = app.firmwareHint(device) {
                Label {
                    Text(device.firmware)
                } icon: {
                    Image(systemName: "arrow.up.circle.fill").symbolRenderingMode(.hierarchical).foregroundStyle(.tint)
                }
                .help(hint)
                .accessibilityHint(hint)
            } else {
                Text(device.firmware)
            }
        }
        .task(id: device.model + "|" + device.firmware) { await app.checkFirmware(device) }
    }
}

struct RouteCell: View {
    let model: DeviceList
    let device: AxisDevice

    var body: some View {
        let noRoute = model.status(device) == .noRoute
        Group {
            if noRoute {
                Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.hierarchical).foregroundStyle(.orange)
            } else if device.remoteIPv4 == true || device.remoteIPv6 == true {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary)
            } else {
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .help(tooltip(noRoute))
        .accessibilityLabel(tooltip(noRoute))
    }

    private func tooltip(_ noRoute: Bool) -> String {
        func text(_ remote: Bool, _ noRoute: Bool) -> String {
            noRoute ? tr("not reachable – different subnet") : remote ? tr("via router") : tr("local network")
        }
        var parts: [String] = []
        if let r = device.remoteIPv4 { parts.append("IPv4: " + text(r, noRoute)) }
        if let r = device.remoteIPv6 { parts.append("IPv6: " + text(r, false)) }
        return parts.isEmpty ? "" : tr("Route") + " – " + parts.joined(separator: ", ")
    }
}

struct PingCell: View {
    let device: AxisDevice

    var body: some View {
        Group {
            if device.pingAt != nil && device.ping == nil {
                CellLabel(text: device.pingText, icon: "exclamationmark.triangle.fill", tint: .orange, secondary: true)
            } else {
                Text(device.pingText)
            }
        }
        .monospacedDigit()
        .help(tooltip)
    }

    private var tooltip: String {
        guard let at = device.pingAt else { return "" }
        var tip = tr(format: "Last ping: %@ (every 2 s)", at.formatted(date: .omitted, time: .standard))
        if device.ping == nil {
            tip += "\n" + (device.pingAddr.isEmpty ? tr("No reply") : tr(format: "No reply from %@", device.pingAddr))
        } else if !device.pingAddr.isEmpty {
            let f = addrFamily(device.pingAddr)
            tip += "\n" + tr(format: "via %@", device.pingAddr) + (f.isEmpty ? "" : " (\(f))")
        }
        return tip
    }
}

struct ConnectionCell: View {
    let device: AxisDevice

    var body: some View {
        switch device.https {
        case true?:
            CellLabel(text: "HTTPS", icon: "lock.fill")
                .help(tr("Encrypted (certificate is not verified)"))
        case false?:
            CellLabel(text: "HTTP", icon: "lock.open.fill", tint: .orange)
                .help(device.scheme == "http" ? tr("Unencrypted – explicitly selected in the manual URL")
                      : tr("Unencrypted – the device does not offer HTTPS"))
        case nil:
            Color.clear.frame(width: 1, height: 1)
        }
    }
}

struct StatusCell: View {
    let model: DeviceList
    let device: AxisDevice
    @State private var hovering = false

    var body: some View {
        if model.isBusy(device) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(model.checkingLogin.contains(device.key) ? tr("Checking login…") : tr("Querying…"))
                    .foregroundStyle(.secondary)
            }
        } else if model.canClickStatus(device) {
            Button { model.statusClicked(device.key) } label: {
                HStack(spacing: 4) {
                    content
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(tooltip)
            .modifier(LinkPointer(hovering: $hovering))
        } else {
            content
        }
    }

    private var status: DeviceStatus { model.status(device) }

    private var content: some View {
        CellLabel(text: status.label, icon: icon, tint: color, secondary: status == .offline)
            .help(tooltip)
    }

    private var icon: String {
        switch status {
        case .noRoute, .unresolved, .noVAPIX, .linkLocal, .noPassword: "exclamationmark.triangle.fill"
        case .offline: "circle.dashed"
        case .noHTTPS: "lock.slash.fill"
        case .wrongPassword: "xmark.circle.fill"
        case .loggedIn: "checkmark.circle.fill"
        case .notLoggedIn: "key.fill"
        }
    }

    private var color: Color? {
        switch status {
        case .offline, .notLoggedIn: nil
        case .noRoute, .unresolved, .noVAPIX, .noHTTPS, .noPassword, .linkLocal: .orange
        case .wrongPassword: .red
        case .loggedIn: .green
        }
    }

    private var tooltip: String {
        switch status {
        case .noRoute:
            tr("The camera is on this network, but its address is in a subnet this Mac has no address in.") + "\n"
                + tr("Click for a command that makes it reachable.")
        case .unresolved: tr("The host name could not be resolved. Check DNS or enter an IP address.")
        case .noVAPIX: tr("The device answers, but not with the Axis VAPIX API.")
        case .wrongPassword:
            tr("User name or password rejected (or no administrator rights) – click to log in again")
        case .loggedIn: tr("Credentials checked")
        case .notLoggedIn:
            tr("The device is set up, password not entered yet – click to log in")
                + (device.isLocked ? "\n" + tr("The device only shows firmware and exact model after logging in.") : "")
        case .noPassword: tr("No administrator yet – click to set the initial password")
        default: ""
        }
    }
}

/// Pointing-hand cursor over clickable cells. macOS 15+ has `pointerStyle`; on macOS 14 the
/// cursor push is balanced on disappear (rows vanish during live discovery).
struct LinkPointer: ViewModifier {
    @Binding var hovering: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.pointerStyle(.link)
        } else {
            content
                .onHover { inside in
                    guard inside != hovering else { return }
                    hovering = inside
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
                .onDisappear {
                    if hovering { NSCursor.pop(); hovering = false }
                }
        }
    }
}
