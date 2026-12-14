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
                .width(min: 50, ideal: 200)
                .customizationID("model")
                TableColumn(tr("Serial number"), value: \AxisDevice.serial) { d in Text(d.serial).monospaced() }
                    .width(min: 95, ideal: 105, max: 120)
                    .customizationID("serial")
                TableColumn(tr("Host name"), value: \AxisDevice.hostname) { d in
                    AddressCell(text: d.hostname, key: d.key, address: .hostname, model: model, truncation: .tail)
                }
                .width(min: 80, ideal: 200)
                .customizationID("hostname")
                TableColumn(tr("IPv4 address"), value: \AxisDevice.ipSortKey) { d in
                    AddressCell(text: d.ipv4, key: d.key, address: .ipv4, model: model)
                }
                .width(min: 120, ideal: 125, max: 135)
                .customizationID("ipv4")
                TableColumn(tr("IPv6 address"), value: \AxisDevice.preferredIPv6) { d in
                    AddressCell(text: d.preferredIPv6, key: d.key, address: .ipv6, model: model, tooltip: ipv6Tooltip(d))
                }
                .width(min: 80, ideal: 220)
                .customizationID("ipv6")
                TableColumn(tr("Interface"), value: \AxisDevice.iface)
                    .width(min: 50, ideal: 60, max: 90)
                    .customizationID("iface")
                    .defaultVisibility(.hidden)
            }
            Group {
                TableColumn(tr("Firmware"), value: \AxisDevice.firmware) { d in FirmwareCell(app: app, device: d) }
                    .width(min: 50, ideal: 100, max: 160)
                    .customizationID("firmware")
                TableColumn(tr("Ping"), value: \AxisDevice.pingSortKey) { d in PingCell(model: model, device: d) }
                    .width(min: 85, ideal: 95, max: 110)
                    .customizationID("ping")
                TableColumn(tr("Connection"), value: \AxisDevice.connection) { d in ConnectionCell(device: d) }
                    .width(min: 80, ideal: 90, max: 100)
                    .customizationID("connection")
                TableColumn(tr("Status"), value: \AxisDevice.statusSortKey) { d in StatusCell(model: model, device: d) }
                    .width(min: 130, ideal: 210)
                    .customizationID("status")
            }
        }
        .background(TableWidthFitter())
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
            // shows the hint instead. Host names and addresses are links of their own.
            guard keys.count == 1, let key = keys.first else { return }
            Task { await model.open(.network, key) }
        }
    }

    private func ipv6Tooltip(_ d: AxisDevice) -> String {
        guard !d.preferredIPv6.isEmpty else { return tr("No IPv6 address known") }
        let tip = isIPv6LinkLocal(d.preferredIPv6)
            ? tr("Click: copy the URL with interface, to paste into the browser")
            : tr("Open the web interface via this address")
        return d.ipv6.count > 1
            ? tr("All IPv6 addresses:") + "\n" + d.ipv6.joined(separator: "\n") + "\n\n" + tip : tip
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

/// Host name or address as a link: a click opens the web interface via exactly this address
/// (link-local IPv6: copies the URL with zone). The rest of the cell selects the row as usual.
struct AddressCell: View {
    let text: String
    let key: String
    let address: WebAddress
    let model: DeviceList
    var tooltip: String? = nil
    /// Host names keep their start, addresses both ends
    var truncation: Text.TruncationMode = .middle
    @State private var hovering = false

    var body: some View {
        Button {
            // A double click would open it twice
            guard (NSApp.currentEvent?.clickCount ?? 1) <= 1 else { return }
            model.openWeb(key, via: address)
        } label: {
            LinkText(text: text, hovering: hovering)
                .monospaced()
                .lineLimit(1)
                .truncationMode(truncation)
        }
        .buttonStyle(.plain)
        .disabled(text.isEmpty)
        .onHover { hovering = $0 }
        .modifier(LinkPointer())
        .help(tooltip ?? (text.isEmpty ? "" : tr("Open the web interface via this address")))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Text that looks like a link: link color, underlined under the pointer; on a selected row
/// primary and always underlined (link color on the selection color would be unreadable).
struct LinkText: View {
    let text: String
    var hovering = false
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Text(text)
            .foregroundStyle(prominence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(Color(nsColor: .linkColor)))
            .underline(hovering || prominence == .increased)
    }
}

/// A cell label: only the glyph carries the color, the text stays primary/secondary so that it
/// stays readable on selected rows. A clickable label looks like a link: link color, underlined
/// under the pointer; on a selected row primary and always underlined.
struct CellLabel: View {
    let text: String
    let icon: String
    var tint: Color? = nil
    var secondary = false
    var link = false
    var hovering = false

    var body: some View {
        Label {
            if link {
                LinkText(text: text, hovering: hovering)
            } else {
                Text(text).foregroundStyle(secondary ? .secondary : .primary)
            }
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

/// Ping time, with the route symbol at the trailing edge: via router, or not reachable
/// (foreign subnet).
struct PingCell: View {
    let model: DeviceList
    let device: AxisDevice

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if device.pingAt != nil && device.ping == nil {
                    CellLabel(text: device.pingText, icon: "exclamationmark.triangle.fill", tint: .orange, secondary: true)
                } else {
                    Text(device.pingText)
                }
            }
            .monospacedDigit()
            .help(pingTooltip)
            Spacer(minLength: 0)
            RouteSymbol(noRoute: model.status(device) == .noRoute, device: device)
        }
    }

    private var pingTooltip: String {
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

/// Route symbol in the ping cell; nothing for the local network.
struct RouteSymbol: View {
    let noRoute: Bool
    let device: AxisDevice

    var body: some View {
        if noRoute {
            symbol(Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.hierarchical).foregroundStyle(.orange))
        } else if device.remoteIPv4 == true || device.remoteIPv6 == true {
            symbol(Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary))
        }
    }

    private func symbol(_ image: some View) -> some View {
        image.help(tooltip).accessibilityLabel(tooltip)
    }

    private var tooltip: String {
        func text(_ remote: Bool, _ noRoute: Bool) -> String {
            noRoute ? tr("not reachable – different subnet") : remote ? tr("via router") : tr("local network")
        }
        var parts: [String] = []
        if let r = device.remoteIPv4 { parts.append("IPv4: " + text(r, noRoute)) }
        if let r = device.remoteIPv6 { parts.append("IPv6: " + text(r, false)) }
        var tip = tr("Route") + " – " + parts.joined(separator: ", ")
        if noRoute {
            tip += "\n\n" + tr("The camera is on this network, but its address is in a subnet this Mac has no address in.")
                + "\n" + tr("Click the status for a command that makes it reachable.")
        } else {
            tip += "\n\n" + tr("The camera is in another subnet than this Mac and is reached through a router (gateway).")
        }
        return tip
    }
}

/// Lock: green = HTTPS with a certificate valid for the host name, grey = HTTPS (certificate
/// not checked or not valid for the name, e.g. self-signed), red = HTTP.
struct ConnectionCell: View {
    let device: AxisDevice

    var body: some View {
        switch device.https {
        case true?:
            if device.certValid == true {
                CellLabel(text: "HTTPS", icon: "lock.fill", tint: .green)
                    .help(tr(format: "Encrypted – the certificate is valid for %@", device.certificateHostname))
            } else {
                CellLabel(text: "HTTPS", icon: "lock.fill")
                    .help(tr("Encrypted – the certificate is not valid for the host name (e.g. self-signed) and is not checked"))
            }
        case false?:
            CellLabel(text: "HTTP", icon: "lock.open.fill", tint: .red)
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
        HStack(spacing: 4) {
            main
            Spacer(minLength: 0)
            if let spec = model.manualSpec(device.key) {
                ManualBadge(spec: spec)
            }
        }
    }

    @ViewBuilder private var main: some View {
        if model.isBusy(device) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(model.checkingLogin.contains(device.key) ? tr("Checking login…") : tr("Querying…"))
                    .foregroundStyle(.secondary)
            }
        } else if model.canClickStatus(device) {
            Button { model.statusClicked(device.key) } label: { label(link: true) }
                .buttonStyle(.plain)
                .accessibilityHint(tooltip)
                .onHover { hovering = $0 }
                .modifier(LinkPointer())
        } else {
            label(link: false)
        }
    }

    private var status: DeviceStatus { model.status(device) }

    private func label(link: Bool) -> some View {
        CellLabel(text: status.label, icon: icon, tint: color, secondary: status == .offline,
                  link: link, hovering: hovering)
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

/// “M” for a manually added device.
struct ManualBadge: View {
    let spec: String

    var body: some View {
        Text("M")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary, lineWidth: 1))
            .help(tr(format: "Added manually: %@", spec))
            .accessibilityLabel(tr(format: "Added manually: %@", spec))
    }
}

/// Pointing-hand cursor over clickable cells. macOS 15+ has `pointerStyle`; on macOS 14 the
/// cursor push is balanced on disappear (rows vanish during live discovery).
struct LinkPointer: ViewModifier {
    @State private var pushed = false

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.pointerStyle(.link)
        } else {
            content
                .onHover { inside in
                    guard inside != pushed else { return }
                    pushed = inside
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
                .onDisappear {
                    if pushed { NSCursor.pop(); pushed = false }
                }
        }
    }
}

