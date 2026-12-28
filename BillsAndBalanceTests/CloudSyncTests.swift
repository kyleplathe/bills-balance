import XCTest
import CoreData
@testable import BillsAndBalance

final class SupabaseConfigTests: XCTestCase {
    func testAppBundleIncludesCloudSyncSettings() {
        XCTAssertTrue(SupabaseConfig.isConfigured)
    }

    func testRejectsTruncatedOrUnresolvedURL() {
        XCTAssertNil(SupabaseConfig.parseURL(nil))
        XCTAssertNil(SupabaseConfig.parseURL(""))
        XCTAssertNil(SupabaseConfig.parseURL("https:"))
        XCTAssertNil(SupabaseConfig.parseURL("$(SUPABASE_URL)"))
        XCTAssertEqual(SupabaseConfig.parseURL("https://example.supabase.co")?.host, "example.supabase.co")
    }

    func testRejectsMissingOrSecretKey() {
        XCTAssertNil(SupabaseConfig.parseKey(nil))
        XCTAssertNil(SupabaseConfig.parseKey("  "))
        XCTAssertNil(SupabaseConfig.parseKey("$(SUPABASE_ANON_KEY)"))
        XCTAssertNil(SupabaseConfig.parseKey("sb_secret_example"))
        XCTAssertEqual(SupabaseConfig.parseKey(" sb_publishable_example "), "sb_publishable_example")
    }
}

final class CloudSyncDateTests: XCTestCase {
    private let kyleTimestamp = "2026-12-13T00:31:27.896532+00:00"

    func testParsesSupabaseMicrosecondTimestamp() {
        let parsed = CloudSyncDates.parse(kyleTimestamp)
        XCTAssertNotNil(parsed)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: parsed!)
        XCTAssertEqual(parts.year, 2026)
        XCTAssertEqual(parts.month, 12)
        XCTAssertEqual(parts.day, 13)
        XCTAssertEqual(parts.hour, 0)
        XCTAssertEqual(parts.minute, 31)
        XCTAssertEqual(parts.second, 27)

        let wholeSecond = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 0, minute: 31, second: 27))!
        XCTAssertEqual(parsed!.timeIntervalSince(wholeSecond), 0.896532, accuracy: 0.000001)
    }

    func testParsesSpaceSeparatedAndZuluTimestamps() {
        let spaced = CloudSyncDates.parse("2026-12-13 00:31:27.896532+00:00")
        let zulu = CloudSyncDates.parse("2026-12-13T00:31:27.896532Z")
        let plain = CloudSyncDates.parse("2026-12-13T00:31:27Z")
        let kyle = CloudSyncDates.parse(kyleTimestamp)
        XCTAssertEqual(spaced!.timeIntervalSince(kyle!), 0, accuracy: 0.000001)
        XCTAssertEqual(zulu!.timeIntervalSince(kyle!), 0, accuracy: 0.000001)
        XCTAssertEqual(kyle!.timeIntervalSince(plain!), 0.896532, accuracy: 0.000001)
    }

    func testParsesDateOnlyDay() {
        let parsed = CloudSyncDates.parse("2026-11-28")
        XCTAssertNotNil(parsed)
        let calendar = Calendar.current
        XCTAssertEqual(calendar.component(.year, from: parsed!), 2026)
        XCTAssertEqual(calendar.component(.month, from: parsed!), 11)
        XCTAssertEqual(calendar.component(.day, from: parsed!), 28)
    }
}

final class CloudSyncDeltaTests: XCTestCase {
    func testFullPullHasNoCursorAndIncrementalPullUsesOverlap() {
        let full = CloudSyncQuery.pullPath(table: "ledger_entries", since: nil, afterID: nil)
        XCTAssertTrue(full.hasPrefix("ledger_entries?"))
        XCTAssertTrue(full.contains("select=*"))
        XCTAssertTrue(full.contains("order=id.asc"))
        XCTAssertTrue(full.contains("limit=1000"))
        XCTAssertFalse(full.contains("updated_at=gte."))
        XCTAssertFalse(full.contains("id=gt."))

        let stored = CloudSyncDates.parse("2026-12-13T00:31:27.896532+00:00")!
        let since = CloudSyncWatermark.pullSince(stored: stored)
        XCTAssertEqual(stored.timeIntervalSince(since!), 120, accuracy: 0.001)

        let delta = CloudSyncQuery.pullPath(table: "ledger_entries", since: since, afterID: nil)
        XCTAssertTrue(delta.contains("updated_at=gte.\(CloudSyncQuery.encodeQueryValue(CloudSyncDates.format(since!)))"))
        XCTAssertFalse(delta.contains("+"))

        let page = CloudSyncQuery.pullPath(table: "ledger_entries", since: since, afterID: "ABC")
        XCTAssertTrue(page.contains("id=gt.abc"))
    }

    func testDeletionPullUsesItsOwnCursor() {
        let since = CloudSyncDates.parse("2026-12-01T00:00:00Z")!
        let path = CloudSyncQuery.deletionsPath(since: since, afterID: nil)
        XCTAssertTrue(path.contains("deleted_at=gte."))
        XCTAssertTrue(path.contains("select=id,entity,deleted_at"))
        XCTAssertFalse(path.contains("updated_at="))
    }

    func testPagesPastTheThousandRowCap() {
        let ids = (0..<1001).map { String(format: "00000000-0000-0000-0000-%012d", $0) }
        var after: String?
        var seen: [String] = []
        var pages = 0
        while pages < 5 {
            pages += 1
            let path = CloudSyncQuery.pullPath(table: "ledger_entries", since: nil, afterID: after)
            if let after {
                XCTAssertTrue(path.contains("id=gt.\(after)"))
            } else {
                XCTAssertFalse(path.contains("id=gt."))
            }
            let slice = ids.filter { after == nil || $0 > after! }.prefix(CloudSyncQuery.pageSize)
            let rows: [[String: Any]] = slice.map { ["id": $0, "updated_at": "2026-12-13T00:31:27.896532+00:00"] }
            seen.append(contentsOf: rows.compactMap { $0["id"] as? String })
            guard let next = CloudSyncQuery.nextPageID(after: after, page: rows) else { break }
            after = next
        }
        XCTAssertEqual(pages, 2)
        XCTAssertEqual(seen.count, 1001)
        XCTAssertEqual(seen.last, ids.last)
    }

    func testShortPageDoesNotAskForAnother() {
        let rows: [[String: Any]] = [["id": "00000000-0000-0000-0000-000000000001"]]
        XCTAssertNil(CloudSyncQuery.nextPageID(after: nil, page: rows, pageSize: 1000))
    }

    func testWatermarkAdvancesAndDoesNotMoveBackward() {
        let kyle = CloudSyncDates.parse("2026-12-13T00:31:27.896532+00:00")!
        let advanced = CloudSyncWatermark.advance(
            stored: nil,
            rows: [["updated_at": "2026-12-13T00:31:27.896532+00:00"]],
            key: "updated_at"
        )
        XCTAssertEqual(advanced!.timeIntervalSince(kyle), 0, accuracy: 0.000001)

        let kept = CloudSyncWatermark.advance(stored: kyle, rows: [], key: "updated_at")
        XCTAssertEqual(kept!.timeIntervalSince(kyle), 0, accuracy: 0.000001)

        let older = CloudSyncWatermark.advance(
            stored: kyle,
            rows: [["updated_at": "2026-11-01T00:00:00Z"]],
            key: "updated_at"
        )
        XCTAssertEqual(older!.timeIntervalSince(kyle), 0, accuracy: 0.000001)
        XCTAssertNil(CloudSyncWatermark.advance(stored: nil, rows: [], key: "updated_at"))
    }

