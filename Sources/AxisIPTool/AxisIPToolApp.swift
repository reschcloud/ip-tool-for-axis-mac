// SPDX-License-Identifier: GPL-3.0-or-later

import AxisCore
import SwiftUI

@main
struct AxisIPToolApp: App {
    @State private var model = DeviceListModel()

    var body: some Scene {
        Window("Axis IP Tool", id: "main") {
            DeviceListView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 400)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button(tr("Refresh")) { model.refresh() }
                    .keyboardShortcut("r")
            }
        }
    }
}

/// State of the device list. Will be connected to the DiscoveryService in the next steps.
@MainActor @Observable
final class DeviceListModel {
    private(set) var registry = DeviceRegistry()
    var httpsOnly = false

    var devices: [AxisDevice] { registry.all }

    func refresh() {
        // TODO(step 4): start Bonjour + SSDP
    }
}

struct DeviceListView: View {
    @Environment(DeviceListModel.self) private var model
    @State private var selection = Set<String>()
    @State private var search = ""

    private var filtered: [AxisDevice] {
        guard !search.isEmpty else { return model.devices }
        return model.devices.filter { d in
            [d.name, d.hostname, d.ip, d.serial, d.model, d.firmware, d.connection,
             d.status(httpsOnly: model.httpsOnly).label]
                .contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var body: some View {
        Table(filtered, selection: $selection) {
            TableColumn(tr("Name"), value: \.name)
            TableColumn(tr("Host name"), value: \.hostname)
            TableColumn(tr("IP address"), value: \.ip)
            TableColumn(tr("Serial number"), value: \.serial)
            TableColumn(tr("Model"), value: \.model)
            TableColumn(tr("Firmware"), value: \.firmware)
            TableColumn(tr("Connection"), value: \.connection)
            TableColumn(tr("Status")) { d in Text(d.status(httpsOnly: model.httpsOnly).label) }
        }
        .overlay {
            if model.devices.isEmpty {
                ContentUnavailableView(tr("No devices found"), systemImage: "video.slash",
                                       description: Text(tr("Discovery is not implemented yet.")))
            }
        }
        .searchable(text: $search)
        .toolbar {
            Button { model.refresh() } label: { Label(tr("Refresh"), systemImage: "arrow.clockwise") }
        }
    }
}

extension AxisDevice: Identifiable {
    public var id: String { key }
}
