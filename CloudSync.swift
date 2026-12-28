import CoreData
import Foundation
import Supabase

enum SupabaseConfig {
    static var url: URL? {
        parseURL(Bundle.main.object(forInfoDictionaryKey: "SUPABASE_URL") as? String)
    }

    static var anonKey: String? {
        parseKey(Bundle.main.object(forInfoDictionaryKey: "SUPABASE_ANON_KEY") as? String)
    }

    static func parseURL(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, !trimmed.contains("$("),
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func parseKey(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, !trimmed.contains("$("),
              !trimmed.hasPrefix("sb_secret_") else { return nil }
        return trimmed
    }

    static var isConfigured: Bool { url != nil && anonKey != nil }
}

enum CloudDeletionQueue {
    private static let key = "cloud.pendingDeletions"

    /// Keeps a local tombstone until the live Supabase row is gone. The remote tombstone is written only after that delete succeeds.
    static func record(entity: String, id: UUID, deletedAt: Date = Date()) {
        CloudDirtySet.clear(id)
        var rows = pending.filter { row in
            row["entity"] != entity || row["id"]?.caseInsensitiveCompare(id.uuidString) != .orderedSame
        }
        rows.append([
            "entity": entity,
            "id": id.uuidString,
            "deleted_at": CloudSyncDates.format(deletedAt)
        ])
        UserDefaults.standard.set(rows, forKey: key)
    }

    static var pending: [[String: String]] {
        UserDefaults.standard.array(forKey: key) as? [[String: String]] ?? []
    }

    static func contains(_ id: UUID) -> Bool {
        let needle = id.uuidString.lowercased()
        return pending.contains { $0["id"]?.lowercased() == needle }
    }

    static func deletedAt(for id: UUID) -> Date? {
        let needle = id.uuidString.lowercased()
        guard let raw = pending.first(where: { $0["id"]?.lowercased() == needle })?["deleted_at"] else { return nil }
        return CloudSyncDates.parse(raw)
    }

    static func clear(_ id: String) {
        let needle = id.lowercased()
        let rows = pending.filter { $0["id"]?.lowercased() != needle }
        UserDefaults.standard.set(rows, forKey: key)
    }

    static func tombstoneBody(entity: String, id: String, userId: String, deletedAt: String) -> [String: String] {
        [
            "id": id,
            "user_id": userId,
            "entity": entity,
            "deleted_at": deletedAt
        ]
    }
}

/// Row ids with local edits that have not been acknowledged by a successful push.
enum CloudDirtySet {
    private static let key = "cloud.dirtyRowIDs"

    static func mark(_ id: UUID) {
        var ids = Set(stored)
        ids.insert(id.uuidString.lowercased())
        UserDefaults.standard.set(Array(ids), forKey: key)
    }

    static func contains(_ id: UUID) -> Bool {
        stored.contains(id.uuidString.lowercased())
    }

    static func clear(_ id: UUID) {
        clear(id.uuidString)
    }

    static func clear(_ id: String) {
        guard let uuid = UUID(uuidString: id) else { return }
        var ids = Set(stored)
        ids.remove(uuid.uuidString.lowercased())
        UserDefaults.standard.set(Array(ids), forKey: key)
    }

    static func clear(payloads: [[String: Any]]) {
        for payload in payloads {
            if let id = payload["id"] as? String {
                clear(id)
            }
        }
    }

    static var isEmpty: Bool { stored.isEmpty }

    private static var stored: [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }
}

/// Captures sync metadata so a failed local deletion can be rolled back completely.
enum CloudDeletionMetadata {
    private static let keys = ["cloud.pendingDeletions", "cloud.dirtyRowIDs"]

    static func capture() -> [String: Any] {
        var result: [String: Any] = [:]
        for key in keys {
            if let value = UserDefaults.standard.object(forKey: key) {
                result[key] = value
            }
        }
        return result
    }

    static func restore(_ values: [String: Any]) {
        for key in keys {
            if let value = values[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }
}

enum CloudLocalChange {
    static func markUnsynced(_ object: NSManagedObject) {
        if object.entity.attributesByName["updatedAt"] != nil {
            object.setValue(Date(), forKey: "updatedAt")
        }
        if let id = object.value(forKey: "id") as? UUID {
            CloudDirtySet.mark(id)
        }
    }

    static func enqueuePush() {
        Task { @MainActor in
            CloudSyncService.shared.enqueuePushAfterLocalChange()
        }
    }
}

extension Notification.Name {
    /// Posted on the main actor after a pull writes remote rows into Core Data.
    static let cloudSyncDidApplyRemoteChanges = Notification.Name("cloudSyncDidApplyRemoteChanges")
}

/// Decides whether an automatic sync should start. Manual sync and pull-to-refresh do not use this.
enum CloudSyncScheduling {
    static let automaticCooldown: TimeInterval = 30
    static let saveDebounce: TimeInterval = 2

    static func shouldRunAutomatic(
        isWorking: Bool,
        isSignedIn: Bool,
        didCompleteHandshake _: Bool,
        lastStarted: Date?,
        now: Date,
        cooldown: TimeInterval = automaticCooldown
    ) -> Bool {
        // Signed-in devices sync even before the first handshake finishes, so a blank
        // second device can pull cloud books without uploading local rows first.
        guard isSignedIn, !isWorking else { return false }
        if let lastStarted, now.timeIntervalSince(lastStarted) < cooldown { return false }
        return true
    }

    /// Remote pulls save Core Data too. Those saves must not schedule another sync.
    static func shouldScheduleSaveSync(applyingRemoteChanges: Bool, isSignedIn: Bool, didCompleteHandshake _: Bool) -> Bool {
        !applyingRemoteChanges && isSignedIn
    }
}

/// Sign-in, Sync Now, and Connect Grok after a pull-first start on a blank device.
enum CloudSyncHandshake {
    /// Sign-in always starts a two-way sync. Local row count is never a prerequisite.
    static func startsWithTwoWaySync(localRowCount _: Int) -> Bool {
        true
    }

    /// Zero local rows must not block pull, Sync Now, or marking the device ready.
    static func emptyLocalBlocksSync(localRowCount _: Int) -> Bool {
        false
    }

    /// Manual Sync Now is two-way whenever the user is signed in, including after an empty start.
    static func manualSyncIsTwoWay(isSignedIn: Bool, didCompleteHandshake _: Bool, localRowCount _: Int) -> Bool {
        isSignedIn
    }

    /// A full upload of zero local rows is a no-op, not a failure, and must not delete cloud data.
    static func emptyLocalUploadIsFailure(uploadedCount: Int) -> Bool {
        uploadedCount < 0
    }

    /// Connect Grok after this device has finished its first two-way sync, including a pull-only start.
    static func grokPairingAllowed(isSignedIn: Bool, didCompleteHandshake: Bool) -> Bool {
        isSignedIn && didCompleteHandshake
    }

    /// First successful two-way sync marks the device ready even when it started with no local rows.
    static func shouldMarkReady(syncSucceeded: Bool, localRowCountAtStart _: Int) -> Bool {
        syncSucceeded
    }
}

/// In-app password recovery. The reset email must include `{{ .Token }}` so the 6-digit code stays in the app.
enum CloudPasswordRecovery {
    static let otpLength = 6
    static let minimumPasswordLength = 6

    static func normalizedEmail(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func isValidEmail(_ raw: String) -> Bool {
        let email = normalizedEmail(raw)
        guard let at = email.firstIndex(of: "@"), at != email.startIndex else { return false }
        let domain = email[email.index(after: at)...]
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".") && !email.contains(" ")
    }

    static func normalizedOTP(_ raw: String) -> String {
        String(raw.filter(\.isNumber).prefix(otpLength))
    }

    static func isValidOTP(_ raw: String) -> Bool {
        normalizedOTP(raw).count == otpLength
    }

    static func passwordProblem(_ password: String, confirmation: String) -> String? {
        if password.count < minimumPasswordLength {
            return "Use at least \(minimumPasswordLength) characters for the new password."
        }
        if password != confirmation {
            return "The new passwords do not match."
        }
        return nil
    }
}

/// Server timestamps and the local cursors that make the next sync a delta.
enum CloudSyncWatermark {
    /// Re-read this much history so a row committed during the previous request is not missed.
    static let overlap: TimeInterval = 120

    static func pullSince(stored: Date?) -> Date? {
        stored?.addingTimeInterval(-overlap)
    }

    static func advance(stored: Date?, rows: [[String: Any]], key: String) -> Date? {
        let newest = rows.compactMap { CloudSyncDates.parse($0[key]) }.max()
        switch (stored, newest) {
        case let (old?, new?): return max(old, new)
        case let (nil, new?): return new
        case let (old?, nil): return old
        case (nil, nil): return nil
        }
    }

    /// `nil` watermark means a full push (first sync, or after sign-out cleared the cursor).
    static func needsPush(updatedAt: Date?, createdAt: Date?, since watermark: Date?, isDirty: Bool = false) -> Bool {
        if isDirty { return true }
        guard let watermark else { return true }
        let cutoff = watermark.addingTimeInterval(-overlap)
        guard let stamp = updatedAt ?? createdAt else { return true }
        return stamp >= cutoff
    }
}

enum CloudSyncPush {
    /// Tombstoned ids stay local-only until the server confirms the delete. Dirty rows always go up.
    static func shouldUpload(id: UUID?, isDirty: Bool, updatedAt: Date?, createdAt: Date?, since watermark: Date?) -> Bool {
        if let id, CloudDeletionQueue.contains(id) { return false }
        return CloudSyncWatermark.needsPush(updatedAt: updatedAt, createdAt: createdAt, since: watermark, isDirty: isDirty)
    }
}

/// Remote deletion steps. The live row is removed before `public.deletions` is written,
/// so a failed DELETE cannot tell other devices that a still-live row is gone.
@MainActor
protocol CloudDeletionRemote {
    func detachAccountReferences(accountID: String, updatedAt: String) async throws
    func deleteLedgerEntries(accountID: String) async throws
    func detachBillReferences(billID: String, updatedAt: String) async throws
    func deleteLiveRow(entity: String, id: String) async throws
    func upsertTombstone(entity: String, id: String, userId: String, deletedAt: String) async throws
    func revokeTombstone(entity: String, id: String) async throws
}

@MainActor
enum CloudDeletionPush {
    struct Outcome: Equatable {
        var clearedIDs: [String]
        var failures: [String]
    }

    /// Children go first so a parent delete is not blocked by leftover references.
    static let entityOrder = ["ledger_entry", "import_batch", "bill", "paycheck", "category", "account"]

    /// A failed deletion must not skip pull or the rest of two-way sync.
    static let deletionFailureBlocksPull = false

    static func ordered(_ rows: [[String: String]]) -> [[String: String]] {
        rows.enumerated().sorted { lhs, rhs in
            let left = rank(lhs.element["entity"])
            let right = rank(rhs.element["entity"])
            if left != right { return left < right }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    static func liveDeletePath(entity: String, id: String) -> String {
        "\(remoteTable(for: entity))?id=eq.\(id)"
    }

    static func tombstoneUpsertPath() -> String {
        "deletions?on_conflict=user_id,entity,id"
    }

    static func tombstoneRevokePath(entity: String, id: String) -> String {
        "deletions?id=eq.\(id)&entity=eq.\(entity)"
    }

    static func detachAccountPath(table: String, accountID: String) -> String {
        "\(table)?account_id=eq.\(accountID)"
    }

    static func ledgerEntriesForAccountPath(accountID: String) -> String {
        "ledger_entries?account_id=eq.\(accountID)"
    }

    static func detachBillPath(billID: String) -> String {
        "ledger_entries?bill_id=eq.\(billID)"
    }

    static func remoteTable(for entity: String) -> String {
        switch entity {
        case "account": return "accounts"
        case "bill": return "bills"
        case "paycheck": return "paychecks"
        case "ledger_entry": return "ledger_entries"
        case "category": return "categories"
        case "import_batch": return "import_batches"
        default: return entity
        }
    }

    /// Deletes the live row first, then publishes the tombstone. A failed live delete
    /// revokes any leftover tombstone and leaves the local queue entry for retry.
    static func push(
        pending: [[String: String]],
        userId: String,
        remote: CloudDeletionRemote
    ) async -> Outcome {
        var clearedIDs: [String] = []
        var failures: [String] = []
        for row in ordered(pending) {
            guard let entity = row["entity"], let id = row["id"] else { continue }
            let deletedAt = row["deleted_at"] ?? CloudSyncDates.format(Date())
            do {
                try await prepareParentDelete(entity: entity, id: id, remote: remote)
                try await remote.deleteLiveRow(entity: entity, id: id)
            } catch {
                if entity != "bill" {
                    try? await remote.revokeTombstone(entity: entity, id: id)
                }
                failures.append("Cloud sync deletion failed for \(entity) \(id): \(error.localizedDescription)")
                continue
            }
            do {
                try await remote.upsertTombstone(entity: entity, id: id, userId: userId, deletedAt: deletedAt)
                clearedIDs.append(id)
            } catch {
                failures.append("Cloud sync deletion failed for \(entity) \(id): \(error.localizedDescription)")
            }
        }
        return Outcome(clearedIDs: clearedIDs, failures: failures)
    }

    private static func prepareParentDelete(
        entity: String,
        id: String,
        remote: CloudDeletionRemote
    ) async throws {
        let detachedAt = CloudSyncDates.format(Date())
        switch entity {
        case "account":
            try await remote.deleteLedgerEntries(accountID: id)
            try await remote.detachAccountReferences(accountID: id, updatedAt: detachedAt)
        case "bill":
            try await remote.detachBillReferences(billID: id, updatedAt: detachedAt)
        default:
            break
        }
    }

    private static func rank(_ entity: String?) -> Int {
        guard let entity, let index = entityOrder.firstIndex(of: entity) else {
            return entityOrder.count
        }
        return index
    }
}

/// Conflict rule for one remote row. New inserts always accept the server payload,
/// even when Core Data has already stamped `updatedAt` to "now".
/// An unpushed local edit is kept when it is at least as new as the server.
/// A newer server `updated_at` wins, matching `private.guard_row()` last-write-wins.
enum CloudSyncMerge {
    static func shouldApplyRemote(
        isNew: Bool,
        isUnappliedShell: Bool,
        localUpdated: Date?,
        remoteUpdated: Date?,
        hasUnpushedChanges: Bool = false
    ) -> Bool {
        if isNew || isUnappliedShell { return true }
        let local = localUpdated ?? .distantPast
        let remote = remoteUpdated ?? .distantPast
        if remote > local { return true }
        if remote < local { return false }
        return !hasUnpushedChanges
    }

    /// A server tombstone deletes the local row unless this device has a newer unpushed edit.
    static func shouldApplyRemoteTombstone(
        localUpdated: Date?,
        tombstoneDeletedAt: Date?,
        hasUnpushedChanges: Bool,
        entity: String? = nil
    ) -> Bool {
        if entity == "bill" { return true }
        guard let deleted = tombstoneDeletedAt else { return true }
        let local = localUpdated ?? .distantPast
        if hasUnpushedChanges && local > deleted { return false }
        return deleted >= local
    }
}

/// Columns that were dropped from partial updates, so the server row never changed.
struct LedgerStatusUpdate: Encodable, Equatable {
    var pending: Bool
    var isReconciled: Bool

    enum CodingKeys: String, CodingKey {
        case pending
        case isReconciled = "is_reconciled"
    }

    var row: [String: Any] {
        [
            CodingKeys.pending.rawValue: pending,
            CodingKeys.isReconciled.rawValue: isReconciled
        ]
    }
}

struct BillPaymentUpdate: Encodable, Equatable {
    var isPaid: Bool
    var paidDate: String?

    enum CodingKeys: String, CodingKey {
        case isPaid = "is_paid"
        case paidDate = "paid_date"
    }

    var row: [String: Any] {
        var payload: [String: Any] = [CodingKeys.isPaid.rawValue: isPaid]
        if let paidDate {
            payload[CodingKeys.paidDate.rawValue] = paidDate
        } else {
            payload[CodingKeys.paidDate.rawValue] = NSNull()
        }
        return payload
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isPaid, forKey: .isPaid)
        if let paidDate {
            try container.encode(paidDate, forKey: .paidDate)
        } else {
            try container.encodeNil(forKey: .paidDate)
        }
    }
}

enum CloudSyncDates {
    static func parse(_ value: Any?) -> Date? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if isDateOnly(trimmed) {
            return parseDay(trimmed)
        }
        return parseTimestamp(trimmed)
    }

    /// UTC timestamp safe to drop into a PostgREST query (`Z`, no `+` offset).
    static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        var text = formatter.string(from: date)
        if text.hasSuffix("+00:00") {
            text = String(text.dropLast(6)) + "Z"
        }
        return text
    }

    private static func isDateOnly(_ raw: String) -> Bool {
        raw.count == 10 && !raw.contains("T") && !raw.contains(" ") && !raw.contains(":")
    }

    private static func parseDay(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: raw)
    }

