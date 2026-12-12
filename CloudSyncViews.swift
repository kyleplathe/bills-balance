import CoreData
import SwiftUI

struct CloudSyncSettingsSection: View {
    @Environment(\.managedObjectContext) private var context
    @ObservedObject private var sync = CloudSyncService.shared
    @State private var email = ""
    @State private var password = ""
    @State private var showingUpload = false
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
                Button("Upload My Local Data") { showingUpload = true }
                Button("Sync Now") {
                    Task { await runSync() }
                }
                Button("Sign Out", role: .destructive) {
                    Task { await sync.signOut() }
                }
            }
            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Cloud Sync")
        } footer: {
            Text("The app works signed out. Upload sends this device’s books to your account. Later sync keeps both copies, and a newer row wins.")
        }
        .sheet(isPresented: $showingUpload) {
            CloudUploadSheet()
        }
        .task {
            await sync.prepareSession()
        }
    }

    private func signIn() async {
        do {
            try await sync.signIn(email: email, password: password)
            password = ""
            message = "Signed in. Upload this device when you are ready."
        } catch {
            message = error.localizedDescription
        }
    }

    private func runSync() async {
        do {
            try await sync.sync(context: context)
            message = sync.status
        } catch {
            message = error.localizedDescription
        }
    }
}

struct CloudUploadSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var context
    @ObservedObject private var sync = CloudSyncService.shared
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(sync.localCounts(context: context), id: \.0) { row in
                        LabeledContent(row.0, value: "\(row.1)")
                    }
                } header: {
                    Text("On this device")
                } footer: {
                    Text("Upload adds or updates these rows in your account. It does not delete anything already stored there.")
                }
                if let message {
                    Section {
                        Text(message)
                    }
                }
            }
            .navigationTitle("Upload My Local Data")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                    .accessibilityLabel("Close")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Upload") {
                        Task { await upload() }
                    }
                    .disabled(sync.isWorking)
                }
            }
        }
    }

    private func upload() async {
        do {
            try await sync.uploadLocalData(context: context)
            message = "Uploaded."
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }
}
