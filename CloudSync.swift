import CoreData
import Foundation
import Supabase

enum SupabaseConfig {
    static var url: URL? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "SUPABASE_URL") as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("$("), let url = URL(string: trimmed) else { return nil }
        return url
    }

    static var anonKey: String? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "SUPABASE_ANON_KEY") as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("$(") else { return nil }
        return trimmed
    }

    static var isConfigured: Bool { url != nil && anonKey != nil }
}

enum CloudDeletionQueue {
    private static let key = "cloud.pendingDeletions"

    static func record(entity: String, id: UUID) {
        var rows = pending
        rows.append(["entity": entity, "id": id.uuidString])
        UserDefaults.standard.set(rows, forKey: key)
    }

    static var pending: [[String: String]] {
        UserDefaults.standard.array(forKey: key) as? [[String: String]] ?? []
    }

    static func clear(_ id: String) {
        let rows = pending.filter { $0["id"] != id }
        UserDefaults.standard.set(rows, forKey: key)
    }
}

@MainActor
final class CloudSyncService: ObservableObject {
    static let shared = CloudSyncService()

    @Published private(set) var email: String?
    @Published private(set) var lastSync: Date?
    @Published private(set) var status = "Signed out"
    @Published private(set) var isWorking = false

    private let didUploadKey = "cloud.didUpload"
    private let lastSyncKey = "cloud.lastSync"
    private var client: SupabaseClient?

    private init() {
        if let stored = UserDefaults.standard.object(forKey: lastSyncKey) as? Date {
            lastSync = stored
        }
        if SupabaseConfig.isConfigured {
            status = "Signed out. Local books stay on this device."
        } else {
            status = "Cloud sync needs a Supabase anon key in Config/Supabase.xcconfig."
        }
    }

    var isConfigured: Bool { SupabaseConfig.isConfigured }
    var didUpload: Bool { UserDefaults.standard.bool(forKey: didUploadKey) }

    func prepareSession() async {
        guard let client = try? makeClient() else { return }
        self.client = client
        if let session = try? await client.auth.session() {
            email = session.user.email
            status = "Signed in"
        }
    }

    func signIn(email: String, password: String) async throws {
        let client = try requireClient()
        let session = try await client.auth.signIn(email: email, password: password)
        self.email = session.user.email ?? email
        status = "Signed in"
    }

    func signOut() async {
        try? await client?.auth.signOut()
        email = nil
        status = "Signed out. Local books stay on this device."
    }

    func uploadLocalData(context: NSManagedObjectContext) async throws {
        isWorking = true
        defer { isWorking = false }
        let token = try await accessToken()
        let userId = try await userId()
        try await pushAll(context: context, token: token, userId: userId)
        UserDefaults.standard.set(true, forKey: didUploadKey)
        markSynced()
        status = "Upload finished"
    }