    func testPushSkipsUnchangedRowsUnlessThereIsNoWatermark() {
        let watermark = Date().addingTimeInterval(-600)
        let old = Date().addingTimeInterval(-3600)
        let recent = Date()
        XCTAssertFalse(CloudSyncWatermark.needsPush(updatedAt: old, createdAt: old, since: watermark))
        XCTAssertTrue(CloudSyncWatermark.needsPush(updatedAt: recent, createdAt: old, since: watermark))
        XCTAssertTrue(CloudSyncWatermark.needsPush(updatedAt: nil, createdAt: nil, since: watermark))
        XCTAssertTrue(CloudSyncWatermark.needsPush(updatedAt: old, createdAt: old, since: nil))
        XCTAssertTrue(CloudSyncWatermark.needsPush(updatedAt: old, createdAt: old, since: watermark, isDirty: true))
    }

    func testUnpushedLocalEditIsKeptUntilTheServerIsNewer() {
        let local = Date()
        let older = local.addingTimeInterval(-60)
        let newer = local.addingTimeInterval(60)
        XCTAssertFalse(CloudSyncMerge.shouldApplyRemote(
            isNew: false, isUnappliedShell: false, localUpdated: local, remoteUpdated: older, hasUnpushedChanges: true
        ))
        XCTAssertFalse(CloudSyncMerge.shouldApplyRemote(
            isNew: false, isUnappliedShell: false, localUpdated: local, remoteUpdated: local, hasUnpushedChanges: true
        ))
        XCTAssertTrue(CloudSyncMerge.shouldApplyRemote(
            isNew: false, isUnappliedShell: false, localUpdated: local, remoteUpdated: newer, hasUnpushedChanges: true
        ))
        XCTAssertTrue(CloudSyncMerge.shouldApplyRemoteTombstone(
            localUpdated: older, tombstoneDeletedAt: local, hasUnpushedChanges: true
        ))
        XCTAssertFalse(CloudSyncMerge.shouldApplyRemoteTombstone(
            localUpdated: newer, tombstoneDeletedAt: local, hasUnpushedChanges: true
        ))
        XCTAssertTrue(CloudSyncMerge.shouldApplyRemoteTombstone(
            localUpdated: older, tombstoneDeletedAt: local, hasUnpushedChanges: false
        ))
    }

    func testTombstonedRowIsNotUploaded() {
        let id = UUID()
        defer { CloudDeletionQueue.clear(id.uuidString) }
        CloudDeletionQueue.record(entity: "ledger_entry", id: id)
        let queued = CloudDeletionQueue.pending.first { $0["id"]?.lowercased() == id.uuidString.lowercased() }
        XCTAssertEqual(queued?["entity"], "ledger_entry")
        XCTAssertNotNil(queued?["deleted_at"])
        let body = CloudDeletionQueue.tombstoneBody(
            entity: "ledger_entry",
            id: id.uuidString,
            userId: UUID().uuidString,
            deletedAt: queued?["deleted_at"] ?? ""
        )
        XCTAssertEqual(Set(body.keys), Set(["id", "user_id", "entity", "deleted_at"]))
        XCTAssertFalse(CloudSyncPush.shouldUpload(id: id, isDirty: true, updatedAt: Date(), createdAt: Date(), since: nil))
        XCTAssertTrue(CloudSyncPush.shouldUpload(id: UUID(), isDirty: true, updatedAt: Date().addingTimeInterval(-10_000), createdAt: nil, since: Date()))
    }

    func testPaymentAndReconcileCodingKeysAreOnTheWire() throws {
        let ledger = try JSONEncoder().encode(LedgerStatusUpdate(pending: false, isReconciled: true))
        let ledgerJSON = try XCTUnwrap(String(data: ledger, encoding: .utf8))
        XCTAssertTrue(ledgerJSON.contains("\"pending\":false"))
        XCTAssertTrue(ledgerJSON.contains("\"is_reconciled\":true"))

        let paid = try JSONEncoder().encode(BillPaymentUpdate(isPaid: true, paidDate: "2026-12-15T00:00:00.000Z"))
        let paidJSON = try XCTUnwrap(String(data: paid, encoding: .utf8))
        XCTAssertTrue(paidJSON.contains("\"is_paid\":true"))
        XCTAssertTrue(paidJSON.contains("\"paid_date\":\"2026-12-15T00:00:00.000Z\""))

        let unpaid = try JSONEncoder().encode(BillPaymentUpdate(isPaid: false, paidDate: nil))
        let unpaidJSON = try XCTUnwrap(String(data: unpaid, encoding: .utf8))
        XCTAssertTrue(unpaidJSON.contains("\"is_paid\":false"))
        XCTAssertTrue(unpaidJSON.contains("\"paid_date\":null"))
    }

    func testNewAndShellRowsAlwaysTakeTheServerCopy() {
        let remote = CloudSyncDates.parse("2026-12-13T00:31:27.896532+00:00")
        XCTAssertTrue(CloudSyncMerge.shouldApplyRemote(
            isNew: true,
            isUnappliedShell: false,
            localUpdated: Date(),
            remoteUpdated: remote
        ))
        XCTAssertTrue(CloudSyncMerge.shouldApplyRemote(
            isNew: false,
            isUnappliedShell: true,
            localUpdated: Date(),
            remoteUpdated: remote
        ))
        XCTAssertFalse(CloudSyncMerge.shouldApplyRemote(
            isNew: false,
            isUnappliedShell: false,
            localUpdated: Date(),
            remoteUpdated: remote
        ))
    }

    func testAutomaticSyncIsThrottledAndManualSavesAreNotAFeedbackLoop() {
        let now = Date()
        XCTAssertFalse(CloudSyncScheduling.shouldRunAutomatic(
            isWorking: true, isSignedIn: true, didCompleteHandshake: true, lastStarted: nil, now: now
        ))
        XCTAssertFalse(CloudSyncScheduling.shouldRunAutomatic(
            isWorking: false, isSignedIn: false, didCompleteHandshake: true, lastStarted: nil, now: now
        ))
        XCTAssertTrue(CloudSyncScheduling.shouldRunAutomatic(
            isWorking: false, isSignedIn: true, didCompleteHandshake: false, lastStarted: nil, now: now
        ))
        XCTAssertFalse(CloudSyncScheduling.shouldRunAutomatic(
            isWorking: false, isSignedIn: true, didCompleteHandshake: true, lastStarted: now.addingTimeInterval(-5), now: now
        ))
        XCTAssertTrue(CloudSyncScheduling.shouldRunAutomatic(
            isWorking: false, isSignedIn: true, didCompleteHandshake: true, lastStarted: now.addingTimeInterval(-31), now: now
        ))
        XCTAssertFalse(CloudSyncScheduling.shouldScheduleSaveSync(
            applyingRemoteChanges: true, isSignedIn: true, didCompleteHandshake: true
        ))
        XCTAssertTrue(CloudSyncScheduling.shouldScheduleSaveSync(
            applyingRemoteChanges: false, isSignedIn: true, didCompleteHandshake: true
        ))
        XCTAssertTrue(CloudSyncScheduling.shouldScheduleSaveSync(
            applyingRemoteChanges: false, isSignedIn: true, didCompleteHandshake: false
        ))
        XCTAssertFalse(CloudSyncScheduling.shouldScheduleSaveSync(
            applyingRemoteChanges: false, isSignedIn: false, didCompleteHandshake: true
        ))
    }

