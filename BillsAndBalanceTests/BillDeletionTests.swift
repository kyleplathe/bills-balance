import XCTest
import CoreData
@testable import BillsAndBalance

@MainActor
final class BillDeletionTests: XCTestCase {
    private var persistence: PersistenceController!
    private var context: NSManagedObjectContext!
    private var vm: BillViewModel!
    private var savedDefaults: [String: Any] = [:]
    private let userID = "00000000-0000-0000-0000-000000000001"

    private var defaultKeys: [String] {
        var keys = [
            "cloud.pendingDeletions", "cloud.dirtyRowIDs", "cloud.deletionWatermark",
            "cloud.pushWatermark", "cloud.permanentBillDeletions.v1",
            "cloud.billSeriesDeletionWatermark", "cloud.didUpload", "cloud.lastSync",
            BillDeletionStore.legacyKey
        ]
        for table in ["accounts", "categories", "bills", "paychecks", "import_batches", "ledger_entries"] {
            keys.append("cloud.pullWatermark.\(table)")
        }
        return keys
    }

    override func setUp() async throws {
        savedDefaults = [:]
        for key in defaultKeys {
            if let value = UserDefaults.standard.object(forKey: key) {
                savedDefaults[key] = value
            }
            UserDefaults.standard.removeObject(forKey: key)
        }
        persistence = PersistenceController(inMemory: true)
        context = persistence.container.viewContext
        vm = BillViewModel(context: context)
    }