    /// Accepts Supabase `timestamptz` values, including microseconds (`2026-12-13T00:31:27.896532+00:00`)
    /// and the space-separated form Postgres sometimes returns.
    private static func parseTimestamp(_ raw: String) -> Date? {
        var text = raw.replacingOccurrences(of: " ", with: "T")
        let timeZone: TimeZone
        if text.hasSuffix("Z") {
            text.removeLast()
            timeZone = TimeZone(secondsFromGMT: 0)!
        } else if let parsed = consumeTimeZone(from: &text) {
            timeZone = parsed
        } else {
            timeZone = TimeZone(secondsFromGMT: 0)!
        }

        var fraction = 0.0
        if let dot = text.firstIndex(of: ".") {
            let digits = text[text.index(after: dot)...].prefix { $0.isNumber }
            if !digits.isEmpty, let value = Double("0." + digits) {
                fraction = value
            }
            text = String(text[..<dot])
        }

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        guard let base = formatter.date(from: text) else { return nil }
        return base.addingTimeInterval(fraction)
    }

    private static func consumeTimeZone(from text: inout String) -> TimeZone? {
        guard let match = text.range(of: #"([+-])(\d{2})(?::?(\d{2}))?$"#, options: .regularExpression) else {
            return nil
        }
        let raw = String(text[match])
        text.removeSubrange(match)
        let sign: Int = raw.first == "-" ? -1 : 1
        let digits = raw.dropFirst().replacingOccurrences(of: ":", with: "")
        guard digits.count == 2 || digits.count == 4 else { return nil }
        let hours = Int(digits.prefix(2)) ?? 0
        let minutes = digits.count == 4 ? (Int(digits.suffix(2)) ?? 0) : 0
        return TimeZone(secondsFromGMT: sign * (hours * 3600 + minutes * 60))
    }
}

/// PostgREST paths. Pages are keyed by `id` so a 1,000-row cap cannot drop the newest `updated_at`s,
/// and so timestamps (which contain `.`) never have to be embedded in an `or=()` filter.
enum CloudSyncQuery {
    static let pageSize = 1000

    static func pullPath(table: String, since: Date?, afterID: String?) -> String {
        var items = [
            "select=*",
            "order=id.asc",
            "limit=\(pageSize)"
        ]
        if let since {
            items.append("updated_at=gte.\(encodeQueryValue(CloudSyncDates.format(since)))")
        }
        if let afterID, let cursor = idString(afterID) {
            items.append("id=gt.\(encodeQueryValue(cursor))")
        }
        return "\(table)?\(items.joined(separator: "&"))"
    }

    static func deletionsPath(since: Date?, afterID: String?) -> String {
        var items = [
            "select=id,entity,deleted_at",
            "order=id.asc",
            "limit=\(pageSize)"
        ]
        if let since {
            items.append("deleted_at=gte.\(encodeQueryValue(CloudSyncDates.format(since)))")
        }
        if let afterID, let cursor = idString(afterID) {
            items.append("id=gt.\(encodeQueryValue(cursor))")
        }
        return "deletions?\(items.joined(separator: "&"))"
    }

    static func idString(_ value: Any?) -> String? {
        if let value = value as? UUID { return value.uuidString.lowercased() }
        if let value = value as? String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed.lowercased()
        }
        return nil
    }

    /// The id cursor for the next page, or nil when this page is the last one.
    static func nextPageID(after current: String?, page: [[String: Any]], pageSize: Int = CloudSyncQuery.pageSize) -> String? {
        guard page.count >= pageSize, let id = page.last.flatMap({ idString($0["id"]) }), id != current else {
            return nil
        }
        return id
    }

    /// `+` in an offset would be read as a space. Query syntax characters stay unencoded.
    static func encodeQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&?#=")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

/// Depth is touched on the context's thread inside `save()`, which posts synchronously when the observer queue is nil.
private final class RemoteSaveGate: @unchecked Sendable {
    var depth = 0
}

@MainActor
final class CloudSyncService: ObservableObject {
    static let shared = CloudSyncService()

    @Published private(set) var email: String?
    @Published private(set) var lastSync: Date?
    @Published private(set) var status = "Signed out"
    @Published private(set) var isWorking = false
    @Published private(set) var uploadSummary: String?
    @Published private(set) var lastError: String?

    private let didUploadKey = "cloud.didUpload"
    private let lastSyncKey = "cloud.lastSync"
    private let deletionWatermarkKey = "cloud.deletionWatermark"
    private let pushWatermarkKey = "cloud.pushWatermark"
    private var client: SupabaseClient?
    private var activeSync: Task<Void, Error>?
    private var needsFollowUp = false
    private var lastSyncStarted: Date?
    private var debouncedSaveTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var saveObserver: NSObjectProtocol?
    private let remoteSaveGate = RemoteSaveGate()
    private var didApplyRemote = false
    /// Set after a recovery OTP succeeds so a failed password update can retry without a new code.
    private var recoveryVerifiedEmail: String?
    var onDeletionsPulled: (() -> Void)?
    private let deletionResetKey = "cloud.permanentBillDeletions.v1"
    private let seriesDeletionWatermarkKey = "cloud.billSeriesDeletionWatermark"

    private enum Trigger {
        case automatic
        case afterLocalSave
        case manual
    }

    private init() {
        if let stored = UserDefaults.standard.object(forKey: lastSyncKey) as? Date {
            lastSync = stored
        }
        if SupabaseConfig.isConfigured {
            status = "Signed out. Local books stay on this device."
        } else {
            status = "Cloud sync needs valid Supabase settings in Config/Shared.xcconfig."
        }
    }

    var isConfigured: Bool { SupabaseConfig.isConfigured }
    var didUpload: Bool { UserDefaults.standard.bool(forKey: didUploadKey) }

    func prepareSession() async {
        guard let client = try? makeClient() else { return }
        self.client = client
        if let session = try? await client.auth.session {
            email = session.user.email
            status = "Signed in"
        }
    }

    /// Watches the view context so local edits sync after a short quiet period.
    /// Saves made by pull itself are ignored.
    func startObservingLocalSaves() {
        guard saveObserver == nil else { return }
        let gate = remoteSaveGate
        let context = PersistenceController.shared.container.viewContext
        saveObserver = NotificationCenter.default.addObserver(
            forName: .NSManagedObjectContextDidSave,
            object: context,
            queue: nil
        ) { [weak self] _ in
            guard gate.depth == 0 else { return }
            Task { @MainActor in
                self?.handleLocalSave()
            }
        }
    }