/// Columns share the window width instead of scrolling horizontally: the NSTableView behind
/// `Table` resizes its columns proportionally within their minimum and maximum widths, and a
/// total that does not match the visible width (first layout, column shown or hidden) is
/// distributed the same way. Columns with fixed content (serial number, IPv4, ping) have a
/// narrow min…max range, so the free columns take up the difference.
struct TableWidthFitter: NSViewRepresentable {
    func makeNSView(context: Context) -> FitterView { FitterView() }
    func updateNSView(_ view: FitterView, context: Context) { view.fit() }

    final class FitterView: NSView {
        private weak var table: NSTableView?
        nonisolated(unsafe) private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Task { @MainActor in self.fit() }
        }

        func fit() {
            if table == nil || table?.window !== window {
                table = window?.contentView.flatMap(Self.findTable)
                observeClipView()
            }
            guard let tv = table, let sv = tv.enclosingScrollView else { return }
            if tv.columnAutoresizingStyle != .uniformColumnAutoresizingStyle {
                tv.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            }
            if sv.hasHorizontalScroller { sv.hasHorizontalScroller = false }
            sv.horizontalScrollElasticity = .none
            let available = sv.contentView.bounds.width
            let cols = tv.tableColumns.filter { !$0.isHidden }
            guard available > 0, !cols.isEmpty else { return }
            let spacing = tv.intercellSpacing.width * CGFloat(cols.count)
            let total = cols.reduce(0) { $0 + $1.width } + spacing
            guard abs(total - available) > 1 else { return }
            var widths = cols.map(\.width)
            let target = available - spacing
            // Proportional among the columns that still have room; clamped ones drop out
            for _ in 0..<cols.count {
                let diff = target - widths.reduce(0, +)
                if abs(diff) < 1 { break }
                let free = cols.indices.filter {
                    diff > 0 ? widths[$0] < cols[$0].maxWidth : widths[$0] > cols[$0].minWidth
                }
                let base = free.reduce(0) { $0 + widths[$1] }
                guard base > 0 else { break }
                for i in free {
                    widths[i] = min(cols[i].maxWidth, max(cols[i].minWidth, widths[i] + diff * widths[i] / base))
                }
            }
            widths = widths.map { $0.rounded(.down) }
            // Rounding remainder to the last column that can take it
            let rest = target - widths.reduce(0, +)
            if rest > 0, let i = cols.indices.last(where: { widths[$0] + rest <= cols[$0].maxWidth }) {
                widths[i] += rest
            }
            for (c, w) in zip(cols, widths) where c.width != w { c.width = w }
        }

        /// Refit when the visible width changes (window resized, scroller shown).
        private func observeClipView() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            guard let clip = table?.enclosingScrollView?.contentView else { return }
            clip.postsFrameChangedNotifications = true
            observer = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: clip, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.fit() }
            }
        }

        private static func findTable(in view: NSView) -> NSTableView? {
            if let t = view as? NSTableView, !(t is NSOutlineView) { return t }
            for sub in view.subviews {
                if let t = findTable(in: sub) { return t }
            }
            return nil
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
