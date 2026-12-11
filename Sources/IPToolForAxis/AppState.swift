// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import AxisCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// App-level state that is not part of the device list model: windows and dialogs of the
/// app layer, export, settings of the update checks.
@MainActor @Observable
final class AppState {
    var showAbout = false
    var showManual = false
    /// Device whose live view should open (the main view opens the window)
    var liveViewKey: String?
    /// Devices for the firmware dialog / batch assistant
    var firmwareKeys: [String]?
    var batch: BatchModel?
    /// A newer release of the app (header hint), "" = none
    var updateTag = ""
    var updateNotice: String?
    @ObservationIgnored let prefs = Preferences()

    var firmwareCheck: Bool {
        didSet { prefs.firmwareCheck = firmwareCheck }
    }
    var updateCheck: Bool {
        didSet {
            prefs.updateCheck = updateCheck
            if updateCheck { checkForUpdates(manual: true) } else { updateTag = "" }
        }
    }

    init() {
        firmwareCheck = prefs.firmwareCheck
        updateCheck = prefs.updateCheck
    }

    /// Live view and firmware actions (called by the model after a login, if needed).
    func open(_ action: DeviceAction, _ key: String, _ model: DeviceList) {
        switch action {
        case .preview: liveViewKey = key
        case .firmware: firmwareKeys = [key]
        default: break
        }
    }

    func openFirmware(_ model: DeviceList) {
        let keys = model.selectedDevices.filter(\.online).map(\.key)
        if !keys.isEmpty { firmwareKeys = keys }
    }

    func openBatch(_ model: DeviceList) {
        let devs = model.selectedDevices.filter { $0.online && !$0.ip.isEmpty }
        guard devs.count >= 2 else { return model.show(tr("Please select at least two reachable devices")) }
        var creds: [String: Credentials] = [:]
        for d in devs { creds[d.key] = model.verifiedCredentials(d.key) }
        batch = BatchModel(devices: devs, all: model.devices, creds: creds, setup: prefs.setup)
    }

    /// Saves the device list as CSV or JSON (format by file extension).
    func export(_ model: DeviceList) {
        let panel = NSSavePanel()
        panel.title = tr("Export Device List")
        panel.nameFieldStringValue = "axis-devices.csv"
        panel.allowedContentTypes = [.commaSeparatedText, .json]
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.exportData(json: url.pathExtension.lowercased() == "json").write(to: url, options: .atomic)
            model.show(tr(format: "Device list saved: %@", url.lastPathComponent))
        } catch {
            model.show(tr(format: "Export failed: %@", error.localizedDescription))
        }
    }

    // MARK: - App update check (UpdateCheck.swift)

    func startUpdateCheck() { checkForUpdates(manual: false) }
}
