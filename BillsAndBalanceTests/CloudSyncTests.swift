import XCTest
import CoreData
@testable import BillsAndBalance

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
            isWorking: true, isSignedIn: true, didUpload: true, lastStarted: nil, now: now
        ))
        XCTAssertFalse(CloudSyncScheduling.shouldRunAutomatic(
            isWorking: false, isSignedIn: false, didUpload: true, lastStarted: nil, now: now
        ))
        XCTAssertFalse(CloudSyncScheduling.shouldRunAutomatic(
            isWorking: false, isSignedIn: true, didUpload: false, lastStarted: nil, now: now
        ))
        XCTAssertFalse(CloudSyncScheduling.shouldRunAutomatic(
            isWorking: false, isSignedIn: true, didUpload: true, lastStarted: now.addingTimeInterval(-5), now: now
        ))
        XCTAssertTrue(CloudSyncScheduling.shouldRunAutomatic(
            isWorking: false, isSignedIn: true, didUpload: true, lastStarted: now.addingTimeInterval(-31), now: now
        ))
        XCTAssertFalse(CloudSyncScheduling.shouldScheduleSaveSync(
            applyingRemoteChanges: true, isSignedIn: true, didUpload: true
        ))
        XCTAssertTrue(CloudSyncScheduling.shouldScheduleSaveSync(
            applyingRemoteChanges: false, isSignedIn: true, didUpload: true
        ))
        XCTAssertFalse(CloudSyncScheduling.shouldScheduleSaveSync(
            applyingRemoteChanges: false, isSignedIn: false, didUpload: true
        ))
    }

    func testPlusInTimestampsIsEncoded() {
        XCTAssertEqual(CloudSyncQuery.encodeQueryValue("2026-12-13T00:31:27.896532+00:00"), "2026-12-13T00:31:27.896532%2B00:00")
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
}
