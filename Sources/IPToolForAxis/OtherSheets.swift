// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import AxisCore
import SwiftUI

// Manual cameras, foreign-subnet hint, factory defaults confirmation, About panel.
// Reference: Linux cmd/ip-tool-for-axis/window.go (onAddManual) and actions.go (subnetHelp,
// onRestart, onReset)

struct ManualSheet: View {
    @Environment(DeviceList.self) private var model
    @Environment(AppState.self) private var app
    @State private var input = ""
    @State private var selected: String?
    @State private var showSyntax = false

    var body: some View {
        ConfigSheet(title: tr("Manual Cameras"), applyTitle: tr("Add"),
                    canApply: !input.trimmingCharacters(in: .whitespaces).isEmpty,
                    cancel: { app.showManual = false }) {
            try await model.addManual(input)
            app.showManual = false
        } content: {
            TextField(tr("Cameras"), text: $input, prompt: Text("192.168.0.10-20, camera.local"), axis: .vertical)
                .lineLimit(1...4)
            HStack(alignment: .firstTextBaseline) {
                Note(text: tr("IP addresses, host names, URLs, ranges or CIDR prefixes – separated by commas or spaces."))
                Spacer()
                HelpLink { showSyntax = true }
                    .popover(isPresented: $showSyntax, arrowEdge: .trailing) {
                        Text(tr("Adds cameras that discovery doesn't find – for example in another subnet, via host name or IPv6. Entries may be IP addresses, host names, complete http(s) URLs, CIDR prefixes (192.168.0.0/24), ranges (192.168.0.10-192.168.0.20, 192.168.0.10-20) or wildcards (192.168.0.*). Separate several entries with comma, semicolon and/or spaces. Ping, offline detection and the VAPIX queries run exactly like for discovered devices. For a link-local IPv6 address append the interface, e.g. fe80::1234%en0."))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: 360)
                            .padding()
                    }
            }
            if !model.manual.isEmpty {
                Section(tr("Monitored entries")) {
                    List(model.manual, id: \.self, selection: $selected) { spec in
                        Text(spec).textSelection(.enabled)
                    }
                    .frame(minHeight: 80, maxHeight: 180)
                    .onDeleteCommand { remove() }
                    HStack {
                        Button(action: remove) { Label(tr("Remove"), systemImage: "minus") }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .disabled(selected == nil)
                            .help(tr("Stop monitoring this entry"))
                        Spacer()
                    }
                }
            }
        }
    }

    private func remove() {
        guard let s = selected else { return }
        selected = nil
        model.removeManual(s)
    }
}

struct SubnetHintSheet: View {
    @Environment(DeviceList.self) private var model
    let hint: SubnetHint

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if let h = hint.hint, !h.command.isEmpty {
                        Text(tr(format: "%@ was found on the local network, but its address %@ is in %@ – this Mac has no address in that subnet, so the camera cannot be reached.",
                                hint.title, h.ip, h.subnet.description))
                            .fixedSize(horizontal: false, vertical: true)
                        LabeledContent(tr("A temporary secondary address makes it reachable:")) {}
                        Text(h.command)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                        DisclosureGroup(tr("More Options")) {
                            Note(text: tr(format: "Undo: %@", h.undo))
                            Note(text: tr(format: "Permanent alternative: add %@ in System Settings › Network › (interface) › Details › TCP/IP, or use a second network service for the interface.", h.cidr))
                        }
                    } else {
                        Text(tr(format: "%@ was found on the local network, but it cannot be reached. Check whether the camera is in a different subnet than this Mac and add an address for that subnet in the network settings.", hint.title))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text(hint.hint?.command.isEmpty == false ? tr("Camera in a different subnet") : tr("Camera not reachable"))
                        .font(.headline).foregroundStyle(.primary).textCase(nil).padding(.bottom, 4)
                } footer: {
                    if hint.hint?.command.isEmpty == false {
                        Note(text: tr("Temporary: the address disappears on disconnect or restart. The list updates within a few seconds afterwards."))
                    }
                }
            }
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
            HStack {
                Spacer()
                if let h = hint.hint, !h.command.isEmpty {
                    Button(tr("Close")) { model.subnetHint = nil }
                        .keyboardShortcut(.cancelAction)
                    Button(tr("Copy Command")) {
                        copyToClipboard(h.command)
                        model.subnetHint = nil
                        model.show(tr("Command copied – paste it into Terminal"))
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button(tr("Close")) { model.subnetHint = nil }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding([.horizontal, .bottom], 20)
            .padding(.top, 4)
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .sheetSizing()
    }
}

/// Factory defaults: alert-shaped, because it needs the “keep network settings” option.
/// Cancel is the default button (Return) – the action destroys the configuration.
struct ResetSheet: View {
    @Environment(DeviceList.self) private var model
    let confirmation: Confirmation
    @State private var keepNetwork = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("Reset to factory defaults?")).font(.headline)
                    Text(tr(format: "%@ (%@): all settings, users and passwords will be deleted. The device restarts and must then be set up again with an initial password.",
                            confirmation.title, confirmation.address))
                        .fixedSize(horizontal: false, vertical: true)
                    Toggle(tr("Keep network settings (IP address)"), isOn: $keepNetwork)
                        .padding(.top, 4)
                    Note(text: keepNetwork ? tr(format: "The device stays reachable at %@.", confirmation.address)
                         : tr("The device then obtains an address via DHCP; without a DHCP server it uses 192.168.0.90."))
                }
            }
            HStack {
                Spacer()
                Button(tr("Reset"), role: .destructive) {
                    let c = confirmation, keep = keepNetwork
                    model.confirmation = nil
                    Task { await model.open(.reset(keepNetwork: keep), c.key) }
                }
                Button(tr("Cancel"), role: .cancel) { model.confirmation = nil }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The standard About panel with the disclaimer, license and project link as credits.
@MainActor
func showAboutPanel() {
    let p = NSMutableParagraphStyle()
    p.alignment = .center
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                                                .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p]
    let credits = NSMutableAttributedString(
        string: tr("Finds Axis network cameras and does their basic configuration – modelled on AXIS IP Utility.") + "\n\n"
            + tr("Not an official product of Axis Communications AB. AXIS is a trademark of Axis AB.") + "\n\n"
            + "© 2026 Michael Resch – " + tr("European Union Public Licence 1.2 (EUPL-1.2)") + "\n",
        attributes: attrs)
    var link = attrs
    link[.link] = URL(string: "https://github.com/reschcloud/ip-tool-for-axis-macos")!
    credits.append(NSAttributedString(string: "github.com/reschcloud/ip-tool-for-axis-macos", attributes: link))
    NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .applicationName: "IP Tool for AXIS"])
}
