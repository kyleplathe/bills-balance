import CoreData
import SwiftUI
import UIKit

struct CloudSyncStatusLabel: View {
    @ObservedObject private var sync = CloudSyncService.shared
    var alignment: Alignment = .leading
    var color: Color = .secondary

    var body: some View {
        if sync.email != nil {
            TimelineView(.periodic(from: sync.lastSync ?? Date(timeIntervalSinceReferenceDate: 0), by: 60)) { context in
                Text(statusText(at: max(context.date, Date())))
                    .font(.caption)
                    .foregroundStyle(color)
                    .lineLimit(alignment == .leading ? nil : 1)
                    .frame(maxWidth: alignment == .trailing ? nil : .infinity, alignment: alignment)
            }
        }
    }

    private func statusText(at now: Date) -> String {
        if sync.isWorking {
            return "Syncing…"
        }
        if sync.lastError != nil {
            return "Sync failed"
        }
        guard let lastSync = sync.lastSync else {
            return "Not synced yet"
        }

        let elapsed = now.timeIntervalSince(lastSync)
        if elapsed < 60 {
            return "Synced just now"
        }

        var components = DateComponents()
        if elapsed < 3600 {
            components.minute = -Int(elapsed / 60)
        } else if elapsed < 86400 {
            components.hour = -Int(elapsed / 3600)
        } else {
            components.day = -Int(elapsed / 86400)
        }

        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.dateTimeStyle = .numeric
        return "Synced \(formatter.localizedString(from: components))"
    }
}

struct CloudSyncSettingsSection: View {
    @Environment(\.managedObjectContext) private var context
    @ObservedObject private var sync = CloudSyncService.shared
    @State private var email = ""
    @State private var password = ""
    @State private var recoveryCode = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var authMode: AuthMode = .signIn
    @State private var isRecovering = false
    @State private var message: String?
    @State private var notice: String?

    private enum AuthMode {
        case signIn
        case recoverEmail
        case recoverCode
    }

