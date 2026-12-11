// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Testing
@testable import AxisCore

@Suite struct LocalizationTests {
    @Test func lookup() {
        #expect(tr("Not logged in", .en) == "Not logged in")
        #expect(tr("Not logged in", .de) == "Nicht angemeldet")
        #expect(tr("unknown text", .de) == "unknown text")
        #expect(tr(format: "HTTP %d from %@", 404, "/x", lang: .de) == "HTTP 404 von /x")
        #expect(tr(format: "HTTP %d from %@", 404, "/x", lang: .en) == "HTTP 404 from /x")
    }

    /// Every status label is translated.
    @Test func statusLabelsTranslated() {
        let english = ["Offline", "No HTTPS", "No password set", "Wrong password", "Link-local address",
                       "Logged in", "Not logged in"]
        #expect(english.count == DeviceStatus.allCases.count)
        for e in english { #expect(germanTable[e] != nil, "\(e)") }
    }

    /// A translation must keep the same placeholders in the same order, or String(format:) crashes.
    @Test func placeholdersMatch() {
        let re = /%[@dsf]/
        for (en, de) in germanTable {
            #expect(en.matches(of: re).map { String($0.output) } == de.matches(of: re).map { String($0.output) },
                    "\(en)")
        }
    }
}