    func signIn(email: String, password: String) async throws {
        let client = try requireClient()
        let session = try await client.auth.signIn(email: email, password: password)
        self.email = session.user.email ?? email
        UserDefaults.standard.removeObject(forKey: deletionWatermarkKey)
        UserDefaults.standard.removeObject(forKey: seriesDeletionWatermarkKey)
        status = "Signed in"
        lastError = nil
    }

    /// DEBUG screenshot launches sign in to the dedicated sample account and pull
    /// those books. Personal cloud data is left alone.
    func pullScreenshotBooks(context: NSManagedObjectContext) async {
        #if DEBUG
        guard let email = ScreenshotLaunch.cloudEmail,
              let password = ScreenshotLaunch.cloudPassword else { return }
        do {
            if self.email?.caseInsensitiveCompare(email) != .orderedSame {
                if self.email != nil {
                    await signOut()
                }
                try await signIn(email: email, password: password)
            }
            try await sync(context: context)
        } catch {
            lastError = error.localizedDescription
            status = error.localizedDescription
        }
        #endif
    }

    /// Sends a recovery email. The hosted Reset Password template should show `{{ .Token }}`.
    func requestPasswordReset(email: String) async throws {
        let trimmed = CloudPasswordRecovery.normalizedEmail(email)
        guard CloudPasswordRecovery.isValidEmail(trimmed) else {
            throw CloudSyncError.server("Enter the email for this cloud account.")
        }
        let client = try requireClient()
        try await client.auth.resetPasswordForEmail(trimmed)
        recoveryVerifiedEmail = nil
        status = "Check your email for a 6-digit reset code."
        lastError = nil
    }

    /// Verifies the recovery OTP, then sets the new password. Stays inside the app; no Safari redirect.
    func completePasswordReset(email: String, code: String, newPassword: String, confirmation: String) async throws {
        let trimmed = CloudPasswordRecovery.normalizedEmail(email)
        guard CloudPasswordRecovery.isValidEmail(trimmed) else {
            throw CloudSyncError.server("Enter the email for this cloud account.")
        }
        let token = CloudPasswordRecovery.normalizedOTP(code)
        guard CloudPasswordRecovery.isValidOTP(token) else {
            throw CloudSyncError.server("Enter the 6-digit code from the email.")
        }
        if let problem = CloudPasswordRecovery.passwordProblem(newPassword, confirmation: confirmation) {
            throw CloudSyncError.server(problem)
        }
        let client = try requireClient()
        if recoveryVerifiedEmail?.caseInsensitiveCompare(trimmed) != .orderedSame {
            let response = try await client.auth.verifyOTP(email: trimmed, token: token, type: .recovery)
            recoveryVerifiedEmail = response.session?.user.email ?? response.user.email ?? trimmed
        }
        try await client.auth.update(user: UserAttributes(password: newPassword))
        self.email = recoveryVerifiedEmail ?? trimmed
        recoveryVerifiedEmail = nil
        status = "Password updated"
        lastError = nil
    }

    /// Replaces any unused pairing code for this user and returns a new one.
    /// The code expires in 10 minutes and can be typed into Grok’s connect page.
    func issueGrokPairingCode() async throws -> GrokPairing.IssuedCode {
        guard email != nil else {
            throw CloudSyncError.server("Sign in before connecting Grok.")
        }
        guard CloudSyncHandshake.grokPairingAllowed(isSignedIn: email != nil, didCompleteHandshake: didUpload) else {
            throw CloudSyncError.server("Sync this device before connecting Grok.")
        }
        let token = try await accessToken()
        let userId = try await userId()
        try await send(
            path: "pair_codes?user_id=eq.\(userId)",
            method: "DELETE",
            body: nil,
            token: token
        )
        let code = GrokPairing.makeCode()
        let expiresAt = Date().addingTimeInterval(GrokPairing.lifetime)
        try await send(
            path: "pair_codes",
            method: "POST",
            body: [
                "code": code,
                "user_id": userId,
                "expires_at": CloudSyncDates.format(expiresAt)
            ],
            token: token,
            prefer: "return=minimal"
        )
        return GrokPairing.IssuedCode(code: code, expiresAt: expiresAt)
    }

    func signOut() async {
        try? await client?.auth.signOut()
        email = nil
        recoveryVerifiedEmail = nil
        uploadSummary = nil
        lastError = nil
        debouncedSaveTask?.cancel()
        debouncedSaveTask = nil
        needsFollowUp = false
        clearWatermarks()
        status = "Signed out. Local books stay on this device."
    }

    /// Starts an upload that keeps running if this screen closes. The summary and any error stay on `uploadSummary` and `lastError`.
    func beginUpload(context: NSManagedObjectContext) {
        guard !isWorking else { return }
        isWorking = true
        status = "Uploading…"
        lastError = nil
        uploadSummary = nil
        Task { @MainActor in
            defer { self.isWorking = false }
            try? await self.runUpload(context: context)
        }
    }

    /// Sign-in and a restored session that never finished handshake. Two-way, including a blank device.
    func beginSync(context: NSManagedObjectContext) {
        Task { @MainActor in
            try? await self.sync(context: context)
        }
    }

    func uploadLocalData(context: NSManagedObjectContext) async throws {
        guard !isWorking else {
            throw CloudSyncError.server("Upload already running.")
        }
        isWorking = true
        status = "Uploading…"
        defer { isWorking = false }
        let started = Date()
        try await runUpload(context: context)
        // Rows edited before this upload were just sent. Later syncs only push newer local edits.
        notePushSuccess(newest: started, fullSync: true)
    }

    /// Manual Sync and pull-to-refresh. Runs immediately, ignoring the automatic cooldown.
    func sync(context: NSManagedObjectContext) async throws {
        try await runSync(context: context, trigger: .manual)
    }

    /// Launch, foreground, and debounced local saves. No-ops when signed out,
    /// while a sync is already running, or inside the automatic cooldown.
    func syncAutomatically(context: NSManagedObjectContext) async {
        if Self.isUITestLaunch { return }
        do {
            try await runSync(context: context, trigger: .automatic)
        } catch {
            status = error.localizedDescription
        }
    }

    /// Pull-to-refresh. Same immediate path as Sync Now; errors land in `status`.
    func syncFromUser(context: NSManagedObjectContext) async {
        do {
            try await sync(context: context)
        } catch {
            status = error.localizedDescription
        }
    }

    /// Upsert body for one ledger row. Includes `sales_tax_amount` so a later edit sends the value pulled from the server.
    func ledgerUpsertPayload(for entry: LedgerEntry, userId: String) -> [String: Any] {
        CloudTable.ledger.payload(entry, userId)
    }

    func billUpsertPayload(for bill: Bill, userId: String) -> [String: Any] {
        CloudTable.bills.payload(bill, userId)
    }

    /// Upsert body for one account. Type strings such as `real estate` and `mortgage` pass through unchanged.
    func accountUpsertPayload(for account: Account, userId: String) -> [String: Any] {
        CloudTable.accounts.payload(account, userId)
    }

    /// Applies one remote row. Used by sync and by tests.
    func applyRemoteRow(_ row: [String: Any], entityName: String, context: NSManagedObjectContext) throws {
        guard let table = CloudTable.all.first(where: { $0.local == entityName }) else { return }
        try apply(row, table: table, context: context)
    }

    #if DEBUG
    func applyRemoteDeletionForTesting(entity: String, id: UUID, deletedAt: Date?, context: NSManagedObjectContext) throws {
        applyRemoteTombstone(entity: entity, id: id, deletedAt: deletedAt, context: context)
        _ = try saveFromSync(context)
    }
    #endif

    func localCounts(context: NSManagedObjectContext) -> [(String, Int)] {
        [
            ("Accounts", count("Account", context: context)),
            ("Bills", count("Bill", context: context)),
            ("Income", count("Paycheck", context: context)),
            ("Transactions", count("LedgerEntry", context: context)),
            ("Categories", count("CategoryRecord", context: context)),
            ("Card names", cardNameCount(context: context))
        ]
    }

    private func cardNameCount(context: NSManagedObjectContext) -> Int {
        let request = NSFetchRequest<Account>(entityName: "Account")
        let accounts = (try? context.fetch(request)) ?? []
        return accounts.filter { ActivityLedgerRules.isCreditAccount($0.type) }.reduce(0) { $0 + $1.aliases.count }
    }

    private func count(_ entity: String, context: NSManagedObjectContext) -> Int {
        let request = NSFetchRequest<NSManagedObject>(entityName: entity)
        return (try? context.count(for: request)) ?? 0
    }

    private func makeClient() throws -> SupabaseClient {
        guard let url = SupabaseConfig.url, let key = SupabaseConfig.anonKey else {
            throw CloudSyncError.notConfigured
        }
        return SupabaseClient(
            supabaseURL: url,
            supabaseKey: key,
            options: SupabaseClientOptions(
                // Emit the stored session immediately. An expired token is refreshed in the background.
                auth: .init(emitLocalSessionAsInitialSession: true)
            )
        )
    }

    private func requireClient() throws -> SupabaseClient {
        if let client { return client }
        let created = try makeClient()
        client = created
        return created
    }

    #if DEBUG
    var transportForTesting: ((String, String, Any?) throws -> (Int, Data))?

    func runSyncForTesting(context: NSManagedObjectContext, fullUpload: Bool = false) async throws {
        if fullUpload {
            try await runUpload(context: context)
        } else {
            try await performSync(context: context)
        }
    }
    #endif

    private func accessToken() async throws -> String {
        #if DEBUG
        if transportForTesting != nil { return "test-token" }
        #endif
        let client = try requireClient()
        return try await client.auth.session.accessToken
    }

    private func userId() async throws -> String {
        #if DEBUG
        if transportForTesting != nil { return "00000000-0000-0000-0000-000000000001" }
        #endif
        let client = try requireClient()
        return try await client.auth.session.user.id.uuidString.lowercased()
    }

    private func markSynced() {
        let now = Date()
        lastSync = now
        UserDefaults.standard.set(now, forKey: lastSyncKey)
    }

    private func runSync(context: NSManagedObjectContext, trigger: Trigger) async throws {
        if trigger != .manual, Self.isUITestLaunch { return }
        guard email != nil else {
            if trigger == .manual {
                status = "Sign in to sync."
            }
            return
        }
        if let activeSync {
            if trigger == .automatic { return }
            needsFollowUp = true
            try await activeSync.value
            return
        }
        if trigger == .automatic {
            guard CloudSyncScheduling.shouldRunAutomatic(
                isWorking: isWorking,
                isSignedIn: true,
                didCompleteHandshake: didUpload,
                lastStarted: lastSyncStarted,
                now: Date()
            ) else { return }
        }

        let task = Task { @MainActor in
            try await self.performSync(context: context)
        }
        activeSync = task
        do {
            try await task.value
            activeSync = nil
        } catch {
            activeSync = nil
            needsFollowUp = false
            lastError = error.localizedDescription
            status = error.localizedDescription
            throw error
        }
        if needsFollowUp {
            needsFollowUp = false
            try await runSync(context: context, trigger: .afterLocalSave)
        }
    }

