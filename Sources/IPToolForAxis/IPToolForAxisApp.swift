// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AxisCore
import SwiftUI

@main
struct IPToolForAxisApp: App {
    @State private var model = DeviceList(options: DiscoveryOptions(
        httpsOnly: UserDefaults.standard.bool(forKey: Preferences.httpsOnlyKey)))

    var body: some Scene {
        Window("IP Tool for AXIS", id: "main") {
            DeviceListView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 400)
                .task { model.refresh() }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button(tr("Refresh")) { model.refresh() }
                    .keyboardShortcut("r")
                Button(tr("Open in Browser")) { model.selectedDevice.map(openInBrowser) }
                    .keyboardShortcut("o")
                    .disabled(model.selectedDevice?.online != true)
                Button(tr("Log In …")) { model.selectedDevice.map { model.requestLogin($0.key) } }
                    .keyboardShortcut("l")
                    .disabled(model.selectedDevice.map { $0.online && $0.needsSetup != true } != true)
                Divider()
                Button(tr("Set Password …")) { model.openSelected(.setPassword) }
                    .disabled(model.selectedDevice.map { $0.online && $0.needsSetup == true } != true)
                Button(tr("Network …")) { model.openSelected(.network) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(model.selectedDevice?.online != true)
                Button(tr("Date & Time …")) { model.openSelected(.dateTime) }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(model.selectedDevice?.online != true)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

enum Preferences {
    static let httpsOnlyKey = "httpsOnly"
}

struct SettingsView: View {
    @Environment(DeviceList.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Toggle(tr("Use HTTPS only"), isOn: $model.httpsOnly)
            Text(tr("Never fall back to unencrypted HTTP. Devices without HTTPS show “No HTTPS”."))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .onChange(of: model.httpsOnly) { _, on in
            UserDefaults.standard.set(on, forKey: Preferences.httpsOnlyKey)
        }
    }
}

extension DeviceList {
    /// The selected device if exactly one is selected.
    var selectedDevice: AxisDevice? {
        selection.count == 1 ? selection.first.flatMap { registry[$0] } : nil
    }

    /// Starts `action` for the selected device.
    func openSelected(_ action: DeviceAction) {
        guard let key = selectedDevice?.key else { return }
        Task { await open(action, key) }
    }
}

@MainActor
func openInBrowser(_ d: AxisDevice) {
    if let url = d.webURL() { NSWorkspace.shared.open(url) }
}
