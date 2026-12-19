import SwiftUI

struct PrivacyPolicyView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    policySection("Your data stays on this device") {
                        "Bills & Balance is a local-first checkbook. Accounts, bills, income, and transactions are stored on your iPhone or iPad using Core Data. You can use the app without an account."
                    }
                    policySection("Optional cloud account") {
                        AppLegal.cloudSyncSummary + " We do not sell data. CoinGecko price requests stay identity-free."
                    }
                    policySection("Connect Grok") {
                        AppLegal.grokSummary + " A pairing code expires after 10 minutes. You can stop using Grok at any time by signing out or by not creating another code."
                    }
                    policySection("Backup") {
                        "Export Backup writes a file you choose to save in Files, iCloud Drive, or another app. The file includes accounts, transactions, bills, and income. Nothing is uploaded unless you share that file."
                    }
                    policySection("Lock") {
                        "Optional Face ID or device passcode lock keeps the app closed until you unlock it. That preference stays on this device. We never see your biometrics."
                    }
                    policySection("Notifications") {
                        "Bill reminders use Apple’s notification system on this device. Permission is optional. Skip during onboarding if you do not want the prompt yet; you can enable reminders later in Manage Bills."
                    }
                    policySection("Bitcoin prices") {
                        "If you add a digital wallet set to Bitcoin, the app may fetch public market prices from CoinGecko. That request does not include your balances, bills, or identity. Bitcoin features stay hidden until you opt in."
                    }
                    policySection("What we do not collect") {
                        "Signed out, we do not collect contact info, financial info, location, or analytics. We do not sell data. We do not use tracking. Email and financial info are sent only when you turn on cloud sync."
                    }
                    policySection("Contact") {
                        "Questions: open a support issue from Manage Accounts."
                    }
                    Text("Last updated December 18, 2026")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .navigationTitle("Privacy Policy")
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
            }
        }
    }

    private func policySection(_ title: String, text: () -> String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
            Text(text())
                .font(.body)
                .foregroundStyle(.secondary)
        }
    }
}