    func sync(context: NSManagedObjectContext) async throws {
        guard didUpload else {
            status = "Sign in, then upload this device before sync."
            return
        }
        isWorking = true
        defer { isWorking = false }
        let token = try await accessToken()
        let userId = try await userId()
        try await pushDeletions(token: token)
        try await pullDeletions(context: context, token: token)
        for table in CloudTable.all {
            try await pull(table, context: context, token: token)
            try await push(table, context: context, token: token, userId: userId)
        }
        markSynced()
        status = "Synced"
    }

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
        return try SupabaseClient(supabaseURL: url, supabaseKey: key)
    }

    private func requireClient() throws -> SupabaseClient {
        if let client { return client }
        let created = try makeClient()
        client = created
        return created
    }

    private func accessToken() async throws -> String {
        let client = try requireClient()
        return try await client.auth.session().accessToken
    }

    private func userId() async throws -> String {
        let client = try requireClient()
        return try await client.auth.session().user.id.uuidString.lowercased()
    }

    private func markSynced() {
        let now = Date()
        lastSync = now
        UserDefaults.standard.set(now, forKey: lastSyncKey)
    }

    private func pullDeletions(context: NSManagedObjectContext, token: String) async throws {
        let rows = try await get(path: "deletions?select=id,entity&order=deleted_at.asc", token: token)
        for row in rows {
            guard let entity = row["entity"] as? String, let id = uuid(row["id"]) else { continue }
            deleteLocal(entity: entity, id: id, context: context)
        }
        if context.hasChanges { try context.save() }
    }

    private func pushDeletions(token: String) async throws {
        for row in CloudDeletionQueue.pending {
            guard let entity = row["entity"], let id = row["id"] else { continue }
            let table = CloudTable.remoteName(forDeletion: entity)
            try await send(path: "\(table)?id=eq.\(id)", method: "DELETE", body: nil, token: token)
            CloudDeletionQueue.clear(id)
        }
    }

    private func pull(_ table: CloudTable, context: NSManagedObjectContext, token: String) async throws {
        let rows = try await get(path: "\(table.remote)?select=*&order=updated_at.asc", token: token)
        for row in rows {
            try apply(row, table: table, context: context)
        }
        if context.hasChanges { try context.save() }
    }

    private func push(_ table: CloudTable, context: NSManagedObjectContext, token: String, userId: String) async throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: table.local)
        let objects = (try? context.fetch(request)) ?? []
        for object in objects {
            let payload = table.payload(object, userId: userId)
            do {
                try await send(
                    path: "\(table.remote)?on_conflict=id",
                    method: "POST",
                    body: payload,
                    token: token,
                    prefer: "resolution=merge-duplicates,return=minimal"
                )
            } catch CloudSyncError.stale {
                if let id = payload["id"] as? String {
                    let remote = try await get(path: "\(table.remote)?id=eq.\(id)&select=*", token: token)
                    if let row = remote.first {
                        try apply(row, table: table, context: context)
                    }
                }
            }
        }
        if context.hasChanges { try context.save() }
    }

    private func pushAll(context: NSManagedObjectContext, token: String, userId: String) async throws {
        for table in CloudTable.all {
            try await push(table, context: context, token: token, userId: userId)
        }
    }

    private func apply(_ row: [String: Any], table: CloudTable, context: NSManagedObjectContext) throws {
        guard let id = uuid(row["id"]) else { return }
        if tombstoneExists(id, context: context) { return }
        let object = try fetchOrInsert(table.local, id: id, context: context)
        let remoteUpdated = date(row["updated_at"]) ?? Date.distantPast
        let localUpdated = object.value(forKey: "updatedAt") as? Date ?? .distantPast
        if object.value(forKey: "id") != nil, localUpdated > remoteUpdated { return }
        table.apply(row, to: object, context: context)
    }

    private func tombstoneExists(_ id: UUID, context: NSManagedObjectContext) -> Bool {
        false
    }

    private func deleteLocal(entity: String, id: UUID, context: NSManagedObjectContext) {
        let name = CloudTable.localName(forDeletion: entity)
        let request = NSFetchRequest<NSManagedObject>(entityName: name)
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        if let object = (try? context.fetch(request))?.first {
            context.delete(object)
        }
    }

    private func fetchOrInsert(_ entity: String, id: UUID, context: NSManagedObjectContext) throws -> NSManagedObject {
        let request = NSFetchRequest<NSManagedObject>(entityName: entity)
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        if let found = try context.fetch(request).first { return found }
        let created = NSEntityDescription.insertNewObject(forEntityName: entity, into: context)
        created.setValue(id, forKey: "id")
        return created
    }

    private func get(path: String, token: String) async throws -> [[String: Any]] {
        let data = try await request(path: path, method: "GET", body: nil, token: token, prefer: nil)
        let json = try JSONSerialization.jsonObject(with: data)
        return json as? [[String: Any]] ?? []
    }

    private func send(path: String, method: String, body: [String: Any]?, token: String, prefer: String? = "return=minimal") async throws {
        _ = try await request(path: path, method: method, body: body, token: token, prefer: prefer)
    }

    private func request(path: String, method: String, body: [String: Any]?, token: String, prefer: String?) async throws -> Data {
        guard let base = SupabaseConfig.url, let key = SupabaseConfig.anonKey else { throw CloudSyncError.notConfigured }
        guard let url = URL(string: "rest/v1/\(path)", relativeTo: base) else { throw CloudSyncError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let prefer { request.setValue(prefer, forHTTPHeaderField: "Prefer") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 500
        if code == 409 || code == 400 {
            let text = String(data: data, encoding: .utf8) ?? ""
            if text.contains("P0001") || text.contains("stale_write") {
                throw CloudSyncError.stale
            }
        }
        guard (200..<300).contains(code) else {
            let text = String(data: data, encoding: .utf8) ?? "Sync failed"
            throw CloudSyncError.server(text)
        }
        return data
    }

    private func uuid(_ value: Any?) -> UUID? {
        if let value = value as? UUID { return value }
        if let value = value as? String { return UUID(uuidString: value) }
        return nil
    }

    private func date(_ value: Any?) -> Date? {
        guard let raw = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
    }
}

enum CloudSyncError: LocalizedError {
    case notConfigured
    case stale
    case badURL
    case server(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Add the Supabase anon key before signing in."
        case .stale: return "A newer copy is already in the cloud."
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

    static let all: [CloudTable] = [.accounts, .bills, .paychecks, .ledger, .categories, .batches]

    static func remoteName(forDeletion entity: String) -> String {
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
            "name": object.value(forKey: "name"),
            "type": object.value(forKey: "type"),
            "starting_balance": decimalString(object.value(forKey: "startingBalance")),
            "is_hidden": object.value(forKey: "isHidden") ?? false,
            "currency": object.value(forKey: "currency") ?? "USD",
            "btc_display_format": object.value(forKey: "btcDisplayFormat"),
            "fee_percentage": decimalString(object.value(forKey: "feePercentage")),
            "sort_order": object.value(forKey: "order") ?? 0,
            "reserve_balance": decimalString(object.value(forKey: "reserveBalance")),
            "starting_balance_usd": decimalString(object.value(forKey: "startingBalanceUSD")),
            "starting_balance_btc_price": decimalString(object.value(forKey: "startingBalanceBTCPrice")),
            "is_snapshot": object.value(forKey: "isSnapshot") ?? false,
            "snapshot_balance": decimalString(object.value(forKey: "snapshotBalance")),
            "scope": account?.accountScope ?? "personal",
            "institution": account?.institutionValue,
            "last4": account?.last4Value,
            "plaid_account_id": account?.plaidAccountIdValue,
            "credit_limit": account?.creditLimitDecimal.map { "\($0)" },
            "statement_day": account?.statementDayValue,
            "payment_due_day": account?.paymentDueDayValue,
            "aliases": account?.aliases ?? [],
            "created_at": iso(object.value(forKey: "createdAt") as? Date),
            "updated_at": iso(object.value(forKey: "updatedAt") as? Date)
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
        compact([
            "id": (object.value(forKey: "id") as? UUID)?.uuidString,
            "user_id": userId,
            "account_id": ((object.value(forKey: "account") as? Account)?.id)?.uuidString,
            "name": object.value(forKey: "name"),
            "amount": decimalString(object.value(forKey: "amount")),
            "due_date": iso(object.value(forKey: "dueDate") as? Date),
            "due_day": day(object.value(forKey: "dueDate") as? Date),
            "is_paid": object.value(forKey: "isPaid") ?? false,
            "paid_date": iso(object.value(forKey: "paidDate") as? Date),
            "notes": object.value(forKey: "notes"),
            "category": object.value(forKey: "category"),
            "auto_pay": object.value(forKey: "autoPay") ?? false,
            "payment_card": object.value(forKey: "paymentCard"),
            "recurrence_type": object.value(forKey: "recurrenceType") ?? "none",
            "recurrence_interval": object.value(forKey: "recurrenceInterval") ?? 0,
            "series_id": (object.value(forKey: "seriesId") as? UUID)?.uuidString,
            "track_in_bitcoin": object.value(forKey: "trackInBitcoin") ?? false,
            "created_at": iso(object.value(forKey: "createdAt") as? Date),
            "updated_at": iso(object.value(forKey: "updatedAt") as? Date)
        ])
    }, apply: { row, object, context in
        object.setValue(uuid(row["id"]), forKey: "id")
        object.setValue(row["name"], forKey: "name")
        object.setValue(decimal(row["amount"]), forKey: "amount")
        object.setValue(date(row["due_date"]) ?? date(row["due_day"]), forKey: "dueDate")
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
            "name": object.value(forKey: "name"),
            "amount": decimalString(object.value(forKey: "amount")),
            "first_deposit_date": iso(object.value(forKey: "firstDepositDate") as? Date),
            "first_deposit_day": day(object.value(forKey: "firstDepositDate") as? Date),
            "notes": object.value(forKey: "notes"),
            "recurrence_type": object.value(forKey: "recurrenceType") ?? "monthly",
            "recurrence_interval": object.value(forKey: "recurrenceInterval") ?? 1,
            "auto_reconcile": object.value(forKey: "autoReconcile") ?? true,
            "created_at": iso(object.value(forKey: "createdAt") as? Date),
            "updated_at": iso(object.value(forKey: "updatedAt") as? Date)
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
        return compact([
            "id": (object.value(forKey: "id") as? UUID)?.uuidString,
            "user_id": userId,
            "account_id": entry?.account?.id?.uuidString,
            "bill_id": entry?.bill?.id?.uuidString,
            "title": object.value(forKey: "title"),
            "amount": decimalString(object.value(forKey: "amount")),
            "entry_date": iso(object.value(forKey: "date") as? Date),
            "entry_day": day(object.value(forKey: "date") as? Date),
            "notes": object.value(forKey: "notes"),
            "is_credit": object.value(forKey: "isCredit") ?? false,
            "is_reconciled": object.value(forKey: "isReconciled") ?? false,
            "category": object.value(forKey: "category"),
            "entry_type": object.value(forKey: "entryType") ?? "debit",
            "btc_amount": decimalString(object.value(forKey: "btcAmount")),
            "usd_amount": decimalString(object.value(forKey: "usdAmount")),
            "btc_price_at_transaction": decimalString(object.value(forKey: "btcPriceAtTransaction")),
            "fee_amount": decimalString(object.value(forKey: "feeAmount")),
            "merchant_name": entry?.merchantNameValue,
            "external_id": entry?.externalIdValue,
            "source": entry?.sourceValue ?? "manual",
            "pending": entry?.pendingFlag ?? false,
            "transfer_group_id": entry?.transferGroupIdValue?.uuidString,
            "kind": entry?.storedKind ?? "spend",
            "is_business_expense": entry?.isBusinessExpenseFlag ?? false,
            "tax_category": entry?.taxCategoryValue,
            "receipt_note": entry?.receiptNoteValue,
            "created_at": iso(object.value(forKey: "createdAt") as? Date),
            "updated_at": iso(object.value(forKey: "updatedAt") as? Date)
        ])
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
            "name": object.value(forKey: "name"),
            "color": object.value(forKey: "color"),
            "is_default": object.value(forKey: "isDefault") ?? false,
            "created_at": iso(object.value(forKey: "createdAt") as? Date),
            "updated_at": iso(object.value(forKey: "updatedAt") as? Date)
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
            "source": object.value(forKey: "source") ?? "csv",
            "file_name": object.value(forKey: "fileName"),
            "period_start": day(object.value(forKey: "periodStart") as? Date),
            "period_end": day(object.value(forKey: "periodEnd") as? Date),
            "statement_ending_balance": decimalString(object.value(forKey: "statementEndingBalance")),
            "created_at": iso(object.value(forKey: "createdAt") as? Date),
            "updated_at": iso(object.value(forKey: "updatedAt") as? Date)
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

private func compact(_ row: [String: Any?]) -> [String: Any] {
    var result: [String: Any] = [:]
    for (key, value) in row {
        if let value { result[key] = value }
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
    guard let raw = value as? String else { return nil }
    if raw.count == 10 {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: raw)
    }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
}

private func decimal(_ value: Any?) -> NSDecimalNumber? {
    if value is NSNull { return nil }
    if let number = value as? NSNumber { return NSDecimalNumber(decimal: number.decimalValue) }
    if let text = value as? String, let decimal = Decimal(string: text) { return NSDecimalNumber(decimal: decimal) }
    return nil
}

private func decimalString(_ value: Any?) -> String? {
    guard let number = value as? NSDecimalNumber else { return nil }
    return number.stringValue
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
