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
    var showManual = false
    /// Device whose live view should open (the main view opens the window)
    var liveViewKey: String?
    /// Increases with every “Live View” request – the window opens (again) on every change,
    /// also for the same device after the window was closed
    var liveViewRequest = 0
    /// Increases when the live view closes: the main window's toolbar is rebuilt (otherwise the
    /// Live View button keeps a stale dimmed look until the pointer passes over it)
    var toolbarGeneration = 0
    /// Devices for the firmware dialog / batch assistant
    var firmware: FirmwareModel?
    /// model|firmware → newer version on the device's track ("" = none, nil = not checked)
    var firmwareHints: [String: String] = [:]
    var updateChecking = false
    var batch: BatchModel?
    /// A newer release of the app (header hint), "" = none
    var updateTag = ""
    var updateNotice: String?
    /// Failure of a check the user started (alert)
    var updateError: String?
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
        case .preview:
            liveViewKey = key
            liveViewRequest += 1
        case .firmware:
            if firmware == nil { firmware = FirmwareModel(keys: [key], model: model) }
        default: break
        }
    }

    func openFirmware(_ model: DeviceList) {
        let devs = model.selectedDevices.filter(\.online)
        if let d = devs.first, devs.count == 1, model.requiresLogin(d) {
            return model.requestLogin(d.key, then: .firmware)
        }
        let keys = devs.map(\.key)
        if !keys.isEmpty { firmware = FirmwareModel(keys: keys, model: model) }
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
            model.showError(tr("Export failed"), error.localizedDescription)
        }
    }

    // MARK: - Firmware hint (list)

    /// Newer firmware on the device's track, for the firmware column.
    func firmwareHint(_ d: AxisDevice) -> String? {
        guard firmwareCheck, let v = firmwareHints[d.model + "|" + d.firmware], !v.isEmpty else { return nil }
        return tr(format: "axis.com has %@ on the current track", v)
    }

    /// Looks up once per model and firmware whether axis.com has a newer version on the track.
    func checkFirmware(_ d: AxisDevice) async {
        let k = d.model + "|" + d.firmware
        guard firmwareCheck, !d.model.isEmpty, !d.firmware.isEmpty, firmwareHints[k] == nil else { return }
        firmwareHints[k] = ""
        do {
            let (_, ch) = try await FirmwareCatalog.shared.choices(models: [d.model], firmware: d.firmware)
            firmwareHints[k] = ch.first { $0.labels.contains("Current track") }?.version.description ?? ""
        } catch {
            firmwareHints[k] = nil // try again later (offline?)
        }
    }

    // MARK: - App update check (ADR 0012)

    func startUpdateCheck() {
        let tag = prefs.updateTag
        if updateCheck, !tag.isEmpty, tag != prefs.dismissedUpdate, AppUpdate.isRelease(tag) { updateTag = tag }
        checkForUpdates(manual: false)
    }

    func checkForUpdates(manual: Bool) {
        guard updateCheck || manual, !updateChecking else { return }
        guard AppUpdate.isRelease(AppVersion.string) else {
            if manual { updateNotice = tr(format: "Version %@ is a development build; only releases check for updates", AppVersion.string) }
            return
        }
        guard manual || AppUpdate.due(last: prefs.updateCheckedAt) else { return }
        updateChecking = true
        Task {
            defer { updateChecking = false }
            do {
                let tag = try await AppUpdate.check(installed: AppVersion.string)
                prefs.updateCheckedAt = Date()
                prefs.updateTag = tag
                updateTag = tag.isEmpty || (!manual && tag == prefs.dismissedUpdate) ? "" : tag
                if manual { updateNotice = tag.isEmpty ? tr(format: "This is the latest version (%@)", AppVersion.string) : nil }
                if manual && !tag.isEmpty { showUpdate() }
            } catch {
                if manual { updateError = error.localizedDescription }
            }
        }
    }

    var showUpdateDialog = false

    func showUpdate() { showUpdateDialog = !updateTag.isEmpty }

    func dismissUpdate() {
        prefs.dismissedUpdate = updateTag
        updateTag = ""
    }
}