    override func tearDown() async throws {
        CloudSyncService.shared.transportForTesting = nil
        for key in defaultKeys {
            if let value = savedDefaults[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        vm = nil
        context = nil
        persistence = nil
    }

    private func date(_ month: Int, day: Int = 16) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: 12))!
    }

    @discardableResult
    private func makeBill(
        _ name: String = "Loan",
        month: Int = 1,
        series: UUID? = UUID(),
        paid: Bool = false,
        in target: NSManagedObjectContext? = nil,
        id: UUID = UUID()
    ) throws -> Bill {
        let ctx = target ?? context!
        let bill = Bill(context: ctx)
        bill.id = id
        bill.name = name
        bill.amount = NSDecimalNumber(string: "31.14")
        bill.dueDate = date(month)
        bill.recurrenceType = "monthly"
        bill.recurrenceInterval = 1
        bill.seriesId = series
        bill.isPaid = paid
        bill.paidDate = paid ? date(month) : nil
        bill.createdAt = Date()
        bill.updatedAt = Date()
        try ctx.save()
        return bill
    }

    private func bills(in target: NSManagedObjectContext? = nil) throws -> [Bill] {
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.sortDescriptors = [NSSortDescriptor(key: "dueDate", ascending: true)]
        return try (target ?? context!).fetch(request)
    }

    private func days(in target: NSManagedObjectContext? = nil) throws -> [String] {
        try bills(in: target).compactMap { BillDeletionStore.day($0.dueDate) }
    }

    private func waitForToggle() async throws {
        try await Task.sleep(nanoseconds: 600_000_000)
    }

    func testDeletingOneOccurrenceGeneratesOnlyTheFollowingOne() throws {
        let series = UUID()
        let first = try makeBill(month: 1, series: series)
        XCTAssertTrue(vm.deleteBillOccurrenceOnly(first))
        XCTAssertEqual(try days(), ["2027-02-16"])

        let second = try XCTUnwrap(bills().first)
        XCTAssertTrue(vm.deleteBillOccurrenceOnly(second))
        XCTAssertEqual(try days(), ["2027-03-16"])

        let markers = BillDeletionStore.markers(context)
        XCTAssertEqual(Set(markers.map(\.dueDay)), Set(["2027-01-16", "2027-02-16"]))
        XCTAssertTrue(markers.allSatisfy { $0.deletionType == .skipOccurrence && $0.seriesId == series })
    }

    func testPaymentSkipsPreviouslyDeletedOccurrences() throws {
        let series = UUID()
        let january = try makeBill(month: 1, series: series)
        _ = try makeBill(month: 2, series: series)
        let february = try XCTUnwrap(bills().last)
        XCTAssertTrue(vm.deleteBillOccurrenceOnly(february))
        // February was the latest unpaid occurrence, so March replaced it.
        XCTAssertEqual(try days(), ["2027-01-16", "2027-03-16"])

        vm.markPaidPreservingLedger(for: january)
        XCTAssertEqual(try days(), ["2027-01-16", "2027-03-16"])
    }

    func testDeletingThisAndFuturePreservesEarlierPaidHistory() throws {
        let series = UUID()
        let january = try makeBill(month: 1, series: series, paid: true)
        let february = try makeBill(month: 2, series: series)
        _ = try makeBill(month: 3, series: series)
        let entry = LedgerEntry(context: context)
        entry.id = UUID()
        entry.amount = NSDecimalNumber(string: "31.14")
        entry.bill = january
        try context.save()

        XCTAssertTrue(vm.deleteRecurringBillAndFuture(february))
        XCTAssertEqual(try days(), ["2027-01-16"])
        XCTAssertTrue(january.isPaid)
        XCTAssertEqual(january.recurrenceType, "none")
        XCTAssertEqual(entry.bill, january)
        XCTAssertEqual(entry.amount, NSDecimalNumber(string: "31.14"))

        let marker = try XCTUnwrap(BillDeletionStore.markers(context).first)
        XCTAssertEqual(marker.deletionType, .endSeries)
        XCTAssertEqual(marker.dueDay, "2027-02-16")
        XCTAssertEqual(vm.ensureUpcomingOccurrences(), 0)
    }

    func testRelaunchDoesNotRecreateDeletedBills() throws {
        let series = UUID()
        _ = try makeBill(month: 1, series: series, paid: true)
        let february = try makeBill(month: 2, series: series)
        XCTAssertTrue(vm.deleteRecurringBillAndFuture(february))

        let oneTime = try makeBill("One time", month: 4, series: nil)
        oneTime.recurrenceType = "none"
        oneTime.recurrenceInterval = 0
        try context.save()
        let oneTimeID = try XCTUnwrap(oneTime.id)
        XCTAssertTrue(vm.deleteBill(oneTime))
        XCTAssertTrue(BillDeletionStore.snapshot(context).isDeleted(oneTimeID))

        let relaunched = BillViewModel(context: context)
        relaunched.fetchBills(skipAutoPay: true)
        XCTAssertEqual(try days(), ["2027-01-16"])
    }

    func testFailedSaveRollsBackDeletionAndMarkers() throws {
        let bill = try makeBill()
        let id = try XCTUnwrap(bill.id)
        vm.saveDeletionContext = { _ in
            throw NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Save failed"])
        }

        XCTAssertFalse(vm.deleteBillOccurrenceOnly(bill))
        XCTAssertNotNil(vm.deletionError)
        XCTAssertEqual(try bills().compactMap(\.id), [id])
        XCTAssertTrue(BillDeletionStore.markers(context).isEmpty)
        XCTAssertFalse(BillDeletionStore.snapshot(context).isDeleted(id))
        XCTAssertFalse(CloudDeletionQueue.contains(id))
    }

    func testSuccessorFailureKeepsOriginalBill() throws {
        let bill = try makeBill()
        bill.amount = nil
        try context.save()

        XCTAssertFalse(vm.deleteBillOccurrenceOnly(bill))
        XCTAssertEqual(try bills().count, 1)
        XCTAssertTrue(BillDeletionStore.markers(context).isEmpty)
        XCTAssertNotNil(vm.deletionError)
    }

    func testLegacySeriesDeletionRemovesSelectedBillAndGroupsOrphans() throws {
        let earlier = try makeBill("Legacy", month: 1, series: nil, paid: true)
        let current = try makeBill("Legacy", month: 2, series: nil)
        let separate = try makeBill("Legacy", month: 3, series: UUID())
        let earlierID = try XCTUnwrap(earlier.id)

        XCTAssertTrue(vm.deleteRecurringBillAndFuture(current))
        let remaining = try bills()
        XCTAssertTrue(remaining.contains { $0 === earlier })
        XCTAssertTrue(remaining.contains { $0 === separate })
        XCTAssertEqual(remaining.count, 2)
        XCTAssertEqual(separate.recurrenceType, "monthly")

        let state = BillDeletionStore.snapshot(context)
        XCTAssertEqual(
            state.seriesBlock(billID: earlierID, seriesID: nil, day: "2027-02-16"),
            .ended
        )
        XCTAssertNil(state.seriesBlock(billID: separate.id, seriesID: separate.seriesId, day: "2027-03-16"))
    }

    func testUnmarkingAndRemarkingPaidCreatesNewIDOnlyWhileActive() async throws {
        let series = UUID()
        let january = try makeBill(month: 1, series: series)
        vm.togglePaidStatus(for: january)
        let firstNext = try XCTUnwrap(bills().first { !$0.isPaid })
        let firstNextID = try XCTUnwrap(firstNext.id)

        try await waitForToggle()
        vm.togglePaidStatus(for: january)
        XCTAssertEqual(try days(), ["2027-01-16"])
        XCTAssertTrue(BillDeletionStore.snapshot(context).isDeleted(firstNextID))
        XCTAssertTrue(BillDeletionStore.markers(context).isEmpty)

        try await waitForToggle()
        vm.togglePaidStatus(for: january)
        let regenerated = try XCTUnwrap(bills().first { !$0.isPaid })
        XCTAssertNotEqual(regenerated.id, firstNextID)
        XCTAssertEqual(BillDeletionStore.day(regenerated.dueDate), "2027-02-16")

        XCTAssertTrue(vm.deleteRecurringBillAndFuture(regenerated))
        vm.markPaidPreservingLedger(for: january)
        vm.fetchBills(skipAutoPay: true)
        XCTAssertEqual(try days(), ["2027-01-16"])
    }

    func testDuplicateCleanupTombstonesOnlyRemovedID() throws {
        let series = UUID()
        let first = try makeBill(month: 1, series: series)
        first.createdAt = Date(timeIntervalSince1970: 100)
        let duplicate = try makeBill(month: 1, series: series)
        let duplicateID = try XCTUnwrap(duplicate.id)
        let separate = try makeBill(month: 1, series: UUID())
        try context.save()

        vm.removeDuplicateBills()
        let remaining = Set(try bills().compactMap(\.id))
        XCTAssertEqual(remaining, Set([try XCTUnwrap(first.id), try XCTUnwrap(separate.id)]))
        XCTAssertTrue(BillDeletionStore.snapshot(context).isDeleted(duplicateID))
        XCTAssertTrue(BillDeletionStore.markers(context).isEmpty)
    }

    func testActiveAffirmAndCherryLoansContinueUntilEnded() throws {
        for name in ["Affirm - Delta Air", "Cherry - Linden Hills Dentistry"] {
            let series = UUID()
            var current = try makeBill(name, month: 1, series: series)
            for month in 1...3 {
                vm.markPaidPreservingLedger(for: current)
                vm.fetchBills(skipAutoPay: true)
                let unpaid = try bills().filter { $0.seriesId == series && !$0.isPaid }
                XCTAssertEqual(unpaid.count, 1)
                current = try XCTUnwrap(unpaid.first)
                XCTAssertEqual(BillDeletionStore.day(current.dueDate), BillDeletionStore.day(date(month + 1)))
            }
            XCTAssertTrue(vm.deleteRecurringBillAndFuture(current))
            vm.fetchBills(skipAutoPay: true)
            XCTAssertFalse(try bills().contains { $0.seriesId == series && !$0.isPaid })
            XCTAssertEqual(try bills().filter { $0.seriesId == series && $0.isPaid }.count, 3)
        }
    }

    func testRemoteDeletionWinsOverDirtyNewerLocalBill() throws {
        let bill = try makeBill()
        let id = try XCTUnwrap(bill.id)
        bill.updatedAt = Date().addingTimeInterval(3600)
        CloudDirtySet.mark(id)
        try context.save()

        try CloudSyncService.shared.applyRemoteDeletionForTesting(
            entity: "bill", id: id, deletedAt: Date(), context: context
        )
        XCTAssertTrue(try bills().isEmpty)
        XCTAssertFalse(CloudDirtySet.contains(id))

        let stale = billRow(id: id, series: UUID(), month: 1)
        try CloudSyncService.shared.applyRemoteRow(stale, entityName: "Bill", context: context)
        XCTAssertTrue(try bills().isEmpty)
    }

    func testOfflineDeletionUploadsMarkersBeforeBills() async throws {
        let server = FakeBillServer()
        CloudSyncService.shared.transportForTesting = server.handle
        let series = UUID()
        let january = try makeBill(month: 1, series: series)
        server.tables["bills"] = [CloudSyncService.shared.billUpsertPayload(for: january, userId: userID)]

        XCTAssertTrue(vm.deleteBillOccurrenceOnly(january))
        server.offline = true
        do {
            try await CloudSyncService.shared.runSyncForTesting(context: context)
            XCTFail("Expected offline sync to fail")
        } catch {}
        XCTAssertEqual(BillDeletionStore.pendingMarkers(context).count, 1)
        XCTAssertEqual(BillDeletionStore.pendingBillDeletions(context).count, 1)

        server.offline = false
        server.calls = []
        try await CloudSyncService.shared.runSyncForTesting(context: context)

        let markerUpload = try XCTUnwrap(server.calls.firstIndex(of: "POST bill_series_deletions"))
        let billUpload = try XCTUnwrap(server.calls.firstIndex(of: "POST bills"))
        XCTAssertLessThan(markerUpload, billUpload)
        XCTAssertEqual(server.calls.first, "GET deletions")
        XCTAssertTrue(BillDeletionStore.pendingMarkers(context).isEmpty)
        XCTAssertTrue(BillDeletionStore.pendingBillDeletions(context).isEmpty)
        XCTAssertEqual((server.tables["bills"] ?? []).compactMap { $0["due_day"] as? String }, ["2027-02-16"])
    }

    func testSecondDeviceCannotRestoreDeletedIDWithNewerTimestamp() async throws {
        for fullUpload in [false, true] {
            let device = PersistenceController(inMemory: true)
            let ctx = device.container.viewContext
            let server = FakeBillServer()
            CloudSyncService.shared.transportForTesting = server.handle
            let bill = try makeBill(in: ctx)
            let id = try XCTUnwrap(bill.id)
            bill.updatedAt = Date().addingTimeInterval(7200)
            CloudDirtySet.mark(id)
            try ctx.save()
            server.tables["deletions"] = [[
                "id": id.uuidString.lowercased(),
                "entity": "bill",
                "deleted_at": CloudSyncDates.format(Date().addingTimeInterval(-86400))
            ]]
            UserDefaults.standard.set(Date(), forKey: "cloud.deletionWatermark")
            UserDefaults.standard.removeObject(forKey: "cloud.permanentBillDeletions.v1")

            try await CloudSyncService.shared.runSyncForTesting(context: ctx, fullUpload: fullUpload)

            XCTAssertTrue(try bills(in: ctx).isEmpty)
            XCTAssertTrue((server.tables["bills"] ?? []).isEmpty)
            XCTAssertFalse(CloudDirtySet.contains(id))
        }
    }

    func testServerRejectionRemovesNewIDAndRetriesRemainingBills() async throws {
        for fullUpload in [false, true] {
            let device = PersistenceController(inMemory: true)
            let ctx = device.container.viewContext
            let server = FakeBillServer()
            CloudSyncService.shared.transportForTesting = server.handle
            let series = UUID()
            let blocked = try makeBill("Blocked", month: 2, series: series, in: ctx)
            let allowed = try makeBill("Allowed", month: 2, series: UUID(), in: ctx)
            let allowedID = try XCTUnwrap(allowed.id)
            _ = blocked

            // The marker arrives after this device pulled deletions.
            server.beforeBillUpload = {
                server.tables["bill_series_deletions"] = [[
                    "id": UUID().uuidString.lowercased(),
                    "user_id": self.userID,
                    "series_id": series.uuidString.lowercased(),
                    "bill_id": NSNull(),
                    "due_day": "2027-02-16",
                    "name": "Blocked",
                    "amount": 31.14,
                    "deletion_type": "end_series",
                    "deleted_at": CloudSyncDates.format(Date())
                ]]
            }

            try await CloudSyncService.shared.runSyncForTesting(context: ctx, fullUpload: fullUpload)

            XCTAssertEqual(try bills(in: ctx).compactMap(\.id), [allowedID])
            let uploaded = (server.tables["bills"] ?? []).compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) }
            XCTAssertEqual(uploaded, [allowedID])
        }
    }

    func testFullUploadFiltersKnownSkippedOccurrence() async throws {
        let server = FakeBillServer()
        CloudSyncService.shared.transportForTesting = server.handle
        let series = UUID()
        _ = try makeBill("Skipped", month: 1, series: series)
        let separate = try makeBill("Skipped", month: 2, series: UUID())
        let separateID = try XCTUnwrap(separate.id)
        let marker = BillSeriesDeletion(
            seriesId: series, billId: nil, dueDay: "2027-01-16",
            deletionType: .skipOccurrence
        )
        server.tables["bill_series_deletions"] = [marker.payload(userId: userID)]

        try await CloudSyncService.shared.runSyncForTesting(context: context, fullUpload: true)

        XCTAssertEqual(try bills().compactMap(\.id), [separateID])
        XCTAssertEqual(
            (server.tables["bills"] ?? []).compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) },
            [separateID]
        )
    }

    func testBackupRestoreHonorsCurrentAndImportedMarkers() throws {
        let series = UUID()
        _ = try makeBill(month: 1, series: series, paid: true)
        let february = try makeBill(month: 2, series: series)
        let oldBackup = AccountExportService.makePayload(accounts: [], bills: try bills(), context: context)

        XCTAssertTrue(vm.deleteRecurringBillAndFuture(february))
        _ = try AccountExportService.importPayload(oldBackup, context: context)
        XCTAssertEqual(try days(), ["2027-01-16"])

        let newBackup = AccountExportService.makePayload(accounts: [], bills: try bills(), context: context)
        let decoded = try AccountExportService.decodePayload(from: AccountExportService.jsonData(from: newBackup))
        XCTAssertEqual(decoded.billSeriesDeletions?.count, 1)
        XCTAssertEqual(decoded.deletedBills?.count, 1)

        let other = PersistenceController(inMemory: true)
        let otherContext = other.container.viewContext
        _ = try AccountExportService.importPayload(decoded, context: otherContext)
        _ = try AccountExportService.importPayload(oldBackup, context: otherContext)
        let otherVM = BillViewModel(context: otherContext)
        otherVM.fetchBills(skipAutoPay: true)
        XCTAssertEqual(try days(in: otherContext), ["2027-01-16"])
        XCTAssertEqual(try bills(in: otherContext).first?.recurrenceType, "none")
    }

    func testLegacyEndedSeriesMigratesAndUploads() async throws {
        let series = UUID()
        let earlier = try makeBill(month: 1, series: series, paid: true)
        earlier.recurrenceType = "none"
        earlier.recurrenceInterval = 0
        try context.save()
        UserDefaults.standard.set([series.uuidString.lowercased()], forKey: BillDeletionStore.legacyKey)

        let server = FakeBillServer()
        CloudSyncService.shared.transportForTesting = server.handle
        try await CloudSyncService.shared.runSyncForTesting(context: context)

        XCTAssertNil(UserDefaults.standard.stringArray(forKey: BillDeletionStore.legacyKey))
        let uploaded = try XCTUnwrap(server.tables["bill_series_deletions"]?.first)
        XCTAssertEqual(uploaded["deletion_type"] as? String, "end_series")
        XCTAssertEqual(uploaded["series_id"] as? String, series.uuidString.lowercased())
    }

    func testServerErrorCodesAreMapped() throws {
        let id = UUID()
        for (code, expected) in [
            ("BD001", BillBlockReason.deleted),
            ("BD002", BillBlockReason.skipped),
            ("BD003", BillBlockReason.ended)
        ] {
            let data = try JSONSerialization.data(withJSONObject: [
                "code": code, "message": "rejected", "details": id.uuidString
            ])
            XCTAssertEqual(BillUploadRejection.parse(data), BillUploadRejection(reason: expected, billID: id))
        }
    }

    private func billRow(id: UUID, series: UUID, month: Int) -> [String: Any] {
        [
            "id": id.uuidString,
            "name": "Loan",
            "amount": "31.14",
            "due_date": CloudSyncDates.format(date(month)),
            "due_day": BillDeletionStore.day(date(month))!,
            "is_paid": false,
            "recurrence_type": "monthly",
            "recurrence_interval": 1,
            "series_id": series.uuidString,
            "created_at": CloudSyncDates.format(Date()),
            "updated_at": CloudSyncDates.format(Date().addingTimeInterval(10000))
        ]
    }
}

