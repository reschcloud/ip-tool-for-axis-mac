// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AxisCore

// Temporary until the batch, firmware and PTZ commands are ported.
func cmdBatch(_ args: [String]) async throws { throw UsageError(tr(format: "“%@” is not implemented yet", "batch")) }
func cmdFirmware(_ args: [String]) async throws { throw UsageError(tr(format: "“%@” is not implemented yet", "firmware")) }
func cmdPTZ(_ args: [String]) async throws { throw UsageError(tr(format: "“%@” is not implemented yet", "ptz")) }