    func testPlusInTimestampsIsEncoded() {
        XCTAssertEqual(CloudSyncQuery.encodeQueryValue("2026-12-13T00:31:27.896532+00:00"), "2026-12-13T00:31:27.896532%2B00:00")
    }

    func testEmptyDeviceSignInPullsWithoutLocalRows() {
        XCTAssertTrue(CloudSyncHandshake.startsWithTwoWaySync(localRowCount: 0))
        XCTAssertTrue(CloudSyncHandshake.startsWithTwoWaySync(localRowCount: 12))
        XCTAssertFalse(CloudSyncHandshake.emptyLocalBlocksSync(localRowCount: 0))
        XCTAssertFalse(CloudSyncHandshake.emptyLocalUploadIsFailure(uploadedCount: 0))
        XCTAssertTrue(CloudSyncHandshake.shouldMarkReady(syncSucceeded: true, localRowCountAtStart: 0))
        XCTAssertFalse(CloudSyncHandshake.shouldMarkReady(syncSucceeded: false, localRowCountAtStart: 0))
    }

    func testSyncNowIsTwoWayEvenWhenLocalCountsStartedAtZero() {
        XCTAssertTrue(CloudSyncHandshake.manualSyncIsTwoWay(
            isSignedIn: true, didCompleteHandshake: false, localRowCount: 0
        ))
        XCTAssertTrue(CloudSyncHandshake.manualSyncIsTwoWay(
            isSignedIn: true, didCompleteHandshake: true, localRowCount: 0
        ))
        XCTAssertFalse(CloudSyncHandshake.manualSyncIsTwoWay(
            isSignedIn: false, didCompleteHandshake: false, localRowCount: 0
        ))
        let fullPull = CloudSyncQuery.pullPath(table: "accounts", since: nil, afterID: nil)
        XCTAssertFalse(fullPull.contains("updated_at=gte."))
        XCTAssertTrue(fullPull.contains("select=*"))
    }

    func testGrokPairingAllowsAPullFirstSecondDevice() {
        XCTAssertTrue(CloudSyncHandshake.grokPairingAllowed(isSignedIn: true, didCompleteHandshake: true))
        XCTAssertFalse(CloudSyncHandshake.grokPairingAllowed(isSignedIn: true, didCompleteHandshake: false))
        XCTAssertFalse(CloudSyncHandshake.grokPairingAllowed(isSignedIn: false, didCompleteHandshake: true))
    }

    func testPasswordRecoveryValidation() {
        XCTAssertTrue(CloudPasswordRecovery.isValidEmail(" Person@Example.COM "))
        XCTAssertEqual(CloudPasswordRecovery.normalizedEmail(" Person@Example.COM "), "person@example.com")
        XCTAssertFalse(CloudPasswordRecovery.isValidEmail("missing-at-sign"))
        XCTAssertFalse(CloudPasswordRecovery.isValidEmail("@example.com"))
        XCTAssertEqual(CloudPasswordRecovery.normalizedOTP("12 34-56"), "123456")
        XCTAssertTrue(CloudPasswordRecovery.isValidOTP("123456"))
        XCTAssertFalse(CloudPasswordRecovery.isValidOTP("12345"))
        let tooShort = String(repeating: "a", count: 5)
        let candidate = String(repeating: "b", count: 7)
        let mismatch = String(repeating: "c", count: 7)
        XCTAssertEqual(
            CloudPasswordRecovery.passwordProblem(tooShort, confirmation: tooShort),
            "Use at least 6 characters for the new password."
        )
        XCTAssertEqual(
            CloudPasswordRecovery.passwordProblem(candidate, confirmation: mismatch),
            "The new passwords do not match."
        )
        XCTAssertNil(CloudPasswordRecovery.passwordProblem(candidate, confirmation: candidate))
    }