@MainActor
private final class FakeBillServer {
    var tables: [String: [[String: Any]]] = [:]
    var calls: [String] = []
    var offline = false
    var beforeBillUpload: (() -> Void)?

    private func normalized(_ value: Any?) -> String {
        (value as? String ?? "").lowercased()
    }

    func handle(_ path: String, _ method: String, _ body: Any?) throws -> (Int, Data) {
        if offline { throw URLError(.notConnectedToInternet) }
        let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
        let table = parts[0]
        let query = parts.count > 1 ? parts[1] : ""
        calls.append("\(method) \(table)")
        let empty = try JSONSerialization.data(withJSONObject: [[String: Any]]())

        func queryID() -> String? {
            for item in query.split(separator: "&") where item.hasPrefix("id=eq.") {
                return String(item.dropFirst("id=eq.".count)).lowercased()
            }
            return nil
        }

        if method == "GET" {
            var rows = tables[table] ?? []
            if let id = queryID() {
                rows = rows.filter { normalized($0["id"]) == id }
            }
            if table == "deletions" {
                for item in query.split(separator: "&") where item.hasPrefix("deleted_at=gte.") {
                    let raw = String(item.dropFirst("deleted_at=gte.".count))
                    if let since = CloudSyncDates.parse(raw.removingPercentEncoding ?? raw) {
                        rows = rows.filter {
                            (CloudSyncDates.parse($0["deleted_at"]) ?? .distantPast) >= since
                        }
                    }
                }
            }
            return (200, try JSONSerialization.data(withJSONObject: rows))
        }

        if method == "DELETE" {
            if let id = queryID() {
                let removed = (tables[table] ?? []).filter { normalized($0["id"]) == id }
                tables[table] = (tables[table] ?? []).filter { normalized($0["id"]) != id }
                if table == "bills" {
                    for row in removed {
                        tables["deletions", default: []].append([
                            "id": row["id"] ?? id,
                            "entity": "bill",
                            "deleted_at": CloudSyncDates.format(Date())
                        ])
                    }
                }
            }
            return (204, Data())
        }

        let incoming: [[String: Any]]
        if let array = body as? [[String: Any]] {
            incoming = array
        } else if let one = body as? [String: Any] {
            incoming = [one]
        } else {
            incoming = []
        }

        if table == "bills" && method == "POST" {
            if let hook = beforeBillUpload {
                beforeBillUpload = nil
                hook()
            }
            for row in incoming {
                let id = normalized(row["id"])
                var rejection: (String, String)?
                if (tables["deletions"] ?? []).contains(where: {
                    normalized($0["id"]) == id && ($0["entity"] as? String) == "bill"
                }) {
                    rejection = ("BD001", "bill_deleted")
                }
                for marker in tables["bill_series_deletions"] ?? [] {
                    guard !normalized(row["series_id"]).isEmpty,
                          normalized(row["series_id"]) == normalized(marker["series_id"]) else { continue }
                    let day = row["due_day"] as? String ?? ""
                    let cutoff = marker["due_day"] as? String ?? ""
                    if marker["deletion_type"] as? String == "skip_occurrence", day == cutoff {
                        rejection = ("BD002", "bill_occurrence_skipped")
                    }
                    if marker["deletion_type"] as? String == "end_series", day >= cutoff {
                        rejection = ("BD003", "bill_series_ended")
                    }
                }
                if let rejection {
                    let data = try JSONSerialization.data(withJSONObject: [
                        "code": rejection.0, "message": rejection.1, "details": id
                    ])
                    return (400, data)
                }
            }
        }

        for row in incoming {
            var rows = tables[table] ?? []
            let index = rows.firstIndex {
                normalized($0["id"]) == normalized(row["id"]) &&
                (table != "deletions" || ($0["entity"] as? String) == (row["entity"] as? String))
            }
            if let index {
                if table != "bill_series_deletions" { rows[index] = row }
            } else {
                rows.append(row)
            }
            tables[table] = rows
        }
        return (201, empty)
    }
}
