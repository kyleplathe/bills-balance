import CoreData
import SwiftUI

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
            Text("Signing in uploads this device’s books. After that, changes sync when you open the app, come back to it, or edit your books. Sync Now still runs right away. Upload My Local Data sends everything again and lists each table’s row count, or the exact error. A newer row wins.")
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