    private func performSync(context: NSManagedObjectContext) async throws {
        isWorking = true
        lastSyncStarted = Date()
        didApplyRemote = false
        defer {
            isWorking = false
            if didApplyRemote {
                NotificationCenter.default.post(name: .cloudSyncDidApplyRemoteChanges, object: nil)
            }
        }
        let token = try await accessToken()
        let userId = try await userId()
        let pushCursor = pushWatermark
        try await pullDeletions(context: context, token: token)
        try await pushSeriesDeletions(context: context, token: token, userId: userId)
        onDeletionsPulled?()
        var deletionError: Error?
        do {
            try await pushDeletions(context: context, token: token, userId: userId)
        } catch {
            deletionError = error
        }
        var newestPush: Date?
        for table in CloudTable.all {
            try await pull(table, context: context, token: token)
            if let newest = try await push(table, context: context, token: token, userId: userId, since: pushCursor) {
                newestPush = max(newestPush ?? newest, newest)
            }
        }
        if let deletionError {
            throw deletionError
        }
        notePushSuccess(newest: newestPush, fullSync: pushCursor == nil)
        markHandshakeComplete()
        markSynced()
        retryTask = nil
        lastError = nil
        status = "Synced"
    }

    private func markHandshakeComplete() {
        guard CloudSyncHandshake.shouldMarkReady(syncSucceeded: true, localRowCountAtStart: 0) else { return }
        objectWillChange.send()
        UserDefaults.standard.set(true, forKey: didUploadKey)
    }

    private static var isUITestLaunch: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-UITestingSampleData")
        #else
        false
        #endif
    }

    /// Local edits call this so a failed push is logged and tried again instead of dropped.
    func enqueuePushAfterLocalChange() {
        handleLocalSave()
    }

    private func handleLocalSave() {
        if Self.isUITestLaunch { return }
        guard CloudSyncScheduling.shouldScheduleSaveSync(
            applyingRemoteChanges: false,
            isSignedIn: email != nil,
            didCompleteHandshake: didUpload
        ) else { return }
        debouncedSaveTask?.cancel()
        let context = PersistenceController.shared.container.viewContext
        debouncedSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(CloudSyncScheduling.saveDebounce * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self.syncAfterLocalSave(context: context)
        }
    }

    private func syncAfterLocalSave(context: NSManagedObjectContext) async {
        if isWorking || activeSync != nil {
            needsFollowUp = true
            return
        }
        do {
            try await runSync(context: context, trigger: .afterLocalSave)
        } catch {
            let message = "Cloud sync push failed: \(error.localizedDescription)"
            print(message)
            lastError = error.localizedDescription
            schedulePushRetry(context: context)
        }
    }

