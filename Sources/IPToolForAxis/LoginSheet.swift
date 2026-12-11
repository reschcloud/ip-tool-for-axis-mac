// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AxisCore
import SwiftUI

/// “Log In” – user name, password and optionally “use for all other devices”. Same grid as the
/// other dialogs.
struct LoginSheet: View {
    @Environment(DeviceList.self) private var model
    @State private var request: LoginRequest
    @State private var password = ""
    @FocusState private var passwordFocused: Bool

    init(request: LoginRequest) {
        _request = State(initialValue: request)
    }

    private var canSubmit: Bool { !request.user.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField(tr("User name"), text: $request.user)
                        .textContentType(.username)
                    SecureField(tr("Password"), text: $password)
                        .textContentType(.password)
                        .focused($passwordFocused)
                        .onSubmit(submit)
                    if let error = request.error {
                        Label {
                            Text(error).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        }
                    }
                    if request.unencrypted { HTTPWarning() }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("Log In")).font(.headline).foregroundStyle(.primary)
                        Text(request.title).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .textCase(nil)
                    .padding(.bottom, 4)
                }
                if request.otherCandidates > 0 {
                    Section {
                        Toggle(tr(format: "Also use these credentials for all other devices not logged in (%d)",
                                  request.otherCandidates), isOn: $request.forAll)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
            DialogButtons(applyTitle: tr("Log In"), canApply: canSubmit, cancel: { model.cancelLogin() }, apply: submit)
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .sheetSizing()
        .onAppear { passwordFocused = true }
    }

    private func submit() {
        guard canSubmit else { return }
        let req = request
        let pw = password
        Task { await model.submitLogin(req, password: pw) }
    }
}
