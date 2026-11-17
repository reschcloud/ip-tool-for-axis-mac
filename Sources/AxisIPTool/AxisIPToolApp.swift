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
                Button("Aktualisieren") { model.refresh() }
                    .keyboardShortcut("r")
            }
        }
    }
}

/// Zustand der Geräteliste. Wird in den nächsten Schritten an den DiscoveryService angebunden.
@MainActor @Observable
final class DeviceListModel {
    private(set) var registry = DeviceRegistry()
    var httpsOnly = false

    var devices: [AxisDevice] { registry.all }

    func refresh() {
        // TODO(Schritt 4): Bonjour + SSDP starten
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
             d.status(httpsOnly: model.httpsOnly)]
                .contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var body: some View {
        Table(filtered, selection: $selection) {
            TableColumn("Name", value: \.name)
            TableColumn("Hostname", value: \.hostname)
            TableColumn("IP-Adresse", value: \.ip)
            TableColumn("Seriennummer", value: \.serial)
            TableColumn("Modell", value: \.model)
            TableColumn("Firmware", value: \.firmware)
            TableColumn("Verbindung", value: \.connection)
            TableColumn("Status") { d in Text(d.status(httpsOnly: model.httpsOnly)) }
        }
        .overlay {
            if model.devices.isEmpty {
                ContentUnavailableView("Keine Geräte gefunden", systemImage: "video.slash",
                                       description: Text("Die Suche ist noch nicht umgesetzt."))
            }
        }
        .searchable(text: $search)
        .toolbar {
            Button { model.refresh() } label: { Label("Aktualisieren", systemImage: "arrow.clockwise") }
        }
    }
}

extension AxisDevice: Identifiable {
    public var id: String { key }
}