    private func schedulePushRetry(context: NSManagedObjectContext) {
        guard !CloudDirtySet.isEmpty || !CloudDeletionQueue.pending.isEmpty else { return }
        retryTask?.cancel()
        retryTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled else { return }
            await self.syncAfterLocalSave(context: context)
        }
    }

    private func pullWatermarkKey(_ remote: String) -> String {
        "cloud.pullWatermark.\(remote)"
    }

    private func storedDate(_ key: String) -> Date? {
        UserDefaults.standard.object(forKey: key) as? Date
    }

    private var pushWatermark: Date? { storedDate(pushWatermarkKey) }

    private func notePushSuccess(newest: Date?, fullSync: Bool) {
        if let newest {
            let existing = pushWatermark
            UserDefaults.standard.set(max(existing ?? newest, newest), forKey: pushWatermarkKey)
        } else if fullSync {
            UserDefaults.standard.set(Date(), forKey: pushWatermarkKey)
        }
    }

    private func clearWatermarks() {
        let defaults = UserDefaults.standard
        for table in CloudTable.all {
            defaults.removeObject(forKey: pullWatermarkKey(table.remote))
        }
        defaults.removeObject(forKey: deletionWatermarkKey)
        defaults.removeObject(forKey: seriesDeletionWatermarkKey)
        defaults.removeObject(forKey: pushWatermarkKey)
    }

    private func pullDeletions(context: NSManagedObjectContext, token: String) async throws {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: deletionResetKey) {
            defaults.removeObject(forKey: deletionWatermarkKey)
            defaults.removeObject(forKey: seriesDeletionWatermarkKey)
        }
        let stored = storedDate(deletionWatermarkKey)
        let since = CloudSyncWatermark.pullSince(stored: stored)
        var afterID: String?
        var pages = 0
        var newest = stored
        while pages < 10_000 {
            pages += 1
            let rows = try await get(path: CloudSyncQuery.deletionsPath(since: since, afterID: afterID), token: token)
            if rows.isEmpty { break }
            for row in rows {
                guard let entity = row["entity"] as? String, let id = uuid(row["id"]) else { continue }
                applyRemoteTombstone(
                    entity: entity,
                    id: id,
                    deletedAt: CloudSyncDates.parse(row["deleted_at"]),
                    context: context
                )
            }
            if try saveFromSync(context) { didApplyRemote = true }
            newest = CloudSyncWatermark.advance(stored: newest, rows: rows, key: "deleted_at")
            guard let next = CloudSyncQuery.nextPageID(after: afterID, page: rows) else { break }
            afterID = next
        }

        // Markers are permanent. Downloading the complete set also picks up markers
        // uploaded late by a device that was offline.
        afterID = nil
        pages = 0
        while pages < 10_000 {
            pages += 1
            let path = CloudSyncQuery.pullPath(table: "bill_series_deletions", since: nil, afterID: afterID)
            let rows = try await get(path: path, token: token)
            if rows.isEmpty { break }
            let markers = rows.compactMap { BillSeriesDeletion(remote: $0) }
            guard markers.count == rows.count else {
                throw CloudSyncError.server("Could not read bill series deletions from the cloud.")
            }
            BillDeletionStore.discardMigratedMarkers(replacedBy: markers, context: context)
            for marker in markers {
                BillDeletionStore.stage(marker, context: context, pending: false)
            }
            if try saveFromSync(context) { didApplyRemote = true }
            guard let next = CloudSyncQuery.nextPageID(after: afterID, page: rows) else { break }
            afterID = next
        }

        BillDeletionStore.migrateLegacyStops(context: context)
        BillDeletionStore.reconcile(context: context)
        if try saveFromSync(context) { didApplyRemote = true }

        if let newest {
            defaults.set(newest, forKey: deletionWatermarkKey)
        }
        defaults.set(Date(), forKey: seriesDeletionWatermarkKey)
        defaults.set(true, forKey: deletionResetKey)
    }

    private func pushSeriesDeletions(context: NSManagedObjectContext, token: String, userId: String) async throws {
        BillDeletionStore.migrateLegacyStops(context: context)
        let markers = BillDeletionStore.pendingMarkers(context)
        var start = 0
        while start < markers.count {
            let end = min(start + 200, markers.count)
            let chunk = Array(markers[start..<end])
            try await send(
                path: "bill_series_deletions?on_conflict=id",
                method: "POST",
                body: chunk.map { $0.payload(userId: userId) },
                token: token,
                prefer: "resolution=ignore-duplicates,return=minimal"
            )
            BillDeletionStore.markUploaded(kind: "series", ids: Set(chunk.map(\.id)), context: context)
            _ = try saveFromSync(context)
            start = end
        }
    }

    private func prepareBillUpload(context: NSManagedObjectContext, token: String, userId: String) async throws {
        try await pullDeletions(context: context, token: token)
        try await pushSeriesDeletions(context: context, token: token, userId: userId)
        onDeletionsPulled?()
    }

    private func pushDeletions(context: NSManagedObjectContext, token: String, userId: String) async throws {
        // Core Data is the durable record if the app stopped between saving a deletion
        // and adding it to the upload queue.
        for deletion in BillDeletionStore.pendingBillDeletions(context) {
            let queued = CloudDeletionQueue.pending.contains {
                $0["entity"] == "bill" && $0["id"]?.lowercased() == deletion.id.uuidString.lowercased()
            }
            if !queued {
                CloudDeletionQueue.record(entity: "bill", id: deletion.id, deletedAt: deletion.deletedAt)
            }
        }
        let pending = CloudDeletionQueue.pending
        let outcome = await CloudDeletionPush.push(
            pending: pending,
            userId: userId,
            remote: LiveCloudDeletionRemote(service: self, token: token)
        )
        for id in outcome.clearedIDs {
            CloudDeletionQueue.clear(id)
        }
        let clearedBills = Set(pending.compactMap { row -> UUID? in
            guard row["entity"] == "bill", let id = row["id"], outcome.clearedIDs.contains(id) else { return nil }
            return UUID(uuidString: id)
        })
        BillDeletionStore.markUploaded(kind: "bill", ids: clearedBills, context: context)
        _ = try saveFromSync(context)
        if !outcome.failures.isEmpty {
            for message in outcome.failures {
                print(message)
            }
            throw CloudSyncError.server(outcome.failures.joined(separator: " "))
        }
    }

    fileprivate func deleteRemoteLiveRow(entity: String, id: String, token: String) async throws {
        try await send(path: CloudDeletionPush.liveDeletePath(entity: entity, id: id), method: "DELETE", body: nil, token: token)
    }

    fileprivate func upsertRemoteTombstone(entity: String, id: String, userId: String, deletedAt: String, token: String) async throws {
        try await send(
            path: CloudDeletionPush.tombstoneUpsertPath(),
            method: "POST",
            body: CloudDeletionQueue.tombstoneBody(entity: entity, id: id, userId: userId, deletedAt: deletedAt),
            token: token,
            prefer: "resolution=merge-duplicates,return=minimal"
        )
    }

    fileprivate func revokeRemoteTombstone(entity: String, id: String, token: String) async throws {
        try await send(
            path: CloudDeletionPush.tombstoneRevokePath(entity: entity, id: id),
            method: "DELETE",
            body: nil,
            token: token
        )
    }

    fileprivate func detachRemoteAccountReferences(accountID: String, updatedAt: String, token: String) async throws {
        let body: [String: Any] = ["account_id": NSNull(), "updated_at": updatedAt]
        try await send(path: CloudDeletionPush.detachAccountPath(table: "bills", accountID: accountID), method: "PATCH", body: body, token: token)
        try await send(path: CloudDeletionPush.detachAccountPath(table: "paychecks", accountID: accountID), method: "PATCH", body: body, token: token)
        try await send(path: CloudDeletionPush.detachAccountPath(table: "import_batches", accountID: accountID), method: "PATCH", body: body, token: token)
    }

    fileprivate func deleteRemoteLedgerEntries(accountID: String, token: String) async throws {
        try await send(path: CloudDeletionPush.ledgerEntriesForAccountPath(accountID: accountID), method: "DELETE", body: nil, token: token)
    }

    fileprivate func detachRemoteBillReferences(billID: String, updatedAt: String, token: String) async throws {
        let body: [String: Any] = ["bill_id": NSNull(), "updated_at": updatedAt]
        try await send(path: CloudDeletionPush.detachBillPath(billID: billID), method: "PATCH", body: body, token: token)
    }

    private func pull(_ table: CloudTable, context: NSManagedObjectContext, token: String) async throws {
        let stored = storedDate(pullWatermarkKey(table.remote))
        let since = CloudSyncWatermark.pullSince(stored: stored)
        var afterID: String?
        var pages = 0
        var newest = stored
        while pages < 10_000 {
            pages += 1
            let path = CloudSyncQuery.pullPath(table: table.remote, since: since, afterID: afterID)
            let rows = try await get(path: path, token: token)
            if rows.isEmpty { break }
            for row in rows {
                try apply(row, table: table, context: context)
            }
            if try saveFromSync(context) { didApplyRemote = true }
            newest = CloudSyncWatermark.advance(stored: newest, rows: rows, key: "updated_at")
            guard let next = CloudSyncQuery.nextPageID(after: afterID, page: rows) else { break }
            afterID = next
        }
        if let newest {
            UserDefaults.standard.set(newest, forKey: pullWatermarkKey(table.remote))
        }
    }

    private func runUpload(context: NSManagedObjectContext) async throws {
        lastError = nil
        uploadSummary = nil
        let token = try await accessToken()
        let userId = try await userId()
        var counts: [String: Int] = [:]
        do {
            try await prepareBillUpload(context: context, token: token, userId: userId)
            var deletionError: Error?
            do {
                try await pushDeletions(context: context, token: token, userId: userId)
            } catch {
                deletionError = error
            }
            for table in CloudTable.all {
                status = "Uploading \(table.remote)…"
                counts[table.remote] = try await pushBatch(table, context: context, token: token, userId: userId)
            }
            if let deletionError {
                throw deletionError
            }
        } catch {
            let detail = error.localizedDescription
            let sent = sentSoFar(counts)
            let message = sent.isEmpty || detail.hasPrefix("Uploaded ") ? detail : "\(sent) \(detail)"
            uploadSummary = nil
            lastError = message
            status = message
            throw CloudSyncError.server(message)
        }
        let total = counts.values.reduce(0, +)
        if total == 0, CloudSyncHandshake.emptyLocalUploadIsFailure(uploadedCount: total) {
            let text = uploadSummaryText(counts)
            uploadSummary = nil
            lastError = text
            status = text
            throw CloudSyncError.server(text)
        }
        if total == 0 {
            // Empty local books must not fail handshake or wipe the cloud. Pull instead.
            do {
                didApplyRemote = false
                try await pullAll(context: context, token: token)
            } catch {
                let message = error.localizedDescription
                uploadSummary = nil
                lastError = message
                status = message
                throw error
            }
            notePushSuccess(newest: Date(), fullSync: true)
            markHandshakeComplete()
            markSynced()
            let pulled = localCounts(context: context).map { "\($0.0.lowercased()) \($0.1)" }.joined(separator: ", ")
            let text = "No local rows to upload. Pulled cloud data (\(pulled))."
            uploadSummary = text
            lastError = nil
            status = text
            return
        }
        markHandshakeComplete()
        markSynced()
        let text = uploadSummaryText(counts)
        uploadSummary = text
        lastError = nil
        status = text
    }

    func waitForActiveSync() async {
        if let activeSync {
            _ = try? await activeSync.value
        }
    }

    /// Refreshes deletion records before restoring a backup on a signed-in device.
    func pullDeletionsBeforeImport(context: NSManagedObjectContext) async throws {
        guard email != nil else { return }
        if let activeSync {
            _ = try? await activeSync.value
        }
        let token = try await accessToken()
        try await pullDeletions(context: context, token: token)
    }

    private func pullAll(context: NSManagedObjectContext, token: String) async throws {
        didApplyRemote = false
        try await pullDeletions(context: context, token: token)
        for table in CloudTable.all {
            try await pull(table, context: context, token: token)
        }
        if didApplyRemote {
            NotificationCenter.default.post(name: .cloudSyncDidApplyRemoteChanges, object: nil)
        }
    }

    private func uploadSummaryText(_ counts: [String: Int]) -> String {
        let parts = CloudTable.remoteOrder.map { name in "\(name) \(counts[name] ?? 0)" }.joined(separator: ", ")
        let total = CloudTable.remoteOrder.reduce(0) { $0 + (counts[$1] ?? 0) }
        if total == 0 {
            return "No local rows to upload. Cloud data was left unchanged."
        }
        return "Uploaded \(parts)."
    }

    private func sentSoFar(_ counts: [String: Int]) -> String {
        let parts = CloudTable.remoteOrder.compactMap { name -> String? in
            guard let count = counts[name] else { return nil }
            return "\(name) \(count)"
        }
        guard !parts.isEmpty else { return "" }
        return "Sent so far: \(parts.joined(separator: ", "))."
    }

    /// Full upload. Blank shells are left out so they cannot overwrite a good server row.
    private func pushBatch(_ table: CloudTable, context: NSManagedObjectContext, token: String, userId: String) async throws -> Int {
        if table.remote == "bills" {
            try await prepareBillUpload(context: context, token: token, userId: userId)
        }
        let request = NSFetchRequest<NSManagedObject>(entityName: table.local)
        let objects: [NSManagedObject]
        do {
            objects = try context.fetch(request)
        } catch {
            throw CloudSyncError.server("Could not read local \(table.local): \(error.localizedDescription)")
        }
        var assignedID = false
        for object in objects where (object.value(forKey: "id") as? UUID) == nil {
            object.setValue(UUID(), forKey: "id")
            assignedID = true
        }
        if assignedID {
            do {
                _ = try saveFromSync(context)
            } catch {
                throw CloudSyncError.server("Could not save local ids for \(table.local): \(error.localizedDescription)")
            }
        }
        let deletions = BillDeletionStore.snapshot(context)
        let rows = objects.compactMap { object -> [String: Any]? in
            if object.isDeleted || isUnappliedShell(object) { return nil }
            if let bill = object as? Bill, deletions.block(bill) != nil {
                removeBlockedBill(bill, context: context)
                return nil
            }
            if let id = object.value(forKey: "id") as? UUID, CloudDeletionQueue.contains(id) { return nil }
            return table.payload(object, userId)
        }
        if table.remote == "bills", context.hasChanges {
            if try saveFromSync(context) { didApplyRemote = true }
        }
        if rows.contains(where: { ($0["id"] as? String)?.isEmpty != false }) {
            throw CloudSyncError.server("\(table.remote) has a row with no id, so nothing in that table was sent.")
        }
        var sent = 0
        let size = 200
        var start = 0
        while start < rows.count {
            let end = min(start + size, rows.count)
            let chunk = Array(rows[start..<end])
            if table.remote == "bills" {
                sent += try await uploadBills(chunk, context: context, token: token)
            } else {
                try await send(
                    path: "\(table.remote)?on_conflict=id",
                    method: "POST",
                    body: chunk,
                    token: token,
                    prefer: "resolution=merge-duplicates,return=minimal"
                )
                CloudDirtySet.clear(payloads: chunk)
                sent += chunk.count
            }
            start = end
            status = "Uploading \(table.remote): \(sent) of \(rows.count)"
        }
        return sent
    }

    @discardableResult
    private func push(
        _ table: CloudTable,
        context: NSManagedObjectContext,
        token: String,
        userId: String,
        since watermark: Date?
    ) async throws -> Date? {
        if table.remote == "bills" {
            try await prepareBillUpload(context: context, token: token, userId: userId)
        }
        let request = NSFetchRequest<NSManagedObject>(entityName: table.local)
        let objects: [NSManagedObject]
        do {
            objects = try context.fetch(request)
        } catch {
            throw CloudSyncError.server("Could not read local \(table.local): \(error.localizedDescription)")
        }
        var pending: [(payload: [String: Any], stamp: Date?)] = []
        var newest: Date?
        let deletions = BillDeletionStore.snapshot(context)
        for object in objects {
            if object.isDeleted || isUnappliedShell(object) { continue }
            if let bill = object as? Bill, deletions.block(bill) != nil {
                removeBlockedBill(bill, context: context)
                continue
            }
            let updatedAt = object.value(forKey: "updatedAt") as? Date
            let createdAt = object.value(forKey: "createdAt") as? Date
            let id = object.value(forKey: "id") as? UUID
            let dirty = id.map { CloudDirtySet.contains($0) } ?? false
            guard CloudSyncPush.shouldUpload(
                id: id,
                isDirty: dirty,
                updatedAt: updatedAt,
                createdAt: createdAt,
                since: watermark
            ) else { continue }
            if (object.value(forKey: "id") as? UUID) == nil {
                object.setValue(UUID(), forKey: "id")
            }
            let payload = table.payload(object, userId)
            let stamp = (object.value(forKey: "updatedAt") as? Date) ?? updatedAt ?? createdAt
            pending.append((payload, stamp))
            if let stamp {
                newest = max(newest ?? stamp, stamp)
            }
        }
        if context.hasChanges {
            _ = try saveFromSync(context)
        }
        let size = 200
        var start = 0
        while start < pending.count {
            let end = min(start + size, pending.count)
            let chunk = Array(pending[start..<end])
            let payloads = chunk.map(\.payload)
            if table.remote == "bills" {
                _ = try await uploadBills(payloads, context: context, token: token)
                start = end
                continue
            }
            do {
                try await send(
                    path: "\(table.remote)?on_conflict=id",
                    method: "POST",
                    body: payloads,
                    token: token,
                    prefer: "resolution=merge-duplicates,return=minimal"
                )
                CloudDirtySet.clear(payloads: payloads)
            } catch CloudSyncError.stale {
                for item in chunk {
                    try await pushOne(item.payload, table: table, context: context, token: token)
                }
            } catch {
                print("Cloud sync push failed for \(table.remote): \(error.localizedDescription)")
                throw error
            }
            start = end
        }
        if try saveFromSync(context) { didApplyRemote = true }
        return newest
    }

    private func localBill(_ id: UUID, context: NSManagedObjectContext) -> Bill? {
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    /// Paid history preserved by the server stays local, but is not uploaded again.
    private func removeBlockedBill(_ bill: Bill, context: NSManagedObjectContext) {
        let state = BillDeletionStore.snapshot(context)
        if bill.isPaid && !state.isDeleted(bill.id) {
            if let id = bill.id { CloudDirtySet.clear(id) }
            if state.block(bill) == .ended {
                bill.recurrenceType = "none"
                bill.recurrenceInterval = 0
            }
            return
        }
        BillDeletionStore.removeRemoteDeletedBill(bill, context: context)
    }

    private func handleBillRejection(
        _ rejection: BillUploadRejection,
        payload: [String: Any],
        context: NSManagedObjectContext,
        token: String
    ) async throws {
        guard let id = uuid(payload["id"]) else { return }
        if rejection.reason == .deleted {
            BillDeletionStore.stageTombstone(id, context: context, pending: false)
        }
        // Download the marker that caused the rejection so other local copies are removed too.
        try await pullDeletions(context: context, token: token)

        if let bill = localBill(id, context: context), !bill.isDeleted {
            if rejection.reason == .deleted {
                BillDeletionStore.removeRemoteDeletedBill(bill, context: context)
            } else {
                removeBlockedBill(bill, context: context)
                if !bill.isDeleted && BillDeletionStore.snapshot(context).block(bill) == nil {
                    // The server rejected this row even if the marker was not returned.
                    if bill.isPaid {
                        CloudDirtySet.clear(id)
                    } else {
                        BillDeletionStore.removeRemoteDeletedBill(bill, context: context)
                    }
                }
            }
        }
        CloudDirtySet.clear(id)
        if try saveFromSync(context) { didApplyRemote = true }
    }

    /// Uploads bills and removes rows rejected because they were deleted or blocked.
    private func uploadBills(
        _ payloads: [[String: Any]],
        context: NSManagedObjectContext,
        token: String
    ) async throws -> Int {
        var remaining = payloads
        var sent = 0
        while !remaining.isEmpty {
            let state = BillDeletionStore.snapshot(context)
            remaining = remaining.filter { payload in
                let reason = state.block(
                    billID: uuid(payload["id"]),
                    seriesID: uuid(payload["series_id"]),
                    day: payload["due_day"] as? String
                )
                if reason != nil, let id = uuid(payload["id"]), let bill = localBill(id, context: context) {
                    removeBlockedBill(bill, context: context)
                }
                return reason == nil
            }
            if remaining.isEmpty { break }
            do {
                try await send(
                    path: "bills?on_conflict=id",
                    method: "POST",
                    body: remaining,
                    token: token,
                    prefer: "resolution=merge-duplicates,return=minimal"
                )
                CloudDirtySet.clear(payloads: remaining)
                sent += remaining.count
                break
            } catch CloudSyncError.billRejected(let rejection) {
                if let rejectedID = rejection.billID,
                   let index = remaining.firstIndex(where: { uuid($0["id"]) == rejectedID }) {
                    let rejected = remaining.remove(at: index)
                    try await handleBillRejection(rejection, payload: rejected, context: context, token: token)
                } else if remaining.count == 1 {
                    let rejected = remaining.removeFirst()
                    try await handleBillRejection(rejection, payload: rejected, context: context, token: token)
                } else {
                    // Without an identifier, isolate the rejected rows by uploading individually.
                    for payload in remaining {
                        let before = BillDeletionStore.snapshot(context)
                        if before.block(
                            billID: uuid(payload["id"]),
                            seriesID: uuid(payload["series_id"]),
                            day: payload["due_day"] as? String
                        ) != nil {
                            if let id = uuid(payload["id"]), let bill = localBill(id, context: context) {
                                removeBlockedBill(bill, context: context)
                            }
                            continue
                        }
                        let uploaded = try await pushOne(payload, table: .bills, context: context, token: token)
                        if uploaded { sent += 1 }
                    }
                    remaining = []
                }
            } catch CloudSyncError.stale {
                if remaining.count == 1 {
                    _ = try await pushOne(remaining[0], table: .bills, context: context, token: token)
                } else {
                    for payload in remaining {
                        if try await pushOne(payload, table: .bills, context: context, token: token) {
                            sent += 1
                        }
                    }
                }
                remaining = []
            }
        }
        if context.hasChanges {
            if try saveFromSync(context) { didApplyRemote = true }
        }
        return sent
    }

    @discardableResult
    private func pushOne(
        _ payload: [String: Any],
        table: CloudTable,
        context: NSManagedObjectContext,
        token: String
    ) async throws -> Bool {
        if table.remote == "bills" {
            let state = BillDeletionStore.snapshot(context)
            if state.block(
                billID: uuid(payload["id"]),
                seriesID: uuid(payload["series_id"]),
                day: payload["due_day"] as? String
            ) != nil {
                if let id = uuid(payload["id"]), let bill = localBill(id, context: context) {
                    removeBlockedBill(bill, context: context)
                    if try saveFromSync(context) { didApplyRemote = true }
                }
                return false
            }
        }
        do {
            try await send(
                path: "\(table.remote)?on_conflict=id",
                method: "POST",
                body: payload,
                token: token,
                prefer: "resolution=merge-duplicates,return=minimal"
            )
            if let id = payload["id"] as? String {
                CloudDirtySet.clear(id)
            }
            return true
        } catch CloudSyncError.billRejected(let rejection) {
            guard table.remote == "bills" else {
                throw CloudSyncError.billRejected(rejection)
            }
            try await handleBillRejection(rejection, payload: payload, context: context, token: token)
            return false
        } catch CloudSyncError.stale {
            if let id = payload["id"] as? String {
                let remote = try await get(path: "\(table.remote)?id=eq.\(id)&select=*", token: token)
                if let row = remote.first {
                    try apply(row, table: table, context: context)
                }
                CloudDirtySet.clear(id)
            }
            return false
        } catch {
            let rowID = payload["id"] as? String ?? ""
            print("Cloud sync push failed for \(table.remote) \(rowID): \(error.localizedDescription)")
            throw error
        }
    }

    private func apply(_ row: [String: Any], table: CloudTable, context: NSManagedObjectContext) throws {
        guard let id = uuid(row["id"]) else { return }
        if table.remote == "bills" {
            let state = BillDeletionStore.snapshot(context)
            let remoteDay = (row["due_day"] as? String).map { String($0.prefix(10)) }
                ?? BillDeletionStore.day(CloudSyncDates.parse(row["due_date"]))
            let remoteBlock = state.block(billID: id, seriesID: uuid(row["series_id"]), day: remoteDay)
            let local = localBill(id, context: context)
            let localBlock = local.flatMap { state.block($0) }

            if state.isDeleted(id) {
                if let local { BillDeletionStore.removeRemoteDeletedBill(local, context: context) }
                CloudDirtySet.clear(id)
                return
            }
            if remoteBlock != nil || localBlock != nil {
                let remotePaid = row["is_paid"] as? Bool ?? false
                if !remotePaid {
                    if let local {
                        if local.isPaid && localBlock != nil {
                            removeBlockedBill(local, context: context)
                        } else {
                            BillDeletionStore.removeRemoteDeletedBill(local, context: context)
                        }
                    }
                    CloudDirtySet.clear(id)
                    return
                }
                // Preserve paid history that exists on the server after a series ended.
            }
        } else if let deletedAt = CloudDeletionQueue.deletedAt(for: id) {
            let remoteUpdated = CloudSyncDates.parse(row["updated_at"]) ?? .distantPast
            if remoteUpdated > deletedAt {
                CloudDeletionQueue.clear(id.uuidString)
            } else {
                return
            }
        }
        let (object, isNew) = try fetchOrInsert(table.local, id: id, context: context)
        let localUpdated = object.value(forKey: "updatedAt") as? Date
        let remoteUpdated = CloudSyncDates.parse(row["updated_at"])
        let dirty = CloudDirtySet.contains(id)
        guard CloudSyncMerge.shouldApplyRemote(
            isNew: isNew,
            isUnappliedShell: isUnappliedShell(object),
            localUpdated: localUpdated,
            remoteUpdated: remoteUpdated,
            hasUnpushedChanges: dirty
        ) else { return }
        table.apply(row, object, context)
        if let bill = object as? Bill {
            let state = BillDeletionStore.snapshot(context)
            if bill.seriesId == nil, let series = state.resolvedSeries(for: bill) {
                bill.seriesId = series
            }
            let ids = state.identities(billID: bill.id, seriesID: bill.seriesId)
            let ended = state.markers.contains {
                $0.deletionType == .endSeries &&
                ($0.seriesId.map { ids.contains($0) } ?? false)
            }
            if ended && (bill.recurrenceType ?? "none") != "none" {
                bill.recurrenceType = "none"
                bill.recurrenceInterval = 0
            }
        }
        if dirty {
            CloudDirtySet.clear(id)
        }
    }

    /// A previous pull inserted an id and then skipped the payload, leaving a blank row.
    private func isUnappliedShell(_ object: NSManagedObject) -> Bool {
        guard object.value(forKey: "createdAt") == nil else { return false }
        let attributes = object.entity.attributesByName
        if attributes["name"] != nil, let name = object.value(forKey: "name") as? String, !name.isEmpty {
            return false
        }
        if attributes["title"] != nil, let title = object.value(forKey: "title") as? String, !title.isEmpty {
            return false
        }
        if attributes["fileName"] != nil, let fileName = object.value(forKey: "fileName") as? String, !fileName.isEmpty {
            return false
        }
        return true
    }

    private func applyRemoteTombstone(entity: String, id: UUID, deletedAt: Date?, context: NSManagedObjectContext) {
        let name = CloudTable.localName(forDeletion: entity)
        if entity == "bill" {
            BillDeletionStore.stageTombstone(id, deletedAt: deletedAt ?? Date(), context: context, pending: false)
            CloudDirtySet.clear(id)
            BillDeletionStore.cancelNotifications(for: id)
        }
        let request = NSFetchRequest<NSManagedObject>(entityName: name)
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        guard let object = (try? context.fetch(request))?.first else { return }
        let localUpdated = object.value(forKey: "updatedAt") as? Date
        guard CloudSyncMerge.shouldApplyRemoteTombstone(
            localUpdated: localUpdated,
            tombstoneDeletedAt: deletedAt,
            hasUnpushedChanges: CloudDirtySet.contains(id),
            entity: entity
        ) else { return }
        if let bill = object as? Bill {
            BillDeletionStore.removeRemoteDeletedBill(bill, context: context)
        } else {
            context.delete(object)
            CloudDirtySet.clear(id)
        }
    }

    private func fetchOrInsert(_ entity: String, id: UUID, context: NSManagedObjectContext) throws -> (NSManagedObject, Bool) {
        let request = NSFetchRequest<NSManagedObject>(entityName: entity)
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        if let found = try context.fetch(request).first { return (found, false) }
        let created = NSEntityDescription.insertNewObject(forEntityName: entity, into: context)
        created.setValue(id, forKey: "id")
        return (created, true)
    }

    /// Saves pull/push changes without letting the save observer schedule another sync.
    @discardableResult
    private func saveFromSync(_ context: NSManagedObjectContext) throws -> Bool {
        guard context.hasChanges else { return false }
        remoteSaveGate.depth += 1
        defer { remoteSaveGate.depth -= 1 }
        try context.save()
        return true
    }

    private func get(path: String, token: String) async throws -> [[String: Any]] {
        let data = try await request(path: path, method: "GET", body: nil, token: token, prefer: nil)
        let json = try JSONSerialization.jsonObject(with: data)
        return json as? [[String: Any]] ?? []
    }

    private func send(path: String, method: String, body: Any?, token: String, prefer: String? = "return=minimal") async throws {
        _ = try await request(path: path, method: method, body: body, token: token, prefer: prefer)
    }

    private func restURL(path: String) throws -> URL {
        guard let base = SupabaseConfig.url else { throw CloudSyncError.notConfigured }
        var root = base.absoluteString
        while root.hasSuffix("/") { root.removeLast() }
        let suffix = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard let url = URL(string: root + "/rest/v1/" + suffix) else { throw CloudSyncError.badURL }
        return url
    }

    private func request(path: String, method: String, body: Any?, token: String, prefer: String?) async throws -> Data {
        let data: Data
        let code: Int
        #if DEBUG
        if let transportForTesting {
            (code, data) = try transportForTesting(path, method, body)
        } else {
            (code, data) = try await networkRequest(path: path, method: method, body: body, token: token, prefer: prefer)
        }
        #else
        (code, data) = try await networkRequest(path: path, method: method, body: body, token: token, prefer: prefer)
        #endif
        if !(200..<300).contains(code), let rejection = BillUploadRejection.parse(data) {
            throw CloudSyncError.billRejected(rejection)
        }
        if code == 409 || code == 400 {
            let text = String(data: data, encoding: .utf8) ?? ""
            if text.contains("P0001") || text.contains("stale_write") {
                throw CloudSyncError.stale
            }
        }
        guard (200..<300).contains(code) else {
            let text = String(data: data, encoding: .utf8) ?? "Sync failed"
            let clipped = text.count > 600 ? String(text.prefix(600)) : text
            throw CloudSyncError.server("HTTP \(code) \(method) /rest/v1/\(path): \(clipped)")
        }
        return data
    }

    private func networkRequest(path: String, method: String, body: Any?, token: String, prefer: String?) async throws -> (Int, Data) {
        guard let key = SupabaseConfig.anonKey else { throw CloudSyncError.notConfigured }
        let url = try restURL(path: path)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let prefer { request.setValue(prefer, forHTTPHeaderField: "Prefer") }
        if let body {
            guard JSONSerialization.isValidJSONObject(body) else {
                throw CloudSyncError.server(jsonProblem(body) ?? "Could not encode \(path) as JSON.")
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 500, data)
    }

    private func jsonProblem(_ value: Any, path: String = "body") -> String? {
        switch value {
        case is String, is NSNumber, is Bool, is Int, is Int16, is Int32, is Int64, is Double, is Float, is NSNull:
            return nil
        case let array as [Any]:
            for (index, item) in array.enumerated() {
                if let problem = jsonProblem(item, path: "\(path)[\(index)]") { return problem }
            }
            return nil
        case let object as [String: Any]:
            for (key, item) in object {
                if let problem = jsonProblem(item, path: "\(path).\(key)") { return problem }
            }
            return nil
        default:
            return "Could not encode \(path) (\(type(of: value)))."
        }
    }

    private func uuid(_ value: Any?) -> UUID? {
        if let value = value as? UUID { return value }
        if let value = value as? String { return UUID(uuidString: value) }
        return nil
    }

}

struct BillUploadRejection: Equatable {
    var reason: BillBlockReason
    var billID: UUID?

    static func parse(_ data: Data) -> BillUploadRejection? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let code = json["code"] as? String ?? ""
        let message = json["message"] as? String ?? ""
        let reason: BillBlockReason
        switch code {
        case "BD001": reason = .deleted
        case "BD002": reason = .skipped
        case "BD003": reason = .ended
        default:
            switch message {
            case "bill_deleted": reason = .deleted
            case "bill_occurrence_skipped": reason = .skipped
            case "bill_series_ended": reason = .ended
            default: return nil
            }
        }
        let detail = json["details"] as? String
        return BillUploadRejection(reason: reason, billID: detail.flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) })
    }
}

