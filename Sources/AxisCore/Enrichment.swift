// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// Anreicherung eines gefundenen Geräts: Modell/Firmware/Seriennummer, Werkszustand,
// gesperrte Geräteinfos und Protokoll (HTTPS/HTTP). Ohne Zugangsdaten.
// Vorlage: axis_ip_tool_linux/internal/axis/discovery.go (enrich, emit)

public enum Enrichment {
    /// Fragt das Gerät ab und liefert ein Teilergebnis zum Zusammenführen (`AxisDevice.merge`).
    /// Auch bei Zeitüberschreitung oder unerreichbarem Gerät kommt ein Ergebnis mit
    /// `enriched = true` (dann ohne Zustandsangaben); `nil` nur, wenn die Suche selbst
    /// abgebrochen wurde.
    public static func enrich(_ dev: AxisDevice, httpsOnly: Bool = false, httpsPort: Int = 443,
                              timeout: Duration = .seconds(6)) async -> AxisDevice? {
        let result = await withTaskGroup(of: Outcome.self, returning: AxisDevice?.self) { group in
            group.addTask { .done(await query(dev, httpsOnly: httpsOnly, httpsPort: httpsPort)) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return .timeout
            }
            // Nach Ablauf der Zeit die Abfrage abbrechen – sie liefert dann, was sie hat.
            for await outcome in group {
                group.cancelAll()
                if case let .done(upd) = outcome { return upd }
            }
            return nil
        }
        return Task.isCancelled ? nil : result
    }

    private enum Outcome: Sendable {
        case done(AxisDevice)
        case timeout
    }

    private static func query(_ dev: AxisDevice, httpsOnly: Bool, httpsPort: Int) async -> AxisDevice {
        let c = VapixClient(host: dev.ip, port: dev.port, httpsOnly: httpsOnly, httpsPort: httpsPort)
        var upd = AxisDevice(serial: dev.serial, ip: dev.ip, port: dev.port, enriched: true,
                             online: true, source: dev.source)
        var infoError: VapixError?
        do {
            let info = try await c.basicInfo()
            upd.model = info.model
            upd.firmware = info.firmware
            if !info.serial.isEmpty { upd.serial = info.serial }
        } catch {
            infoError = error as? VapixError ?? .failed(error.localizedDescription)
        }
        // Gesperrt = Geräteinfos verlangen eine Anmeldung (neuere Firmware nach Einrichtung)
        let locked = infoError?.isAuth == true
        if infoError == nil || locked { upd.locked = locked }
        var reachable = infoError == nil || locked
        if let needs = try? await c.needsInitialUser() {
            upd.needsSetup = needs
            reachable = true
        }
        // Protokoll nur melden, wenn das Gerät unter dieser Adresse geantwortet hat
        // (sonst erschiene z. B. eine tote Link-Local-Adresse als „HTTP“).
        let secure = await c.isSecure()
        if reachable || secure {
            upd.https = secure
        } else if infoError == .noHTTPS {
            upd.https = false
        }
        return upd
    }
}

/// Drosselt die Anreicherung: je Adresse (IP:Port) höchstens einmal pro `interval`.
public struct EnrichThrottle: Sendable {
    public var interval: TimeInterval
    private var last: [String: Date] = [:]

    public init(interval: TimeInterval = 30) { self.interval = interval }

    /// `true`, wenn das Gerät jetzt abgefragt werden soll (merkt sich dann den Zeitpunkt).
    public mutating func due(_ dev: AxisDevice, now: Date = Date()) -> Bool {
        let ep = dev.endpoint
        guard !ep.isEmpty else { return false }
        if let t = last[ep], now.timeIntervalSince(t) < interval { return false }
        last[ep] = now
        return true
    }
}
