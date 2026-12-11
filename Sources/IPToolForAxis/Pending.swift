// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AxisCore
import SwiftUI

// Placeholders until live view, firmware and the update check are ported.
extension AppState {
    func firmwareHint(_ d: AxisDevice) -> String? { nil }
    func showUpdate() {}
    func checkForUpdates(manual: Bool) {}
}

struct LiveViewWindow: View {
    var body: some View { Text(tr("Live view")) }
}