enum CloudSyncError: LocalizedError {
    case notConfigured
    case stale
    case billRejected(BillUploadRejection)
    case badURL
    case server(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Cloud sync is not configured in this build."
        case .stale: return "A newer copy is already in the cloud."
        case .billRejected(let rejection):
            switch rejection.reason {
            case .deleted: return "This bill was permanently deleted."
            case .skipped: return "This bill occurrence was skipped."
            case .ended: return "This bill series has ended."
            }
        case .badURL: return "The Supabase URL is not valid."
        case .server(let message): return message
        }
    }
}

private struct CloudTable {
    let local: String
    let remote: String
    let payload: (NSManagedObject, String) -> [String: Any]
    let apply: ([String: Any], NSManagedObject, NSManagedObjectContext) -> Void

    /// Accounts and categories first, then bills and paychecks, then ledger rows that point at them.
    static let all: [CloudTable] = [.accounts, .categories, .bills, .paychecks, .batches, .ledger]
    static let remoteOrder = ["accounts", "categories", "bills", "paychecks", "import_batches", "ledger_entries"]

    static func localName(forDeletion entity: String) -> String {
        switch entity {
        case "account": return "Account"
        case "bill": return "Bill"
        case "paycheck": return "Paycheck"
        case "ledger_entry": return "LedgerEntry"
        case "category": return "CategoryRecord"
        case "import_batch": return "ImportBatch"
        default: return entity
        }
    }

