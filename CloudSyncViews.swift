import CoreData
import SwiftUI
import UIKit

struct CloudSyncSettingsSection: View {
    @Environment(\.managedObjectContext) private var context
    @ObservedObject private var sync = CloudSyncService.shared
    @State private var email = ""
    @State private var password = ""
    @State private var message: String?

    var body: some View {
        Section {
            if !sync.isConfigured {
                Text(sync.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if sync.email == nil {
                TextField("Email", text: $email)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                SecureField("Password", text: $password)
                Button("Sign In") {
                    Task { await signIn() }
                }
                .disabled(email.isEmpty || password.isEmpty || sync.isWorking)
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
                    sync.beginUpload(context: context)
                }
                .disabled(sync.isWorking)
                Button("Sync Now") {
                    Task { await runSync() }
                }
                .disabled(sync.isWorking)
                Button("Sign Out", role: .destructive) {
                    Task { await sync.signOut() }
                }
                .disabled(sync.isWorking)
            }
            if sync.isWorking {
                Text(sync.status)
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
            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        } header: {
            Text("Cloud Sync")
        } footer: {
            Text("Signing in uploads this device’s books. After that, changes sync when you open the app, come back to it, or edit your books. Sync Now still runs right away. Upload My Local Data sends everything again and lists each table’s row count, or the exact error. A newer row wins. Connect Grok after the first upload.")
        }
        .task {
            await sync.prepareSession()
            if sync.email != nil, !sync.didUpload {
                sync.beginUpload(context: context)
            }
        }
    }

    private func signIn() async {
        message = nil
        do {
            try await sync.signIn(email: email, password: password)
            password = ""
            sync.beginUpload(context: context)
        } catch {
            message = error.localizedDescription
        }
    }

    private func runSync() async {
        message = nil
        do {
            if sync.didUpload {
                try await sync.sync(context: context)
            } else {
                try await sync.uploadLocalData(context: context)
            }
        } catch {
            if sync.lastError == nil {
                message = error.localizedDescription
            }
        }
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
                Text("Sign in under Cloud Sync, upload this device, then create a pairing code.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if !sync.didUpload {
                Text("Upload this device’s books first. Grok reads the synced ledger, not a file sitting only on the phone.")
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

