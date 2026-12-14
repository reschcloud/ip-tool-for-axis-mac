// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import AxisCore
import SwiftUI

@main
struct IPToolForAxisApp: App {
    @State private var model = DeviceList()
    @State private var app = AppState()

    var body: some Scene {
        Window("IP Tool for AXIS", id: "main") {
            DeviceListView()
                .environment(model)
                .environment(app)
                .frame(minWidth: 960, minHeight: 420)
                .task {
                    model.urlOpener = { NSWorkspace.shared.open($0) }
                    model.clipboardWriter = { copyToClipboard($0) }
                    model.extraActionHandler = { action, key in app.open(action, key, model) }
                    model.rescan()
                    app.startUpdateCheck()
                }
        }
        .commands {
            ToolbarCommands()
            CommandGroup(replacing: .appInfo) {
                Button(tr("About IP Tool for AXIS")) { showAboutPanel() }
            }
            CommandGroup(after: .appInfo) {
                Button(tr("Check for Updates Now")) { app.checkForUpdates(manual: true) }
            }
            CommandGroup(after: .newItem) {
                Button(tr("Search Again")) { model.rescan() }
                    .keyboardShortcut("r")
                Button(tr("Manual Cameras…")) { app.showManual = true }
                    .keyboardShortcut("n")
                Divider()
                Button(tr("Export Device List…")) { app.export(model) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button(tr("Forget Stored Credentials")) { model.forgetCredentials() }
            }
            CommandMenu(tr("Device")) {
                DeviceMenu(model: model, app: app)
            }
            CommandGroup(replacing: .help) {
                HelpMenuButton()
            }
        }

        Window(tr("IP Tool for AXIS Help"), id: "help") {
            HelpView()
        }
        .defaultSize(width: 920, height: 720)

        Window(tr("Live View"), id: "liveview") {
            LiveViewWindow()
                .environment(model)
                .environment(app)
        }
        .defaultSize(width: 980, height: 620)

        Settings {
            SettingsView()
                .environment(model)
                .environment(app)
        }
    }
}

/// Menu entries for the selected device(s), shared by the menu bar and the context menu.
struct DeviceMenu: View {
    let model: DeviceList
    let app: AppState

    var body: some View {
        let d = model.selectedDevice
        let usable = d.map { $0.online && !$0.ip.isEmpty } ?? false
        Button(tr("Open Website")) { run(.browser) }
            .keyboardShortcut("o")
            .disabled(!usable)
        if let d, !d.preferredIPv6.isEmpty {
            Button(tr("Open Website via IPv6")) { model.openWeb(d.key, viaIPv6: true) }
                .disabled(!usable)
        }
        Button(tr("Live View…")) { run(.preview) }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(!usable)
        Button(tr("Identify")) { run(.identify) }
            .keyboardShortcut("i")
            .disabled(!usable)
        Divider()
        Button(tr("Log In…")) { run(.logIn) }
            .keyboardShortcut("l")
            .disabled(!usable || d?.needsSetup == true)
        Button(passwordTitle(d)) { run(.setPassword) }
            .disabled(!usable)
        Button(tr("Network…")) { run(.network) }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(!usable)
        Button(tr("Date & Time…")) { run(.dateTime) }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(!usable)
        Divider()
        Button(tr("Firmware…")) { app.openFirmware(model) }
            .disabled(model.selectedDevices.filter(\.online).isEmpty)
        Button(tr("Configure Multiple…")) { app.openBatch(model) }
            .disabled(model.selectedDevices.filter(\.online).count < 2)
        Divider()
        Button(tr("Restart…")) { run(.confirmRestart) }
            .disabled(!usable)
        Button(tr("Reset to Factory Defaults…")) { run(.confirmReset) }
            .disabled(!usable)
    }

    private func run(_ action: DeviceAction) {
        guard let key = model.selectedDevice?.key else { return }
        Task { await model.open(action, key) }
    }
}

/// “Set password” in factory state, otherwise “Change password”.
func passwordTitle(_ d: AxisDevice?) -> String {
    guard let d, !d.canCreateUser else { return tr("Set Password…") }
    return tr("Change Password…")
}

struct SettingsView: View {
    @Environment(DeviceList.self) private var model
    @Environment(AppState.self) private var app

    var body: some View {
        @Bindable var model = model
        @Bindable var app = app
        Form {
            Section {
                Toggle(tr("Use HTTPS only"), isOn: $model.httpsOnly)
            } header: {
                Text(tr("Security"))
            } footer: {
                Note(text: tr("Never fall back to unencrypted HTTP. Devices without HTTPS show “No HTTPS”."))
            }
            Section {
                Toggle(tr("Check axis.com for firmware updates"), isOn: $app.firmwareCheck)
                Toggle(tr("Check GitHub for app updates"), isOn: $app.updateCheck)
            } header: {
                Text(tr("Updates"))
            } footer: {
                Note(text: tr("Both checks only send the model or the app version. Nothing is installed automatically."))
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
    }
}
