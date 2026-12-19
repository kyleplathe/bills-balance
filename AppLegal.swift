import Foundation

enum AppLegal {
    static let privacyPolicyURL = URL(string: "https://github.com/kyleplathe/bills-balance/blob/main/PRIVACY.md")!
    static let supportURL = URL(string: "https://github.com/kyleplathe/bills-balance/issues")!
    static let cloudSyncSummary = "Optional sign-in stores your ledger in your Supabase project under row level security. Email and financial info are collected only when sync is on."
    static let grokSummary = "After you upload, you can create a short-lived pairing code and connect Grok. Grok then reads and, if you allow it, updates the synced books. Grok is a trademark of xAI. Bills & Balance is not affiliated with xAI."
}
