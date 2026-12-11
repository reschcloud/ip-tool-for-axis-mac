// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import AxisCore
import SwiftUI

// Manual cameras, foreign-subnet hint, restart/reset confirmation, About.
// Reference: Linux cmd/ip-tool-for-axis/window.go (onAddManual) and actions.go (subnetHelp,
// onRestart, onReset)

struct ManualSheet: View {
    @Environment(DeviceList.self) private var model
    @Environment(AppState.self) private var app
    @State private var input = ""

    var body: some View {
        ConfigSheet(title: tr("Manual Cameras"), applyTitle: tr("Add"),
                    canApply: !input.trimmingCharacters(in: .whitespaces).isEmpty,
                    cancel: { app.showManual = false }) {
            try await model.addManual(input)
            app.showManual = false
        } content: {
            Note(text: tr("Adds cameras that discovery doesn't find – for example in another subnet, via host name or IPv6. Entries may be IP addresses, host names, complete http(s) URLs, CIDR prefixes (192.168.0.0/24), ranges (192.168.0.10-192.168.0.20, 192.168.0.10-20) or wildcards (192.168.0.*). Separate several entries with comma, semicolon and/or spaces. Ping, offline detection and the VAPIX queries run exactly like for discovered devices. For a link-local IPv6 address append the interface, e.g. fe80::1234%en0."))
            TextField(tr("Addresses, host names, URLs or ranges"), text: $input, axis: .vertical)
                .lineLimit(2...5)
            if !model.manual.isEmpty {
                Text(tr("Monitored entries")).font(.headline)
                List {
                    ForEach(model.manual, id: \.self) { spec in
                        HStack {
                            Text(spec).textSelection(.enabled)
                            Spacer()
                            Button { model.removeManual(spec) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .help(tr("Stop monitoring this entry"))
                        }
                    }
                }
                .frame(minHeight: 80, maxHeight: 180)
                Note(text: tr("Right-click a manually added camera in the list to stop monitoring it."))
            }
        }
    }
}

struct SubnetHintSheet: View {
    @Environment(DeviceList.self) private var model
    let hint: SubnetHint

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let h = hint.hint, !h.command.isEmpty {
                Text(tr("Camera in a different subnet")).font(.headline)
                Text(tr(format: "%@ was found on the local network, but its address %@ is in %@ – this Mac has no address in that subnet, so the camera cannot be reached.",
                        hint.title, h.ip, h.subnet.description))
                    .fixedSize(horizontal: false, vertical: true)
                Text(tr("A temporary secondary address makes it reachable:"))
                Text(h.command)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                Note(text: tr("Temporary: the address disappears on disconnect or restart. The list updates within a few seconds afterwards."))
                Note(text: tr(format: "Undo: %@", h.undo))
                Note(text: tr(format: "Permanent alternative: add %@ in System Settings › Network › (interface) › Details › TCP/IP, or use a second network service for the interface.", h.cidr))
                HStack {
                    Spacer()
                    Button(tr("Close")) { model.subnetHint = nil }
                        .keyboardShortcut(.cancelAction)
                    Button(tr("Copy Command")) {
                        copyToClipboard(h.command)
                        model.subnetHint = nil
                        model.show(tr("Command copied – paste it into Terminal"))
                    }
                    .keyboardShortcut(.defaultAction)
                }
            } else {
                Text(tr("Camera not reachable")).font(.headline)
                Text(tr(format: "%@ was found on the local network, but it cannot be reached. Check whether the camera is in a different subnet than this Mac and add an address for that subnet in the network settings.", hint.title))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button(tr("Close")) { model.subnetHint = nil }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

struct ConfirmationSheet: View {
    @Environment(DeviceList.self) private var model
    let confirmation: Confirmation
    @State private var keepNetwork = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch confirmation.kind {
            case .restart:
                Text(tr("Restart device?")).font(.headline)
                Text(tr(format: "%@ (%@) will be restarted. The device is unavailable for about a minute.",
                        confirmation.title, confirmation.address))
                    .fixedSize(horizontal: false, vertical: true)
            case .reset:
                Text(tr("Reset to factory defaults?")).font(.headline)
                Text(tr(format: "%@ (%@): all settings, users and passwords will be deleted. The device restarts and must then be set up again with an initial password.",
                        confirmation.title, confirmation.address))
                    .fixedSize(horizontal: false, vertical: true)
                Toggle(tr("Keep network settings (IP address)"), isOn: $keepNetwork)
                Note(text: keepNetwork ? tr(format: "The device stays reachable at %@.", confirmation.address)
                     : tr("The device then obtains an address via DHCP; without a DHCP server it uses 192.168.0.90."))
            }
            HStack {
                Spacer()
                Button(tr("Cancel"), role: .cancel) { model.confirmation = nil }
                    .keyboardShortcut(.cancelAction)
                Button(confirmation.kind == .restart ? tr("Restart") : tr("Reset"), role: .destructive) {
                    let c = confirmation
                    let keep = keepNetwork
                    model.confirmation = nil
                    Task { await model.open(c.kind == .restart ? .restart : .reset(keepNetwork: keep), c.key) }
                }
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

struct AboutSheet: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
            Text("IP Tool for AXIS").font(.title2.bold())
            Text(tr(format: "Version %@", AppVersion.string)).foregroundStyle(.secondary)
            Text(tr("Finds Axis network cameras and does their basic configuration – modelled on AXIS IP Utility."))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(tr("Not an official product of Axis Communications AB. AXIS is a trademark of Axis AB."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("© 2026 Michael Resch – " + tr("European Union Public Licence 1.2 (EUPL-1.2)"))
                .font(.callout)
            Link("github.com/reschcloud/ip-tool-for-axis-macos",
                 destination: URL(string: "https://github.com/reschcloud/ip-tool-for-axis-macos")!)
            Button(tr("Close")) { app.showAbout = false }
                .keyboardShortcut(.defaultAction)
                .padding(.top, 6)
        }
        .padding(24)
        .frame(width: 420)
    }
}
