// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// Program version. It comes from the Git tag: the Makefile writes it into Info.plist, which
/// is embedded in the CLI binary too (__TEXT,__info_plist). Without it (swift run, tests):
/// "dev".
public enum AppVersion {
    public static let string: String =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
}