    static let accounts = CloudTable(local: "Account", remote: "accounts", payload: { object, userId in
        let account = object as? Account
        return compact([
            "id": (object.value(forKey: "id") as? UUID)?.uuidString,
            "user_id": userId,
            "name": requiredText(object.value(forKey: "name"), fallback: "Account"),
            "type": requiredText(object.value(forKey: "type"), fallback: "cash"),
            "starting_balance": requiredMoney(object.value(forKey: "startingBalance")),
            "is_hidden": object.value(forKey: "isHidden") ?? false,
            "currency": object.value(forKey: "currency") ?? "USD",
            "btc_display_format": object.value(forKey: "btcDisplayFormat") ?? "sats",
            "fee_percentage": decimalString(object.value(forKey: "feePercentage")) ?? "0",
            "sort_order": object.value(forKey: "order") ?? 0,
            "reserve_balance": decimalString(object.value(forKey: "reserveBalance")) ?? "0",
            "starting_balance_usd": decimalString(object.value(forKey: "startingBalanceUSD")),
            "starting_balance_btc_price": decimalString(object.value(forKey: "startingBalanceBTCPrice")),
            "is_snapshot": object.value(forKey: "isSnapshot") ?? false,
            "snapshot_balance": decimalString(object.value(forKey: "snapshotBalance")) ?? "0",
            "scope": allowedToken(account?.accountScope, allowed: ["personal", "business"], fallback: "personal"),
            "institution": account?.institutionValue,
            "last4": account?.last4Value,
            "plaid_account_id": account?.plaidAccountIdValue,
            "credit_limit": account?.creditLimitDecimal.map { MoneyFormatting.plainStorageString($0) },
            "statement_day": dayOfMonth(account?.statementDayValue),
            "payment_due_day": dayOfMonth(account?.paymentDueDayValue),
            "aliases": account?.aliases ?? [],
            "created_at": requiredISO(object.value(forKey: "createdAt") as? Date),
            "updated_at": requiredISO(object.value(forKey: "updatedAt") as? Date)
        ])
    }, apply: { row, object, _ in
        let account = object as? Account
        object.setValue(uuid(row["id"]), forKey: "id")
        object.setValue(row["name"], forKey: "name")
        object.setValue(row["type"], forKey: "type")
        object.setValue(decimal(row["starting_balance"]), forKey: "startingBalance")
        object.setValue(row["is_hidden"] as? Bool ?? false, forKey: "isHidden")
        object.setValue(row["currency"], forKey: "currency")
        object.setValue(row["btc_display_format"], forKey: "btcDisplayFormat")
        object.setValue(decimal(row["fee_percentage"]), forKey: "feePercentage")
        object.setValue(int16(row["sort_order"]), forKey: "order")
        object.setValue(decimal(row["reserve_balance"]), forKey: "reserveBalance")
        object.setValue(decimal(row["starting_balance_usd"]), forKey: "startingBalanceUSD")
        object.setValue(decimal(row["starting_balance_btc_price"]), forKey: "startingBalanceBTCPrice")
        object.setValue(row["is_snapshot"] as? Bool ?? false, forKey: "isSnapshot")
        object.setValue(decimal(row["snapshot_balance"]), forKey: "snapshotBalance")
        account?.accountScope = (row["scope"] as? String) ?? "personal"
        account?.institutionValue = (row["institution"] as? String) ?? ""
        account?.last4Value = (row["last4"] as? String) ?? ""
        account?.plaidAccountIdValue = row["plaid_account_id"] as? String
        account?.creditLimitDecimal = decimal(row["credit_limit"])?.decimalValue
        account?.statementDayValue = jsonInt(row["statement_day"])
        account?.paymentDueDayValue = jsonInt(row["payment_due_day"])
        if let aliases = row["aliases"] as? [String] { account?.aliases = aliases }
        object.setValue(date(row["created_at"]), forKey: "createdAt")
        object.setValue(date(row["updated_at"]), forKey: "updatedAt")
    })

    static let bills = CloudTable(local: "Bill", remote: "bills", payload: { object, userId in
        let bill = object as? Bill
        let payment = BillPaymentUpdate(
            isPaid: bill?.isPaid ?? false,
            paidDate: iso(bill?.paidDate)
        )
        return merging(compact([
            "id": (object.value(forKey: "id") as? UUID)?.uuidString,
            "user_id": userId,
            "account_id": ((object.value(forKey: "account") as? Account)?.id)?.uuidString,
            "name": requiredText(object.value(forKey: "name"), fallback: "Bill"),
            "amount": requiredMoney(object.value(forKey: "amount")),
            "due_date": iso(object.value(forKey: "dueDate") as? Date),
            "due_day": day(object.value(forKey: "dueDate") as? Date),
            "notes": object.value(forKey: "notes"),
            "category": object.value(forKey: "category"),
            "auto_pay": object.value(forKey: "autoPay") ?? false,
            "payment_card": object.value(forKey: "paymentCard"),
            "recurrence_type": object.value(forKey: "recurrenceType") ?? "none",
            "recurrence_interval": object.value(forKey: "recurrenceInterval") ?? 0,
            "series_id": (object.value(forKey: "seriesId") as? UUID)?.uuidString,
            "track_in_bitcoin": object.value(forKey: "trackInBitcoin") ?? false,
            "created_at": requiredISO(object.value(forKey: "createdAt") as? Date),
            "updated_at": requiredISO(object.value(forKey: "updatedAt") as? Date)
        ]), payment.row)
    }, apply: { row, object, context in
        object.setValue(uuid(row["id"]), forKey: "id")
        object.setValue(row["name"], forKey: "name")
        object.setValue(decimal(row["amount"]), forKey: "amount")
        let remoteDate = date(row["due_date"])
        if let dueDay = row["due_day"] as? String, !dueDay.isEmpty {
            let calendarDay = String(dueDay.prefix(10))
            if let remoteDate, BillDeletionStore.day(remoteDate) == calendarDay {
                object.setValue(remoteDate, forKey: "dueDate")
            } else {
                object.setValue(BillDeletionStore.date(fromDay: calendarDay) ?? remoteDate, forKey: "dueDate")
            }
        } else {
            object.setValue(remoteDate, forKey: "dueDate")
        }
        object.setValue(row["is_paid"] as? Bool ?? false, forKey: "isPaid")
        object.setValue(date(row["paid_date"]), forKey: "paidDate")
        object.setValue(row["notes"], forKey: "notes")
        object.setValue(row["category"], forKey: "category")
        object.setValue(row["auto_pay"] as? Bool ?? false, forKey: "autoPay")
        object.setValue(row["payment_card"], forKey: "paymentCard")
        object.setValue(row["recurrence_type"], forKey: "recurrenceType")
        object.setValue(int16(row["recurrence_interval"]), forKey: "recurrenceInterval")
        object.setValue(uuid(row["series_id"]), forKey: "seriesId")
        object.setValue(row["track_in_bitcoin"] as? Bool ?? false, forKey: "trackInBitcoin")
        object.setValue(account(row["account_id"], context: context), forKey: "account")
        object.setValue(date(row["created_at"]), forKey: "createdAt")
        object.setValue(date(row["updated_at"]), forKey: "updatedAt")
    })

    static let paychecks = CloudTable(local: "Paycheck", remote: "paychecks", payload: { object, userId in
        compact([
            "id": (object.value(forKey: "id") as? UUID)?.uuidString,
            "user_id": userId,
            "account_id": ((object.value(forKey: "account") as? Account)?.id)?.uuidString,
            "name": requiredText(object.value(forKey: "name"), fallback: "Income"),
            "amount": requiredMoney(object.value(forKey: "amount")),
            "first_deposit_date": iso(object.value(forKey: "firstDepositDate") as? Date),
            "first_deposit_day": day(object.value(forKey: "firstDepositDate") as? Date),
            "notes": object.value(forKey: "notes"),
            "recurrence_type": object.value(forKey: "recurrenceType") ?? "monthly",
            "recurrence_interval": object.value(forKey: "recurrenceInterval") ?? 1,
            "auto_reconcile": object.value(forKey: "autoReconcile") ?? true,
            "created_at": requiredISO(object.value(forKey: "createdAt") as? Date),
            "updated_at": requiredISO(object.value(forKey: "updatedAt") as? Date)
        ])
    }, apply: { row, object, context in
        object.setValue(uuid(row["id"]), forKey: "id")
        object.setValue(row["name"], forKey: "name")
        object.setValue(decimal(row["amount"]), forKey: "amount")
        object.setValue(date(row["first_deposit_date"]) ?? date(row["first_deposit_day"]), forKey: "firstDepositDate")
        object.setValue(row["notes"], forKey: "notes")
        object.setValue(row["recurrence_type"], forKey: "recurrenceType")
        object.setValue(int16(row["recurrence_interval"]), forKey: "recurrenceInterval")
        object.setValue(row["auto_reconcile"] as? Bool ?? true, forKey: "autoReconcile")
        object.setValue(account(row["account_id"], context: context), forKey: "account")
        object.setValue(date(row["created_at"]), forKey: "createdAt")
        object.setValue(date(row["updated_at"]), forKey: "updatedAt")
    })