    var body: some View {
        Section {
            if !sync.isConfigured {
                Text(sync.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if sync.email == nil {
                signedOutFields
            } else {
                LabeledContent("Account", value: sync.email ?? "")
                if let last = sync.lastSync {
                    LabeledContent("Last sync", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                ForEach(sync.localCounts(context: context), id: \.0) { row in
                    LabeledContent(row.0, value: "\(row.1)")
                }
                Button("Upload My Local Data") {
                    message = nil
                    notice = nil
                    sync.beginUpload(context: context)
                }
                .disabled(sync.isWorking)
                Button("Sync Now") {
                    Task { await runSync() }
                }
                .disabled(sync.isWorking)
                Button("Sign Out", role: .destructive) {
                    Task { await sync.signOut() }
                    resetAuthForm()
                }
                .disabled(sync.isWorking)
            }
            if sync.isWorking || isRecovering {
                Text(isRecovering ? recoveryProgressText : sync.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let summary = sync.uploadSummary {
                Text(summary)
                    .font(.footnote)
                    .textSelection(.enabled)
            }
            if let error = sync.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            if let notice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        } header: {
            Text("Cloud Sync")
        } footer: {
            Text("Signing in syncs this device with your cloud books. A blank iPhone or iPad pulls the existing copy first, then later changes sync both ways. Sync Now runs right away. Upload My Local Data sends everything again and lists each table’s row count, or the exact error. A newer row wins. Connect Grok after the first sync.")
        }
        .task {
            await sync.prepareSession()
            if sync.email != nil, !sync.didUpload {
                sync.beginSync(context: context)
            }
        }
    }

    @ViewBuilder
    private var signedOutFields: some View {
        switch authMode {
        case .signIn:
            TextField("Email", text: $email)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Password", text: $password)
                .textContentType(.password)
            Button("Sign In") {
                Task { await signIn() }
            }
            .disabled(email.isEmpty || password.isEmpty || sync.isWorking || isRecovering)
            Button("Forgot password?") {
                message = nil
                notice = nil
                password = ""
                authMode = .recoverEmail
            }
            .disabled(sync.isWorking || isRecovering)
        case .recoverEmail:
            TextField("Email", text: $email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Send reset code") {
                Task { await sendResetCode() }
            }
            .disabled(!CloudPasswordRecovery.isValidEmail(email) || isRecovering)
            Button("Back to Sign In") {
                message = nil
                notice = nil
                authMode = .signIn
            }
            .disabled(isRecovering)
        case .recoverCode:
            TextField("Email", text: $email)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("6-digit code", text: $recoveryCode)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .textInputAutocapitalization(.never)
                .onChange(of: recoveryCode) { _, value in
                    let normalized = CloudPasswordRecovery.normalizedOTP(value)
                    if normalized != value {
                        recoveryCode = normalized
                    }
                }
            SecureField("New password", text: $newPassword)
                .textContentType(.newPassword)
            SecureField("Confirm new password", text: $confirmPassword)
                .textContentType(.newPassword)
            Button("Reset password") {
                Task { await resetPassword() }
            }
            .disabled(!canSubmitRecovery || isRecovering)
            Button("Send a new code") {
                Task { await sendResetCode() }
            }
            .disabled(!CloudPasswordRecovery.isValidEmail(email) || isRecovering)
            Button("Back to Sign In") {
                message = nil
                notice = nil
                clearRecoverySecrets()
                authMode = .signIn
            }
            .disabled(isRecovering)
        }
    }

    private var canSubmitRecovery: Bool {
        CloudPasswordRecovery.isValidEmail(email)
            && CloudPasswordRecovery.isValidOTP(recoveryCode)
            && CloudPasswordRecovery.passwordProblem(newPassword, confirmation: confirmPassword) == nil
    }

    private var recoveryProgressText: String {
        (authMode == .recoverEmail || (authMode == .recoverCode && recoveryCode.isEmpty))
            ? "Sending reset code…"
            : "Updating password…"
    }

    private func signIn() async {
        message = nil
        notice = nil
        do {
            try await sync.signIn(email: email, password: password)
            password = ""
            sync.beginSync(context: context)
        } catch {
            message = error.localizedDescription
        }
    }

    private func sendResetCode() async {
        message = nil
        notice = nil
        isRecovering = true
        defer { isRecovering = false }
        do {
            try await sync.requestPasswordReset(email: email)
            recoveryCode = ""
            authMode = .recoverCode
            notice = "If that email has an account, a 6-digit code is on the way. Enter it here with a new password."
        } catch {
            message = error.localizedDescription
        }
    }

    private func resetPassword() async {
        message = nil
        notice = nil
        if let problem = CloudPasswordRecovery.passwordProblem(newPassword, confirmation: confirmPassword) {
            message = problem
            return
        }
        isRecovering = true
        defer { isRecovering = false }
        do {
            try await sync.completePasswordReset(
                email: email,
                code: recoveryCode,
                newPassword: newPassword,
                confirmation: confirmPassword
            )
            clearRecoverySecrets()
            password = ""
            authMode = .signIn
            notice = "Password updated. Syncing this device…"
            sync.beginSync(context: context)
        } catch {
            message = error.localizedDescription
        }
    }

    private func runSync() async {
        message = nil
        notice = nil
        do {
            try await sync.sync(context: context)
        } catch {
            if sync.lastError == nil {
                message = error.localizedDescription
            }
        }
    }

    private func clearRecoverySecrets() {
        recoveryCode = ""
        newPassword = ""
        confirmPassword = ""
    }

    private func resetAuthForm() {
        password = ""
        clearRecoverySecrets()
        authMode = .signIn
        message = nil
        notice = nil
    }
}

struct GrokPairingSection: View {
    @ObservedObject private var sync = CloudSyncService.shared
    @State private var issued: GrokPairing.IssuedCode?
    @State private var message: String?
    @State private var isIssuing = false

    var body: some View {
        Section {
            if !sync.isConfigured {
                Text("Cloud sync has to be configured before Grok can connect.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if sync.email == nil {
                Text("Sign in under Cloud Sync, sync this device, then create a pairing code.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if !CloudSyncHandshake.grokPairingAllowed(isSignedIn: true, didCompleteHandshake: sync.didUpload) {
                Text("Sync this device’s books first. Grok reads the synced ledger, including books pulled onto a blank iPhone or iPad.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Button(issued == nil ? "Create Pairing Code" : "Create New Pairing Code") {
                    Task { await issueCode() }
                }
                .disabled(isIssuing || sync.isWorking)
                if let issued {
                    LabeledContent("Pairing code", value: GrokPairing.display(issued.code))
                        .textSelection(.enabled)
                    LabeledContent("Expires", value: issued.expiresAt.formatted(date: .omitted, time: .shortened))
                    Button("Copy Pairing Code") {
                        UIPasteboard.general.string = issued.code
                    }
                }
                LabeledContent("Grok connector", value: GrokPairing.mcpURL)
                    .textSelection(.enabled)
                Button("Copy Connector URL") {
                    UIPasteboard.general.string = GrokPairing.mcpURL
                }
            }
            if isIssuing {
                Text("Creating a pairing code…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        } header: {
            Text("Connect Grok")
        } footer: {
            Text("Grok can read balances, upcoming bills, and cleared versus available money, then help you stay ahead of what the bank has not settled yet. Add the connector URL in Grok, enter the pairing code when asked, and keep write access only if you want Grok to record bills or payments. Codes last 10 minutes. Grok is a trademark of xAI. Bills & Balance is not affiliated with xAI.")
        }
    }

    private func issueCode() async {
        message = nil
        isIssuing = true
        defer { isIssuing = false }
        do {
            issued = try await sync.issueGrokPairingCode()
        } catch {
            message = error.localizedDescription
        }
    }
}