    func testSalesTaxDecodesNullZeroAndValue() throws {
        let decoder = JSONDecoder()
        let unknown = try decoder.decode(LedgerEntry.Remote.self, from: Data(#"{"sales_tax_amount":null}"#.utf8))
        XCTAssertNil(unknown.salesTaxAmount)

        let exempt = try decoder.decode(LedgerEntry.Remote.self, from: Data(#"{"sales_tax_amount":0}"#.utf8))
        XCTAssertEqual(exempt.salesTaxAmount, Decimal(string: "0"))

        let exemptText = try decoder.decode(LedgerEntry.Remote.self, from: Data(#"{"sales_tax_amount":"0.00"}"#.utf8))
        XCTAssertEqual(exemptText.salesTaxAmount, Decimal(string: "0"))

        let charged = try decoder.decode(LedgerEntry.Remote.self, from: Data(#"{"sales_tax_amount":1.25}"#.utf8))
        XCTAssertEqual(charged.salesTaxAmount, Decimal(string: "1.25"))

        let chargedText = try decoder.decode(LedgerEntry.Remote.self, from: Data(#"{"sales_tax_amount":"1.25"}"#.utf8))
        XCTAssertEqual(chargedText.salesTaxAmount, Decimal(string: "1.25"))

        let camel = try decoder.decode(LedgerEntry.Remote.self, from: Data(#"{"salesTaxAmount":9.99}"#.utf8))
        XCTAssertNil(camel.salesTaxAmount)

        let encoded = try JSONEncoder().encode(LedgerEntry.Remote(salesTaxAmount: Decimal(string: "1.25")))
        let again = try decoder.decode(LedgerEntry.Remote.self, from: encoded)
        XCTAssertEqual(again.salesTaxAmount, Decimal(string: "1.25"))
        let json = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertTrue(json.contains("\"sales_tax_amount\":\"1.25\""))
    }
}

@MainActor
final class CloudSyncApplyTests: XCTestCase {
    private var persistence: PersistenceController!
    private var context: NSManagedObjectContext!

    override func setUp() async throws {
        persistence = PersistenceController(inMemory: true)
        context = persistence.container.viewContext
    }

    private func makeAccount(id: UUID) -> Account {
        let account = Account(context: context)
        account.id = id
        account.name = "Checking"
        account.type = "checking"
        account.currencyCode = "USD"
        account.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        account.updatedAt = account.createdAt
        return account
    }

    private func remoteLedgerRow(id: UUID, accountID: UUID, title: String, updatedAt: String) -> [String: Any] {
        [
            "id": id.uuidString,
            "account_id": accountID.uuidString,
            "title": title,
            "amount": "42.15",
            "entry_date": "2026-11-28T18:30:00.123456+00:00",
            "entry_day": "2026-11-28",
            "notes": "late november",
            "is_credit": false,
            "is_reconciled": true,
            "category": "Food & Dining",
            "entry_type": "debit",
            "usd_amount": "42.15",
            "merchant_name": "Market",
            "external_id": "plaid-tx-1",
            "source": "plaid",
            "pending": false,
            "kind": "spend",
            "is_business_expense": false,
            "tax_category": "Groceries",
            "receipt_note": "week of thanksgiving",
            "created_at": "2026-11-28T18:30:00.123456+00:00",
            "updated_at": updatedAt,
            "user_id": UUID().uuidString
        ]
    }

    func testPullsCloudBooksOntoABlankDeviceWithZeroLocalRows() throws {
        XCTAssertEqual(try context.count(for: NSFetchRequest<Account>(entityName: "Account")), 0)
        XCTAssertEqual(try context.count(for: NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")), 0)
        XCTAssertEqual(try context.count(for: NSFetchRequest<Bill>(entityName: "Bill")), 0)

        let accountID = UUID()
        let entryID = UUID()
        let billID = UUID()
        try CloudSyncService.shared.applyRemoteRow(
            [
                "id": accountID.uuidString,
                "name": "Checking",
                "type": "checking",
                "starting_balance": "100.00",
                "currency": "USD",
                "created_at": "2026-11-01T00:00:00Z",
                "updated_at": "2026-12-13T00:31:27.896532+00:00"
            ],
            entityName: "Account",
            context: context
        )
        try CloudSyncService.shared.applyRemoteRow(
            [
                "id": billID.uuidString,
                "name": "Rent",
                "amount": "1200.00",
                "due_date": "2026-12-28T00:00:00Z",
                "is_paid": false,
                "created_at": "2026-12-01T00:00:00Z",
                "updated_at": "2026-12-13T00:31:27.896532+00:00"
            ],
            entityName: "Bill",
            context: context
        )
        try CloudSyncService.shared.applyRemoteRow(
            remoteLedgerRow(
                id: entryID,
                accountID: accountID,
                title: "Grocery",
                updatedAt: "2026-12-13T00:31:27.896532+00:00"
            ),
            entityName: "LedgerEntry",
            context: context
        )
        try context.save()

        let accounts = try context.fetch(NSFetchRequest<Account>(entityName: "Account"))
        let bills = try context.fetch(NSFetchRequest<Bill>(entityName: "Bill"))
        let entries = try context.fetch(NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry"))
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts.first?.name, "Checking")
        XCTAssertEqual(bills.count, 1)
        XCTAssertEqual(bills.first?.name, "Rent")
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.title, "Grocery")
        XCTAssertEqual(entries.first?.account?.id, accountID)
        XCTAssertTrue(CloudSyncHandshake.startsWithTwoWaySync(localRowCount: 0))
        XCTAssertFalse(CloudSyncHandshake.emptyLocalBlocksSync(localRowCount: 0))
    }

    func testPullsBrandNewRemoteLedgerRowIntoAnEmptyStore() throws {
        let accountID = UUID()
        let entryID = UUID()
        _ = makeAccount(id: accountID)
        try context.save()

        try CloudSyncService.shared.applyRemoteRow(
            remoteLedgerRow(
                id: entryID,
                accountID: accountID,
                title: "Grocery",
                updatedAt: "2026-12-13T00:31:27.896532+00:00"
            ),
            entityName: "LedgerEntry",
            context: context
        )
        try context.save()

        let request = NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")
        let entries = try context.fetch(request)
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.id, entryID)
        XCTAssertEqual(entry.title, "Grocery")
        XCTAssertEqual(entry.amount?.decimalValue, Decimal(string: "42.15"))
        XCTAssertEqual(entry.usdAmount?.decimalValue, Decimal(string: "42.15"))
        XCTAssertEqual(entry.notes, "late november")
        XCTAssertFalse(entry.isCredit)
        XCTAssertTrue(entry.isReconciledFlag)
        XCTAssertEqual(entry.category, "Food & Dining")
        XCTAssertEqual(entry.entryType, "debit")
        XCTAssertEqual(entry.merchantNameValue, "Market")
        XCTAssertEqual(entry.externalIdValue, "plaid-tx-1")
        XCTAssertEqual(entry.sourceValue, "plaid")
        XCTAssertFalse(entry.pendingFlag)
        XCTAssertEqual(entry.storedKind, "spend")
        XCTAssertFalse(entry.isBusinessExpenseFlag)
        XCTAssertEqual(entry.taxCategoryValue, "Groceries")
        XCTAssertEqual(entry.receiptNoteValue, "week of thanksgiving")
        XCTAssertEqual(entry.account?.id, accountID)
        XCTAssertEqual(entry.account?.name, "Checking")

        let expectedUpdated = CloudSyncDates.parse("2026-12-13T00:31:27.896532+00:00")!
        let expectedCreated = CloudSyncDates.parse("2026-11-28T18:30:00.123456+00:00")!
        XCTAssertEqual(entry.updatedAt!.timeIntervalSince(expectedUpdated), 0, accuracy: 0.000001)
        XCTAssertEqual(entry.createdAt!.timeIntervalSince(expectedCreated), 0, accuracy: 0.000001)
        XCTAssertEqual(entry.date!.timeIntervalSince(expectedCreated), 0, accuracy: 0.000001)
    }

    func testHealsBlankShellLeftByASkippedPull() throws {
        let accountID = UUID()
        let entryID = UUID()
        _ = makeAccount(id: accountID)
        let shell = LedgerEntry(context: context)
        shell.id = entryID
        shell.updatedAt = Date()
        try context.save()

        try CloudSyncService.shared.applyRemoteRow(
            remoteLedgerRow(
                id: entryID,
                accountID: accountID,
                title: "December rent",
                updatedAt: "2026-12-13T00:31:27.896532+00:00"
            ),
            entityName: "LedgerEntry",
            context: context
        )

        let request = NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")
        let entries = try context.fetch(request)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.title, "December rent")
        XCTAssertEqual(entries.first?.sourceValue, "plaid")
        XCTAssertEqual(entries.first?.account?.id, accountID)
        XCTAssertEqual(entries.first?.amount?.decimalValue, Decimal(string: "42.15"))
    }

    func testIncrementalApplyKeepsNewerLocalRowAndTakesNewerRemoteRow() throws {
        let accountID = UUID()
        let entryID = UUID()
        _ = makeAccount(id: accountID)
        try CloudSyncService.shared.applyRemoteRow(
            remoteLedgerRow(
                id: entryID,
                accountID: accountID,
                title: "Grocery",
                updatedAt: "2026-12-13T00:31:27.896532+00:00"
            ),
            entityName: "LedgerEntry",
            context: context
        )

        try CloudSyncService.shared.applyRemoteRow(
            remoteLedgerRow(
                id: entryID,
                accountID: accountID,
                title: "Stale server edit",
                updatedAt: "2026-12-01T00:00:00Z"
            ),
            entityName: "LedgerEntry",
            context: context
        )
        let request = NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")
        XCTAssertEqual(try context.fetch(request).first?.title, "Grocery")

        try CloudSyncService.shared.applyRemoteRow(
            remoteLedgerRow(
                id: entryID,
                accountID: accountID,
                title: "Posted paycheck",
                updatedAt: "2026-12-13T02:00:00.000000+00:00"
            ),
            entityName: "LedgerEntry",
            context: context
        )
        XCTAssertEqual(try context.fetch(request).first?.title, "Posted paycheck")
        XCTAssertEqual(try context.fetch(request).count, 1)
    }

    func testPullDecodesJSONNumbersWithoutBinaryNoise() throws {
        let billID = UUID()
        let payload = """
        {"id":"\(billID.uuidString)","name":"T-Mobile","amount":66.15,"due_date":"2026-12-28T00:00:00Z","is_paid":false,"auto_pay":true,"recurrence_type":"monthly","recurrence_interval":1,"created_at":"2026-12-01T00:00:00Z","updated_at":"2026-12-13T00:31:27.896532+00:00"}
        """
        let row = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as! [String: Any]
        try CloudSyncService.shared.applyRemoteRow(row, entityName: "Bill", context: context)
        try context.save()

        let bills = try context.fetch(NSFetchRequest<Bill>(entityName: "Bill"))
        let bill = try XCTUnwrap(bills.first { $0.id == billID })
        XCTAssertEqual(bill.name, "T-Mobile")
        XCTAssertEqual(bill.amount?.decimalValue, Decimal(string: "66.15"))
        XCTAssertEqual(bill.amount?.stringValue, "66.15")
        XCTAssertEqual(MoneyFormatting.currencyString(bill.amount!.decimalValue), "$66.15")

        let noisyID = UUID()
        let noisy: [String: Any] = [
            "id": noisyID.uuidString,
            "name": "Apple",
            "amount": "79.98999999999999",
            "due_date": "2027-09-22T00:00:00Z",
            "updated_at": "2026-12-13T00:31:27.896532+00:00"
        ]
        try CloudSyncService.shared.applyRemoteRow(noisy, entityName: "Bill", context: context)

        let accountID = UUID()
        _ = makeAccount(id: accountID)
        var ledger = remoteLedgerRow(
            id: UUID(),
            accountID: accountID,
            title: "Satoshi",
            updatedAt: "2026-12-13T00:31:27.896532+00:00"
        )
        ledger["btc_amount"] = NSNumber(value: 0.00000001)
        ledger["usd_amount"] = NSNumber(value: 62.1)
        try CloudSyncService.shared.applyRemoteRow(ledger, entityName: "LedgerEntry", context: context)
        try context.save()

        let apple = try XCTUnwrap(try context.fetch(NSFetchRequest<Bill>(entityName: "Bill")).first { $0.id == noisyID })
        XCTAssertEqual(apple.amount?.decimalValue, Decimal(string: "79.99"))
        XCTAssertEqual(MoneyFormatting.currencyString(apple.amount!.decimalValue), "$79.99")

        let entry = try XCTUnwrap(try context.fetch(NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")).first { $0.title == "Satoshi" })
        XCTAssertEqual(entry.btcAmount?.decimalValue, Decimal(string: "0.00000001"))
        XCTAssertEqual(entry.usdAmount?.decimalValue, Decimal(string: "62.1"))
        XCTAssertEqual(MoneyFormatting.currencyString(entry.usdAmount!.decimalValue), "$62.10")
        XCTAssertEqual(MoneyFormatting.plainStorageString(entry.btcAmount!.decimalValue), "0.00000001")
    }

    func testSalesTaxRoundTripKeepsNullZeroAndValueThroughUpsert() throws {
        let accountID = UUID()
        _ = makeAccount(id: accountID)
        let userID = UUID().uuidString

        let unknownID = UUID()
        try applySalesTax("null", id: unknownID, accountID: accountID, title: "Unknown tax")
        let unknown = try entry(titled: "Unknown tax")
        XCTAssertNil(unknown.salesTaxAmountDecimal)
        XCTAssertTrue(CloudSyncService.shared.ledgerUpsertPayload(for: unknown, userId: userID)["sales_tax_amount"] is NSNull)

        let exemptID = UUID()
        try applySalesTax("0", id: exemptID, accountID: accountID, title: "Exempt")
        let exempt = try entry(titled: "Exempt")
        XCTAssertEqual(exempt.salesTaxAmountDecimal, Decimal(string: "0"))
        XCTAssertEqual(CloudSyncService.shared.ledgerUpsertPayload(for: exempt, userId: userID)["sales_tax_amount"] as? String, "0")

        let taxedID = UUID()
        try applySalesTax("1.25", id: taxedID, accountID: accountID, title: "Hardware")
        let taxed = try entry(titled: "Hardware")
        XCTAssertEqual(taxed.salesTaxAmountDecimal, Decimal(string: "1.25"))

        taxed.salesTaxAmountDecimal = Decimal(string: "1.25")
        let viewModel = AccountViewModel(context: context)
        viewModel.updateLedgerEntry(
            taxed,
            date: taxed.date ?? Date(),
            title: "Hardware store",
            btcAmount: nil,
            usdAmount: taxed.usdAmountDecimal,
            btcPrice: nil,
            isReconciled: true,
            notes: "late november",
            category: taxed.category,
            feeAmount: nil,
            salesTaxAmount: taxed.salesTaxAmountDecimal
        )
        let edited = try entry(titled: "Hardware store")
        XCTAssertEqual(edited.salesTaxAmountDecimal, Decimal(string: "1.25"))
        let payload = CloudSyncService.shared.ledgerUpsertPayload(for: edited, userId: userID)
        XCTAssertEqual(payload["title"] as? String, "Hardware store")
        XCTAssertEqual(payload["sales_tax_amount"] as? String, "1.25")

        var omitted = remoteLedgerRow(id: taxedID, accountID: accountID, title: "Hardware store", updatedAt: "2027-01-01T00:00:00Z")
        omitted.removeValue(forKey: "sales_tax_amount")
        try CloudSyncService.shared.applyRemoteRow(omitted, entityName: "LedgerEntry", context: context)
        XCTAssertEqual(try entry(titled: "Hardware store").salesTaxAmountDecimal, Decimal(string: "1.25"))
    }

    func testMonthlySalesTaxSplitsPersonalAndFlagsBusinessParts() throws {
        let personal = makeAccount(id: UUID())
        personal.accountScope = "personal"
        let business = makeAccount(id: UUID())
        business.name = "Shop"
        business.accountScope = "business"
        let day = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 10))!

        addSpend(account: personal, title: "Groceries", usd: 20, tax: Decimal(string: "1.25"), category: "Food", taxCategory: nil, date: day)
        addSpend(account: personal, title: "Hobby parts", usd: 10, tax: Decimal(string: "0.50"), category: "COGS / Parts", taxCategory: nil, date: day)
        addSpend(account: business, title: "Brake pads", usd: 40, tax: Decimal(string: "4.00"), category: nil, taxCategory: "COGS / Parts", date: day)
        addSpend(account: business, title: "Resale bolts", usd: 8, tax: Decimal(0), category: nil, taxCategory: "COGS / Parts", date: day)
        addSpend(account: business, title: "Unknown vendor", usd: 12, tax: nil, category: nil, taxCategory: "COGS / Parts", date: day)
        try context.save()

        let reports = ReportsViewModel(context: context, bitcoinPriceService: .shared)
        let snapshot = reports.makeSnapshot(period: .month, date: day)
        XCTAssertEqual(snapshot.salesTaxPaid.personal, try XCTUnwrap(Decimal(string: "1.75")))
        XCTAssertEqual(snapshot.salesTaxPaid.business, try XCTUnwrap(Decimal(string: "4.00")))
        XCTAssertEqual(snapshot.salesTaxPaid.resaleFlags.map(\.title), ["Brake pads"])
        XCTAssertEqual(snapshot.salesTaxPaid.resaleFlags.first?.tax, try XCTUnwrap(Decimal(string: "4.00")))
    }

    func testCreditCardMonthReportsSkipIdleCards() throws {
        let checking = makeAccount(id: UUID())
        checking.name = "Checking"
        checking.type = "checking"
        let active = makeAccount(id: UUID())
        active.name = "Sapphire"
        active.type = "credit"
        let idle = makeAccount(id: UUID())
        idle.name = "Unused"
        idle.type = "credit"
        let day = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 10))!

        addSpend(account: active, title: "Hardware", usd: 40, tax: nil, category: "Shopping", taxCategory: nil, date: day)
        try context.save()

        let reports = ReportsViewModel(context: context, bitcoinPriceService: .shared)
        let cards = reports.creditCardMonthReports(for: day)
        XCTAssertEqual(cards.map(\.title), ["Sapphire"])
        XCTAssertFalse(cards.contains { $0.title == checking.name || $0.title == idle.name })
        XCTAssertEqual(cards.first?.spent, 40)
        XCTAssertEqual(cards.first?.paid, 0)
    }

    private func applySalesTax(_ jsonValue: String, id: UUID, accountID: UUID, title: String) throws {
        var row = remoteLedgerRow(id: id, accountID: accountID, title: title, updatedAt: "2026-12-13T00:31:27.896532+00:00")
        let wrapped = try JSONSerialization.jsonObject(with: Data("{\"sales_tax_amount\":\(jsonValue)}".utf8)) as! [String: Any]
        row["sales_tax_amount"] = wrapped["sales_tax_amount"] ?? NSNull()
        try CloudSyncService.shared.applyRemoteRow(row, entityName: "LedgerEntry", context: context)
    }

    private func entry(titled title: String) throws -> LedgerEntry {
        let request = NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")
        return try XCTUnwrap(try context.fetch(request).first { $0.title == title })
    }

    private func addSpend(
        account: Account,
        title: String,
        usd: Decimal,
        tax: Decimal?,
        category: String?,
        taxCategory: String?,
        date: Date
    ) {
        let entry = LedgerEntry(context: context)
        entry.id = UUID()
        entry.account = account
        entry.title = title
        entry.amount = NSDecimalNumber(decimal: usd)
        entry.usdAmount = NSDecimalNumber(decimal: usd)
        entry.date = date
        entry.createdAt = date
        entry.updatedAt = date
        entry.isCredit = false
        entry.entryType = "debit"
        entry.storedKind = LedgerKind.spend
        entry.category = category
        entry.taxCategoryValue = taxCategory ?? ""
        entry.salesTaxAmountDecimal = tax
        entry.isBusinessExpenseFlag = account.accountScope == "business"
    }

    func testReconcileStaysClearedAcrossAnOlderPullAndYieldsToANewerServerEdit() throws {
        let viewModel = AccountViewModel(context: context)
        let account = viewModel.addAccount(name: "Checking", type: "checking", startingBalance: 100)
        let entry = viewModel.addManualEntry(
            to: account,
            title: "Grocery",
            btcAmount: nil,
            usdAmount: 12,
            btcPriceAtTransaction: nil,
            date: Date(),
            notes: nil,
            isReconciled: false
        )
        let entryID = try XCTUnwrap(entry.id)
        defer {
            CloudDirtySet.clear(entryID)
            CloudDeletionQueue.clear(entryID.uuidString)
        }

        viewModel.toggleReconciled(for: entry)
        XCTAssertTrue(entry.isReconciledFlag)
        XCTAssertFalse(entry.pendingFlag)
        XCTAssertNotNil(entry.updatedAt)
        XCTAssertTrue(CloudDirtySet.contains(entryID))

        let payload = CloudSyncService.shared.ledgerUpsertPayload(for: entry, userId: UUID().uuidString)
        XCTAssertEqual(payload["is_reconciled"] as? Bool, true)
        XCTAssertEqual(payload["pending"] as? Bool, false)
        let json = try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: payload), encoding: .utf8))
        XCTAssertTrue(json.contains("\"is_reconciled\":true"))
        XCTAssertTrue(json.contains("\"pending\":false"))

        var remote = remoteLedgerRow(id: entryID, accountID: try XCTUnwrap(account.id), title: "Grocery", updatedAt: "2020-01-01T00:00:00Z")
        remote["is_reconciled"] = false
        remote["pending"] = true
        try CloudSyncService.shared.applyRemoteRow(remote, entityName: "LedgerEntry", context: context)
        XCTAssertTrue(entry.isReconciledFlag)
        XCTAssertFalse(entry.pendingFlag)
        XCTAssertTrue(CloudDirtySet.contains(entryID))

        remote["title"] = "Cleared on the server"
        remote["is_reconciled"] = false
        remote["pending"] = true
        remote["updated_at"] = "2099-01-01T00:00:00Z"
        try CloudSyncService.shared.applyRemoteRow(remote, entityName: "LedgerEntry", context: context)
        XCTAssertEqual(entry.title, "Cleared on the server")
        XCTAssertFalse(entry.isReconciledFlag)
        XCTAssertTrue(entry.pendingFlag)
        XCTAssertFalse(CloudDirtySet.contains(entryID))
    }

    func testPaidToggleSticksUntilANewerServerEdit() throws {
        let bills = BillViewModel(context: context)
        let bill = try XCTUnwrap(bills.addBill(name: "Phone", amount: 40, dueDate: Date(), recurrenceType: "none"))
        let billID = try XCTUnwrap(bill.id)
        defer { CloudDirtySet.clear(billID) }

        bills.togglePaidStatus(for: bill)
        XCTAssertTrue(bill.isPaid)
        XCTAssertNotNil(bill.paidDate)
        XCTAssertTrue(CloudDirtySet.contains(billID))

        let payload = CloudSyncService.shared.billUpsertPayload(for: bill, userId: UUID().uuidString)
        XCTAssertEqual(payload["is_paid"] as? Bool, true)
        XCTAssertNotNil(payload["paid_date"] as? String)
        let json = try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: payload), encoding: .utf8))
        XCTAssertTrue(json.contains("\"is_paid\":true"))
        XCTAssertTrue(json.contains("\"paid_date\":"))

        var remote: [String: Any] = [
            "id": billID.uuidString,
            "name": "Phone",
            "amount": "40",
            "is_paid": false,
            "paid_date": NSNull(),
            "updated_at": "2020-01-01T00:00:00Z"
        ]
        try CloudSyncService.shared.applyRemoteRow(remote, entityName: "Bill", context: context)
        XCTAssertTrue(bill.isPaid)
        XCTAssertTrue(CloudDirtySet.contains(billID))

        remote["updated_at"] = "2099-01-01T00:00:00Z"
        try CloudSyncService.shared.applyRemoteRow(remote, entityName: "Bill", context: context)
        XCTAssertFalse(bill.isPaid)
        XCTAssertFalse(CloudDirtySet.contains(billID))
    }

    func testDeletedBillAndLedgerEntryAreNotRestoredByPull() throws {
        let bills = BillViewModel(context: context)
        let bill = try XCTUnwrap(bills.addBill(name: "Affirm.com", amount: 27, dueDate: Date(), recurrenceType: "none"))
        let billID = try XCTUnwrap(bill.id)
        let viewModel = AccountViewModel(context: context)
        bills.attachAccountViewModel(viewModel)
        let account = viewModel.addAccount(name: "Checking", type: "checking", startingBalance: 80)
        let entry = try XCTUnwrap(viewModel.recordLedgerEntry(for: bill, amount: 27, date: Date(), isCredit: false, title: "Affirm.com"))
        let entryID = try XCTUnwrap(entry.id)
        defer {
            CloudDeletionQueue.clear(billID.uuidString)
            CloudDeletionQueue.clear(entryID.uuidString)
        }

        bills.deleteBill(bill)

        let billTombstone = CloudDeletionQueue.pending.first { $0["entity"] == "bill" && $0["id"]?.lowercased() == billID.uuidString.lowercased() }
        let entryTombstone = CloudDeletionQueue.pending.first { $0["entity"] == "ledger_entry" && $0["id"]?.lowercased() == entryID.uuidString.lowercased() }
        XCTAssertNotNil(billTombstone?["deleted_at"])
        XCTAssertNil(entryTombstone)
        XCTAssertFalse(CloudSyncPush.shouldUpload(id: billID, isDirty: false, updatedAt: Date(), createdAt: Date(), since: nil))


        try CloudSyncService.shared.applyRemoteRow(
            [
                "id": billID.uuidString,
                "name": "Affirm.com",
                "amount": "27",
                "is_paid": false,
                "updated_at": "2020-01-01T00:00:00Z"
            ],
            entityName: "Bill",
            context: context
        )
        try CloudSyncService.shared.applyRemoteRow(
            remoteLedgerRow(id: entryID, accountID: try XCTUnwrap(account.id), title: "Affirm.com", updatedAt: "2020-01-01T00:00:00Z"),
            entityName: "LedgerEntry",
            context: context
        )

        let restoredBills = try context.fetch(NSFetchRequest<Bill>(entityName: "Bill")).filter { $0.id == billID }
        let restoredEntries = try context.fetch(NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")).filter { $0.id == entryID }
        XCTAssertTrue(restoredBills.isEmpty)
        XCTAssertEqual(restoredEntries.count, 1)
        XCTAssertNil(restoredEntries.first?.bill)
    }

    func testDeletingAnAccountQueuesCascadedLedgerTombstones() throws {
        let viewModel = AccountViewModel(context: context)
        let account = viewModel.addAccount(name: "Old Checking", type: "checking", startingBalance: 40)
        let accountID = try XCTUnwrap(account.id)
        let entry = viewModel.addManualEntry(
            to: account,
            title: "Coffee",
            btcAmount: nil,
            usdAmount: 4,
            btcPriceAtTransaction: nil,
            date: Date(),
            notes: nil,
            isReconciled: true
        )
        let entryID = try XCTUnwrap(entry.id)
        defer {
            CloudDeletionQueue.clear(accountID.uuidString)
            CloudDeletionQueue.clear(entryID.uuidString)
        }

        viewModel.deleteAccount(account)

        XCTAssertTrue(CloudDeletionQueue.contains(accountID))
        XCTAssertTrue(CloudDeletionQueue.contains(entryID))
        XCTAssertEqual(
            CloudDeletionQueue.pending.first { $0["id"]?.lowercased() == entryID.uuidString.lowercased() }?["entity"],
            "ledger_entry"
        )
        XCTAssertEqual(try context.count(for: NSFetchRequest<Account>(entityName: "Account")), 0)
        XCTAssertEqual(try context.count(for: NSFetchRequest<LedgerEntry>(entityName: "LedgerEntry")), 0)
    }

    func testRealEstateAndMortgageTypesSyncBothWays() throws {
        let viewModel = AccountViewModel(context: context)
        let home = viewModel.addAccount(name: "Home", type: "real estate", startingBalance: 400_000)
        let loan = viewModel.addAccount(name: "Home Loan", type: "mortgage", startingBalance: -250_000)
        let userId = UUID().uuidString

        XCTAssertEqual(CloudSyncService.shared.accountUpsertPayload(for: home, userId: userId)["type"] as? String, "real estate")
        XCTAssertEqual(CloudSyncService.shared.accountUpsertPayload(for: loan, userId: userId)["type"] as? String, "mortgage")

        let remoteHomeID = UUID()
        let remoteLoanID = UUID()
        try CloudSyncService.shared.applyRemoteRow(
            [
                "id": remoteHomeID.uuidString,
                "name": "Cabin",
                "type": "real estate",
                "starting_balance": "180000.00",
                "currency": "USD",
                "created_at": "2026-12-01T00:00:00Z",
                "updated_at": "2026-12-20T00:00:00Z"
            ],
            entityName: "Account",
            context: context
        )
        try CloudSyncService.shared.applyRemoteRow(
            [
                "id": remoteLoanID.uuidString,
                "name": "Cabin Mortgage",
                "type": "mortgage",
                "starting_balance": "-120000.00",
                "currency": "USD",
                "created_at": "2026-12-01T00:00:00Z",
                "updated_at": "2026-12-20T00:00:00Z"
            ],
            entityName: "Account",
            context: context
        )

        let accounts = try context.fetch(NSFetchRequest<Account>(entityName: "Account"))
        XCTAssertEqual(accounts.first { $0.id == remoteHomeID }?.type, "real estate")
        XCTAssertEqual(accounts.first { $0.id == remoteLoanID }?.type, "mortgage")
    }
}

@MainActor
final class CloudDeletionPushTests: XCTestCase {
    func testSuccessfulDeleteRemovesTheLiveRowBeforePublishingTheTombstone() async {
        let remote = FakeCloudDeletionRemote()
        let id = UUID().uuidString
        let outcome = await CloudDeletionPush.push(
            pending: [row(entity: "ledger_entry", id: id)],
            userId: "user-1",
            remote: remote
        )

        XCTAssertEqual(outcome.clearedIDs, [id])
        XCTAssertTrue(outcome.failures.isEmpty)
        XCTAssertEqual(remote.calls, [
            "deleteLiveRow:ledger_entry:\(id)",
            "upsertTombstone:ledger_entry:\(id)"
        ])
        XCTAssertFalse(remote.calls.contains { $0.hasPrefix("revokeTombstone") })
    }

    func testFailedLiveDeleteDoesNotPublishATombstoneAndRevokesALeftoverOne() async {
        let remote = FakeCloudDeletionRemote()
        let id = UUID().uuidString
        remote.failDeleteIDs.insert(id)

        let outcome = await CloudDeletionPush.push(
            pending: [row(entity: "account", id: id)],
            userId: "user-1",
            remote: remote
        )

        XCTAssertTrue(outcome.clearedIDs.isEmpty)
        XCTAssertEqual(outcome.failures.count, 1)
        XCTAssertTrue(outcome.failures[0].contains(id))
        XCTAssertEqual(remote.calls, [
            "deleteLedgerEntries:\(id)",
            "detachAccountReferences:\(id)",
            "deleteLiveRow:account:\(id)",
            "revokeTombstone:account:\(id)"
        ])
        XCTAssertFalse(remote.publishedTombstones.contains(id))
    }

    func testRetryAfterAFailedDeleteStillDoesNotPublishUntilTheLiveRowIsGone() async {
        let remote = FakeCloudDeletionRemote()
        let id = UUID().uuidString
        remote.failDeleteIDs.insert(id)
        let pending = [row(entity: "bill", id: id)]

        let first = await CloudDeletionPush.push(pending: pending, userId: "user-1", remote: remote)
        XCTAssertTrue(first.clearedIDs.isEmpty)
        XCTAssertFalse(remote.publishedTombstones.contains(id))

        remote.failDeleteIDs.remove(id)
        remote.calls.removeAll()
        let second = await CloudDeletionPush.push(pending: pending, userId: "user-1", remote: remote)

        XCTAssertEqual(second.clearedIDs, [id])
        XCTAssertEqual(remote.calls, [
            "detachBillReferences:\(id)",
            "deleteLiveRow:bill:\(id)",
            "upsertTombstone:bill:\(id)"
        ])
        XCTAssertTrue(remote.publishedTombstones.contains(id))
    }

    func testOneFailedDeletionDoesNotStopLaterDeletesOrBlockPull() async {
        XCTAssertFalse(CloudDeletionPush.deletionFailureBlocksPull)

        let remote = FakeCloudDeletionRemote()
        let failed = UUID().uuidString
        let kept = UUID().uuidString
        remote.failDeleteIDs.insert(failed)

        let outcome = await CloudDeletionPush.push(
            pending: [
                row(entity: "account", id: failed),
                row(entity: "ledger_entry", id: kept)
            ],
            userId: "user-1",
            remote: remote
        )

        XCTAssertEqual(outcome.clearedIDs, [kept])
        XCTAssertEqual(outcome.failures.count, 1)
        XCTAssertTrue(remote.publishedTombstones.contains(kept))
        XCTAssertFalse(remote.publishedTombstones.contains(failed))
        XCTAssertEqual(remote.calls.first, "deleteLiveRow:ledger_entry:\(kept)")
    }

    func testAccountDeleteDetachesChildrenBeforeRemovingTheAccount() async {
        let remote = FakeCloudDeletionRemote()
        let accountID = UUID().uuidString
        let entryID = UUID().uuidString

        let outcome = await CloudDeletionPush.push(
            pending: [
                row(entity: "account", id: accountID),
                row(entity: "ledger_entry", id: entryID)
            ],
            userId: "user-1",
            remote: remote
        )

        XCTAssertEqual(Set(outcome.clearedIDs), Set([accountID, entryID]))
        XCTAssertEqual(remote.calls, [
            "deleteLiveRow:ledger_entry:\(entryID)",
            "upsertTombstone:ledger_entry:\(entryID)",
            "deleteLedgerEntries:\(accountID)",
            "detachAccountReferences:\(accountID)",
            "deleteLiveRow:account:\(accountID)",
            "upsertTombstone:account:\(accountID)"
        ])
    }

    func testTombstonePublishFailureKeepsTheQueueEntryAfterTheLiveRowIsGone() async {
        let remote = FakeCloudDeletionRemote()
        let id = UUID().uuidString
        remote.failTombstoneIDs.insert(id)

        let outcome = await CloudDeletionPush.push(
            pending: [row(entity: "paycheck", id: id)],
            userId: "user-1",
            remote: remote
        )

        XCTAssertTrue(outcome.clearedIDs.isEmpty)
        XCTAssertEqual(outcome.failures.count, 1)
        XCTAssertEqual(remote.calls, [
            "deleteLiveRow:paycheck:\(id)",
            "upsertTombstone:paycheck:\(id)"
        ])
        XCTAssertFalse(remote.calls.contains { $0.hasPrefix("revokeTombstone") })
    }

    func testDeletionPathsTargetTheLiveRowAndTheTombstoneSeparately() {
        let id = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        XCTAssertEqual(CloudDeletionPush.liveDeletePath(entity: "account", id: id), "accounts?id=eq.\(id)")
        XCTAssertEqual(CloudDeletionPush.tombstoneUpsertPath(), "deletions?on_conflict=user_id,entity,id")
        XCTAssertEqual(
            CloudDeletionPush.tombstoneRevokePath(entity: "account", id: id),
            "deletions?id=eq.\(id)&entity=eq.account"
        )
        XCTAssertEqual(
            CloudDeletionPush.detachAccountPath(table: "bills", accountID: id),
            "bills?account_id=eq.\(id)"
        )
        XCTAssertEqual(
            CloudDeletionPush.ledgerEntriesForAccountPath(accountID: id),
            "ledger_entries?account_id=eq.\(id)"
        )
        XCTAssertEqual(CloudDeletionPush.detachBillPath(billID: id), "ledger_entries?bill_id=eq.\(id)")
    }

    private func row(entity: String, id: String) -> [String: String] {
        [
            "entity": entity,
            "id": id,
            "deleted_at": "2026-12-25T16:32:47.000Z"
        ]
    }
}

@MainActor
private final class FakeCloudDeletionRemote: CloudDeletionRemote {
    var calls: [String] = []
    var failDeleteIDs: Set<String> = []
    var failTombstoneIDs: Set<String> = []
    var publishedTombstones: Set<String> = []

    func detachAccountReferences(accountID: String, updatedAt: String) async throws {
        calls.append("detachAccountReferences:\(accountID)")
    }

    func deleteLedgerEntries(accountID: String) async throws {
        calls.append("deleteLedgerEntries:\(accountID)")
    }

    func detachBillReferences(billID: String, updatedAt: String) async throws {
        calls.append("detachBillReferences:\(billID)")
    }

    func deleteLiveRow(entity: String, id: String) async throws {
        calls.append("deleteLiveRow:\(entity):\(id)")
        if failDeleteIDs.contains(id) {
            throw CloudSyncError.server("null value in column \"user_id\" of relation \"bills\" violates not-null constraint")
        }
    }

    func upsertTombstone(entity: String, id: String, userId: String, deletedAt: String) async throws {
        calls.append("upsertTombstone:\(entity):\(id)")
        if failTombstoneIDs.contains(id) {
            throw CloudSyncError.server("tombstone write failed")
        }
        publishedTombstones.insert(id)
    }

    func revokeTombstone(entity: String, id: String) async throws {
        calls.append("revokeTombstone:\(entity):\(id)")
        publishedTombstones.remove(id)
    }
}