    static let ledger = CloudTable(local: "LedgerEntry", remote: "ledger_entries", payload: { object, userId in
        let entry = object as? LedgerEntry
        let status = LedgerStatusUpdate(
            pending: entry?.pendingFlag ?? false,
            isReconciled: entry?.isReconciledFlag ?? false
        )
        return merging(compact([
            "id": (object.value(forKey: "id") as? UUID)?.uuidString,
            "user_id": userId,
            "account_id": entry?.account?.id?.uuidString,
            "bill_id": entry?.bill?.id?.uuidString,
            "title": requiredText(object.value(forKey: "title"), fallback: "Untitled"),
            "amount": requiredMoney(object.value(forKey: "amount")),
            "entry_date": requiredISO(object.value(forKey: "date") as? Date),
            "entry_day": day(object.value(forKey: "date") as? Date),
            "notes": object.value(forKey: "notes"),
            "is_credit": object.value(forKey: "isCredit") ?? false,
            "category": object.value(forKey: "category"),
            "entry_type": object.value(forKey: "entryType") ?? "debit",
            "btc_amount": decimalString(object.value(forKey: "btcAmount")),
            "usd_amount": decimalString(object.value(forKey: "usdAmount")),
            "btc_price_at_transaction": decimalString(object.value(forKey: "btcPriceAtTransaction")),
            "fee_amount": requiredMoney(object.value(forKey: "feeAmount")),
            "sales_tax_amount": decimalString(object.value(forKey: "salesTaxAmount")),
            "merchant_name": entry?.merchantNameValue,
            "external_id": entry?.externalIdValue,
            "source": allowedToken(entry?.sourceValue, allowed: ["manual", "plaid", "csv", "strike", "mcp"], fallback: "manual"),
            "transfer_group_id": entry?.transferGroupIdValue?.uuidString,
            "kind": allowedToken(entry?.storedKind, allowed: ["spend", "income", "transfer", "card_payment", "fee", "refund", "adjustment"], fallback: "spend"),
            "is_business_expense": entry?.isBusinessExpenseFlag ?? false,
            "tax_category": validTax(entry?.taxCategoryValue),
            "import_batch_id": relationID(object.value(forKey: "importBatch")),
            "receipt_note": entry?.receiptNoteValue,
            "created_at": requiredISO(object.value(forKey: "createdAt") as? Date),
            "updated_at": requiredISO(object.value(forKey: "updatedAt") as? Date)
        ]), status.row)
    }, apply: { row, object, context in
        let entry = object as? LedgerEntry
        object.setValue(uuid(row["id"]), forKey: "id")
        object.setValue(row["title"], forKey: "title")
        object.setValue(decimal(row["amount"]), forKey: "amount")
        object.setValue(date(row["entry_date"]) ?? date(row["entry_day"]), forKey: "date")
        object.setValue(row["notes"], forKey: "notes")
        object.setValue(row["is_credit"] as? Bool ?? false, forKey: "isCredit")
        object.setValue(row["is_reconciled"] as? Bool ?? false, forKey: "isReconciled")
        object.setValue(row["category"], forKey: "category")
        object.setValue(row["entry_type"], forKey: "entryType")
        object.setValue(decimal(row["btc_amount"]), forKey: "btcAmount")
        object.setValue(decimal(row["usd_amount"]), forKey: "usdAmount")
        object.setValue(decimal(row["btc_price_at_transaction"]), forKey: "btcPriceAtTransaction")
        object.setValue(decimal(row["fee_amount"]), forKey: "feeAmount")
        if row.keys.contains("sales_tax_amount") {
            object.setValue(decimal(row["sales_tax_amount"]), forKey: "salesTaxAmount")
        }
        entry?.merchantNameValue = (row["merchant_name"] as? String) ?? ""
        entry?.externalIdValue = row["external_id"] as? String
        entry?.sourceValue = (row["source"] as? String) ?? "manual"
        entry?.pendingFlag = row["pending"] as? Bool ?? false
        entry?.transferGroupIdValue = uuid(row["transfer_group_id"])
        entry?.storedKind = (row["kind"] as? String) ?? "spend"
        entry?.isBusinessExpenseFlag = row["is_business_expense"] as? Bool ?? false
        entry?.taxCategoryValue = (row["tax_category"] as? String) ?? ""
        entry?.receiptNoteValue = (row["receipt_note"] as? String) ?? ""
        object.setValue(account(row["account_id"], context: context), forKey: "account")
        object.setValue(bill(row["bill_id"], context: context), forKey: "bill")
        object.setValue(date(row["created_at"]), forKey: "createdAt")
        object.setValue(date(row["updated_at"]), forKey: "updatedAt")
    })

    static let categories = CloudTable(local: "CategoryRecord", remote: "categories", payload: { object, userId in
        compact([
            "id": (object.value(forKey: "id") as? UUID)?.uuidString,
            "user_id": userId,
            "name": requiredText(object.value(forKey: "name"), fallback: "Category"),
            "color": object.value(forKey: "color"),
            "is_default": object.value(forKey: "isDefault") ?? false,
            "created_at": requiredISO(object.value(forKey: "createdAt") as? Date),
            "updated_at": requiredISO(object.value(forKey: "updatedAt") as? Date)
        ])
    }, apply: { row, object, _ in
        object.setValue(uuid(row["id"]), forKey: "id")
        object.setValue(row["name"], forKey: "name")
        object.setValue(row["color"], forKey: "color")
        object.setValue(row["is_default"] as? Bool ?? false, forKey: "isDefault")
        object.setValue(date(row["created_at"]), forKey: "createdAt")
        object.setValue(date(row["updated_at"]), forKey: "updatedAt")
    })

    static let batches = CloudTable(local: "ImportBatch", remote: "import_batches", payload: { object, userId in
        compact([
            "id": (object.value(forKey: "id") as? UUID)?.uuidString,
            "user_id": userId,
            "account_id": ((object.value(forKey: "account") as? Account)?.id)?.uuidString,
            "source": allowedToken(object.value(forKey: "source") as? String, allowed: ["manual", "plaid", "csv", "strike", "mcp"], fallback: "csv"),
            "file_name": object.value(forKey: "fileName"),
            "period_start": day(object.value(forKey: "periodStart") as? Date),
            "period_end": day(object.value(forKey: "periodEnd") as? Date),
            "statement_ending_balance": decimalString(object.value(forKey: "statementEndingBalance")),
            "created_at": requiredISO(object.value(forKey: "createdAt") as? Date),
            "updated_at": requiredISO(object.value(forKey: "updatedAt") as? Date)
        ])
    }, apply: { row, object, context in
        object.setValue(uuid(row["id"]), forKey: "id")
        object.setValue(row["source"], forKey: "source")
        object.setValue(row["file_name"], forKey: "fileName")
        object.setValue(date(row["period_start"]), forKey: "periodStart")
        object.setValue(date(row["period_end"]), forKey: "periodEnd")
        object.setValue(decimal(row["statement_ending_balance"]), forKey: "statementEndingBalance")
        object.setValue(account(row["account_id"], context: context), forKey: "account")
        object.setValue(date(row["created_at"]), forKey: "createdAt")
        object.setValue(date(row["updated_at"]), forKey: "updatedAt")
    })
}

private func requiredText(_ value: Any?, fallback: String) -> String {
    let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return text.isEmpty ? fallback : text
}

private func requiredMoney(_ value: Any?) -> String {
    decimalString(value) ?? "0"
}

private func requiredISO(_ date: Date?) -> String {
    iso(date) ?? iso(Date()) ?? "1970-01-01T00:00:00.000Z"
}

private func allowedToken(_ value: String?, allowed: Set<String>, fallback: String) -> String {
    let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if allowed.contains(text) { return text }
    if let match = allowed.first(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) {
        return match
    }
    return fallback
}

private func dayOfMonth(_ value: Int?) -> Int? {
    guard let value, (1...31).contains(value) else { return nil }
    return value
}

private func validTax(_ value: String?) -> String? {
    let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard ScheduleC.categories.contains(text) else { return nil }
    return text
}

private func relationID(_ value: Any?) -> String? {
    let object = value as? NSManagedObject
    let id = (value as? UUID) ?? (object?.value(forKey: "id") as? UUID)
    return id?.uuidString.lowercased()
}

private func merging(_ row: [String: Any], _ extra: [String: Any]) -> [String: Any] {
    var copy = row
    for (key, value) in extra {
        copy[key] = value
    }
    return copy
}

private func compact(_ row: [String: Any?]) -> [String: Any] {
    var result: [String: Any] = [:]
    for (key, value) in row {
        // Bulk upsert rejects the request unless every object has the same keys.
        result[key] = value ?? NSNull()
    }
    return result
}

private func iso(_ date: Date?) -> String? {
    guard let date else { return nil }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
}

private func day(_ date: Date?) -> String? {
    guard let date else { return nil }
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .current
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
}

private func date(_ value: Any?) -> Date? {
    CloudSyncDates.parse(value)
}

private func decimal(_ value: Any?) -> NSDecimalNumber? {
    guard let decimal = MoneyFormatting.storageDecimal(fromJSON: value) else { return nil }
    return NSDecimalNumber(decimal: decimal)
}

private func decimalString(_ value: Any?) -> String? {
    guard let number = value as? NSDecimalNumber else { return nil }
    return MoneyFormatting.plainStorageString(number.decimalValue)
}

private func jsonInt(_ value: Any?) -> Int? {
    if let value = value as? Int { return value }
    if let value = value as? NSNumber { return value.intValue }
    if let value = value as? String { return Int(value) }
    return nil
}

private func int16(_ value: Any?) -> Int16 {
    if let number = value as? Int { return Int16(number) }
    if let number = value as? NSNumber { return number.int16Value }
    return 0
}

private func uuid(_ value: Any?) -> UUID? {
    if let value = value as? String { return UUID(uuidString: value) }
    return nil
}

private func account(_ value: Any?, context: NSManagedObjectContext) -> Account? {
    guard let id = uuid(value) else { return nil }
    let request = NSFetchRequest<Account>(entityName: "Account")
    request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
    request.fetchLimit = 1
    return (try? context.fetch(request))?.first
}

private func bill(_ value: Any?, context: NSManagedObjectContext) -> Bill? {
    guard let id = uuid(value) else { return nil }
    let request = NSFetchRequest<Bill>(entityName: "Bill")
    request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
    request.fetchLimit = 1
    return (try? context.fetch(request))?.first
}

@MainActor
private struct LiveCloudDeletionRemote: CloudDeletionRemote {
    let service: CloudSyncService
    let token: String

    func detachAccountReferences(accountID: String, updatedAt: String) async throws {
        try await service.detachRemoteAccountReferences(accountID: accountID, updatedAt: updatedAt, token: token)
    }

    func deleteLedgerEntries(accountID: String) async throws {
        try await service.deleteRemoteLedgerEntries(accountID: accountID, token: token)
    }

    func detachBillReferences(billID: String, updatedAt: String) async throws {
        try await service.detachRemoteBillReferences(billID: billID, updatedAt: updatedAt, token: token)
    }

    func deleteLiveRow(entity: String, id: String) async throws {
        try await service.deleteRemoteLiveRow(entity: entity, id: id, token: token)
    }

    func upsertTombstone(entity: String, id: String, userId: String, deletedAt: String) async throws {
        try await service.upsertRemoteTombstone(entity: entity, id: id, userId: userId, deletedAt: deletedAt, token: token)
    }

    func revokeTombstone(entity: String, id: String) async throws {
        try await service.revokeRemoteTombstone(entity: entity, id: id, token: token)
    }
}
