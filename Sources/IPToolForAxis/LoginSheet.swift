// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AxisCore
import SwiftUI

/// “Login required” – user name, password and optionally “use for all other devices”.
struct LoginSheet: View {
    @Environment(DeviceList.self) private var model
    @State private var request: LoginRequest
    @State private var password = ""
    @FocusState private var passwordFocused: Bool

    init(request: LoginRequest) {
        _request = State(initialValue: request)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("Login required")).font(.headline)
            Text(request.title).foregroundStyle(.secondary)
            if let error = request.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if request.unencrypted { HTTPWarning() }
            Form {
                TextField(tr("User name"), text: $request.user)
                    .textContentType(.username)
                SecureField(tr("Password"), text: $password)
                    .textContentType(.password)
                    .focused($passwordFocused)
                    .onSubmit(submit)
            }
            if request.otherCandidates > 0 {
                Toggle(tr(format: "Also use these credentials for all other devices not logged in (%d)",
                          request.otherCandidates), isOn: $request.forAll)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(tr("Cancel"), role: .cancel) { model.cancelLogin() }
                    .keyboardShortcut(.cancelAction)
                Button(tr("Log In"), action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(request.user.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { passwordFocused = true }
    }

    private func submit() {
        guard !request.user.trimmingCharacters(in: .whitespaces).isEmpty, !password.isEmpty else { return }
        let req = request
        let pw = password
        Task { await model.submitLogin(req, password: pw) }
    }
}
