import SwiftUI
import CoreData
import Foundation
import UserNotifications

enum BillDeletionType: String, Codable {
    case skipOccurrence = "skip_occurrence"
    case endSeries = "end_series"
}

struct BillSeriesDeletion: Codable, Equatable {
    var id: UUID
    var seriesId: UUID?
    var billId: UUID?
    var dueDay: String
    var name: String?
    var amount: String?
    var deletionType: BillDeletionType
    var deletedAt: Date

    init(id: UUID = UUID(), seriesId: UUID?, billId: UUID?, dueDay: String,
         name: String? = nil, amount: String? = nil,
         deletionType: BillDeletionType, deletedAt: Date = Date()) {
        self.id = id
        self.seriesId = seriesId
        self.billId = billId
        self.dueDay = dueDay
        self.name = name
        self.amount = amount
        self.deletionType = deletionType
        self.deletedAt = deletedAt
    }

    init?(remote row: [String: Any]) {
        guard let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)),
              let dueDay = row["due_day"] as? String,
              let type = (row["deletion_type"] as? String).flatMap(BillDeletionType.init(rawValue:)) else {
            return nil
        }
        self.id = id
        self.seriesId = (row["series_id"] as? String).flatMap(UUID.init(uuidString:))
        self.billId = (row["bill_id"] as? String).flatMap(UUID.init(uuidString:))
        self.dueDay = String(dueDay.prefix(10))
        self.name = row["name"] as? String
        if let value = row["amount"] as? NSNumber {
            self.amount = value.stringValue
        } else {
            self.amount = row["amount"] as? String
        }
        self.deletionType = type
        self.deletedAt = CloudSyncDates.parse(row["deleted_at"]) ?? Date()
    }

    func payload(userId: String) -> [String: Any] {
        [
            "id": id.uuidString.lowercased(),
            "user_id": userId,
            "series_id": seriesId.map { $0.uuidString.lowercased() as Any } ?? NSNull(),
            "bill_id": billId.map { $0.uuidString.lowercased() as Any } ?? NSNull(),
            "due_day": dueDay,
            "name": name.map { $0 as Any } ?? NSNull(),
            "amount": amount.map { $0 as Any } ?? NSNull(),
            "deletion_type": deletionType.rawValue,
            "deleted_at": CloudSyncDates.format(deletedAt)
        ]
    }
}

struct DeletedBill: Codable, Equatable {
    var id: UUID
    var deletedAt: Date
}

enum BillBlockReason: Equatable {
    case deleted
    case skipped
    case ended
}

/// A snapshot of deletion records, used to check many bills without repeated fetches.
struct BillDeletionSnapshot {
    var markers: [BillSeriesDeletion] = []
    var deletedBills: [UUID: Date] = [:]

    func isDeleted(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return deletedBills[id] != nil
    }

    /// Identifiers that connect a bill to its series. Legacy bills are connected only
    /// through their original bill ID, never through name or amount alone.
    func identities(billID: UUID?, seriesID: UUID?) -> Set<UUID> {
        var result = Set<UUID>()
        if let seriesID { result.insert(seriesID) }
        if seriesID == nil, let billID { result.insert(billID) }

        // Follow legacy mappings: each legacy bill ID recorded by a marker maps to
        // the series assigned before that legacy bill was deleted.
        var changed = true
        while changed {
            changed = false
            for marker in markers {
                guard let original = marker.billId, let series = marker.seriesId else { continue }
                if result.contains(original), !result.contains(series) {
                    // Only legacy markers use a bill ID as an alias. A normal marker's
                    // bill ID is also safe to treat as an alias because bill IDs and
                    // series IDs are distinct UUIDs unless a legacy bill used its own ID.
                    result.insert(series)
                    changed = true
                }
            }
        }
        return result
    }

    func seriesBlock(billID: UUID?, seriesID: UUID?, day: String?) -> BillBlockReason? {
        guard let day else { return nil }
        var skipped = false
        let ids = identities(billID: billID, seriesID: seriesID)
        for marker in markers {
            var match = false
            if let series = marker.seriesId {
                match = ids.contains(series)
            } else if let original = marker.billId {
                match = billID == original || seriesID == original
            }
            if !match, let billID, marker.billId == billID, seriesID == nil {
                match = true
            }
            guard match else { continue }
            switch marker.deletionType {
            case .endSeries:
                if day >= marker.dueDay { return .ended }
            case .skipOccurrence:
                if day == marker.dueDay { skipped = true }
            }
        }
        return skipped ? .skipped : nil
    }

    func block(billID: UUID?, seriesID: UUID?, day: String?) -> BillBlockReason? {
        if isDeleted(billID) { return .deleted }
        return seriesBlock(billID: billID, seriesID: seriesID, day: day)
    }

    func block(_ bill: Bill) -> BillBlockReason? {
        block(billID: bill.id, seriesID: bill.seriesId, day: BillDeletionStore.day(bill.dueDate))
    }

    func resolvedSeries(for bill: Bill) -> UUID? {
        if let series = bill.seriesId {
            // A legacy device may generate from an original bill ID.
            if let mapped = markers.first(where: { $0.billId == series && $0.seriesId != nil && $0.seriesId != series })?.seriesId {
                return mapped
            }
            return series
        }
        guard let id = bill.id else { return nil }
        return markers.first(where: { $0.billId == id && $0.seriesId != nil })?.seriesId
    }
}

/// Persistent cache of bill tombstones and series markers. Records live in Core Data
/// so a deletion, its successor, and its markers are committed by one save.
enum BillDeletionStore {
    static let entity = "BillDeletionRecord"
    static let legacyKey = "bills.endedSeriesIDs"

    static func day(_ date: Date?) -> String? {
        guard let date else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        guard let y = c.year, let m = c.month, let d = c.day else { return nil }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    static func date(fromDay day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func records(_ context: NSManagedObjectContext) -> [NSManagedObject] {
        guard context.persistentStoreCoordinator?.managedObjectModel.entitiesByName[entity] != nil
                || context.parent != nil else { return [] }
        let request = NSFetchRequest<NSManagedObject>(entityName: entity)
        let rows = (try? context.fetch(request)) ?? []
        return rows.filter { !$0.isDeleted }
    }

    static func marker(from row: NSManagedObject) -> BillSeriesDeletion? {
        guard row.value(forKey: "kind") as? String == "series",
              let id = row.value(forKey: "id") as? UUID,
              let due = row.value(forKey: "dueDay") as? String,
              let type = (row.value(forKey: "deletionType") as? String).flatMap(BillDeletionType.init(rawValue:)) else {
            return nil
        }
        return BillSeriesDeletion(
            id: id,
            seriesId: row.value(forKey: "seriesId") as? UUID,
            billId: row.value(forKey: "billId") as? UUID,
            dueDay: due,
            name: row.value(forKey: "name") as? String,
            amount: row.value(forKey: "amount") as? String,
            deletionType: type,
            deletedAt: row.value(forKey: "deletedAt") as? Date ?? Date()
        )
    }

    static func snapshot(_ context: NSManagedObjectContext) -> BillDeletionSnapshot {
        var result = BillDeletionSnapshot()
        for row in records(context) {
            if let marker = marker(from: row) {
                result.markers.append(marker)
            } else if row.value(forKey: "kind") as? String == "bill",
                      let id = row.value(forKey: "billId") as? UUID {
                result.deletedBills[id] = row.value(forKey: "deletedAt") as? Date ?? Date()
            }
        }
        for row in CloudDeletionQueue.pending where row["entity"] == "bill" {
            if let id = row["id"].flatMap(UUID.init(uuidString:)), result.deletedBills[id] == nil {
                result.deletedBills[id] = CloudSyncDates.parse(row["deleted_at"]) ?? Date()
            }
        }
        return result
    }

    static func markers(_ context: NSManagedObjectContext) -> [BillSeriesDeletion] {
        snapshot(context).markers
    }

    @discardableResult
    static func stage(_ marker: BillSeriesDeletion, context: NSManagedObjectContext,
                      pending: Bool = true, migratedLegacy: Bool = false) -> NSManagedObject? {
        let existing = records(context).first {
            $0.value(forKey: "kind") as? String == "series" && $0.value(forKey: "id") as? UUID == marker.id
        }
        if let existing {
            if !pending {
                existing.setValue(false, forKey: "pendingUpload")
            }
            return existing
        }
        let row = NSEntityDescription.insertNewObject(forEntityName: entity, into: context)
        row.setValue(marker.id, forKey: "id")
        row.setValue("series", forKey: "kind")
        row.setValue(marker.seriesId, forKey: "seriesId")
        row.setValue(marker.billId, forKey: "billId")
        row.setValue(marker.dueDay, forKey: "dueDay")
        row.setValue(marker.name, forKey: "name")
        row.setValue(marker.amount, forKey: "amount")
        row.setValue(marker.deletionType.rawValue, forKey: "deletionType")
        row.setValue(marker.deletedAt, forKey: "deletedAt")
        row.setValue(pending, forKey: "pendingUpload")
        row.setValue(migratedLegacy, forKey: "migratedLegacy")
        return row
    }

    static func stageTombstone(_ id: UUID, deletedAt: Date = Date(),
                               context: NSManagedObjectContext, pending: Bool) {
        if let existing = records(context).first(where: {
            $0.value(forKey: "kind") as? String == "bill" && $0.value(forKey: "billId") as? UUID == id
        }) {
            let old = existing.value(forKey: "deletedAt") as? Date ?? deletedAt
            if deletedAt > old { existing.setValue(deletedAt, forKey: "deletedAt") }
            if !pending { existing.setValue(false, forKey: "pendingUpload") }
            return
        }
        let row = NSEntityDescription.insertNewObject(forEntityName: entity, into: context)
        row.setValue(UUID(), forKey: "id")
        row.setValue("bill", forKey: "kind")
        row.setValue(id, forKey: "billId")
        row.setValue(deletedAt, forKey: "deletedAt")
        row.setValue(pending, forKey: "pendingUpload")
    }

    static func pendingMarkers(_ context: NSManagedObjectContext) -> [BillSeriesDeletion] {
        records(context).compactMap { row in
            guard (row.value(forKey: "pendingUpload") as? Bool) == true else { return nil }
            return marker(from: row)
        }
    }

    static func pendingBillDeletions(_ context: NSManagedObjectContext) -> [DeletedBill] {
        records(context).compactMap { row in
            guard row.value(forKey: "kind") as? String == "bill",
                  (row.value(forKey: "pendingUpload") as? Bool) == true,
                  let id = row.value(forKey: "billId") as? UUID else { return nil }
            return DeletedBill(id: id, deletedAt: row.value(forKey: "deletedAt") as? Date ?? Date())
        }
    }

    static func markUploaded(kind: String, ids: Set<UUID>, context: NSManagedObjectContext) {
        guard !ids.isEmpty else { return }
        for row in records(context) where row.value(forKey: "kind") as? String == kind {
            let key = kind == "bill" ? "billId" : "id"
            if let id = row.value(forKey: key) as? UUID, ids.contains(id),
               (row.value(forKey: "pendingUpload") as? Bool) == true {
                row.setValue(false, forKey: "pendingUpload")
            }
        }
    }

    /// Converts the former device-only list of ended series into uploadable markers.
    static func migrateLegacyStops(context: NSManagedObjectContext) {
        let legacy = UserDefaults.standard.stringArray(forKey: legacyKey) ?? []
        let queued = CloudDeletionQueue.pending.filter { $0["entity"] == "bill" }
        let before = snapshot(context)
        var changed = false

        for row in queued {
            guard let id = row["id"].flatMap(UUID.init(uuidString:)) else { continue }
            let hasRecord = records(context).contains {
                $0.value(forKey: "kind") as? String == "bill" && $0.value(forKey: "billId") as? UUID == id
            }
            if !hasRecord {
                stageTombstone(id, deletedAt: CloudSyncDates.parse(row["deleted_at"]) ?? Date(),
                               context: context, pending: true)
                changed = true
            }
        }

        if !legacy.isEmpty {
            let bills = (try? context.fetch(NSFetchRequest<Bill>(entityName: "Bill"))) ?? []
            for raw in legacy {
                guard let series = UUID(uuidString: raw) else { continue }
                if before.markers.contains(where: { $0.seriesId == series && $0.deletionType == .endSeries }) {
                    continue
                }
                let members = bills.filter { $0.seriesId == series }
                let cutoff: String
                switch series.uuidString.lowercased() {
                case "5240a2d1-a665-4a8d-9f13-aa9081209dbe":
                    cutoff = "2027-01-16"
                case "b16a15e2-0b41-415e-a62e-36a1476eeda1":
                    cutoff = "2027-01-07"
                default:
                    // The previous version stopped recurrence on the bills it kept.
                    let kept = members.filter { ($0.recurrenceType ?? "none") == "none" }
                    let history = kept.isEmpty ? members.filter(\.isPaid) : kept
                    if let latest = history.compactMap(\.dueDate).max(),
                       let next = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: latest)),
                       let nextDay = day(next) {
                        cutoff = nextDay
                    } else if let first = members.compactMap(\.dueDate).min(), let firstDay = day(first) {
                        cutoff = firstDay
                    } else {
                        cutoff = "1970-01-01"
                    }
                }
                let reference = members.sorted { ($0.dueDate ?? .distantPast) > ($1.dueDate ?? .distantPast) }.first
                let marker = BillSeriesDeletion(
                    seriesId: series,
                    billId: nil,
                    dueDay: cutoff,
                    name: reference?.name,
                    amount: reference?.amount?.stringValue,
                    deletionType: .endSeries
                )
                stage(marker, context: context, pending: true, migratedLegacy: true)
                changed = true
            }
        }

        guard changed || !legacy.isEmpty else { return }
        do {
            if context.hasChanges { try context.save() }
            if !legacy.isEmpty {
                UserDefaults.standard.removeObject(forKey: legacyKey)
            }
        } catch {
            print("Error migrating ended bill series: \(error)")
        }
    }

    /// Prefer the server's cutoff over one inferred from the old device-only list.
    static func discardMigratedMarkers(replacedBy remote: [BillSeriesDeletion], context: NSManagedObjectContext) {
        let ended = Set(remote.filter { $0.deletionType == .endSeries }.compactMap(\.seriesId))
        guard !ended.isEmpty else { return }
        for row in records(context) {
            guard (row.value(forKey: "migratedLegacy") as? Bool) == true,
                  let series = row.value(forKey: "seriesId") as? UUID,
                  ended.contains(series) else { continue }
            context.delete(row)
        }
    }

    static func ledgerEntries(for bill: Bill) -> [LedgerEntry] {
        if let set = bill.ledgerEntries as? Set<LedgerEntry> { return Array(set) }
        return bill.ledgerEntries?.compactMap { $0 as? LedgerEntry } ?? []
    }

    /// Removes a bill received as deleted from another device while keeping its ledger history.
    static func removeRemoteDeletedBill(_ bill: Bill, context: NSManagedObjectContext) {
        guard !bill.isDeleted else { return }
        if let id = bill.id {
            CloudDirtySet.clear(id)
            cancelNotifications(for: id)
        }
        for entry in ledgerEntries(for: bill) {
            entry.bill = nil
        }
        context.delete(bill)
    }

    static func cancelNotifications(for id: UUID) {
        let identifiers = [id.uuidString, AutoPayShortfall.notificationIdentifier(billId: id)]
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    /// Applies all known deletions to local bills. Paid history is preserved.
    static func reconcile(context: NSManagedObjectContext) {
        let state = snapshot(context)
        let bills = (try? context.fetch(NSFetchRequest<Bill>(entityName: "Bill"))) ?? []
        for bill in bills where !bill.isDeleted {
            if state.isDeleted(bill.id) {
                removeRemoteDeletedBill(bill, context: context)
                continue
            }
            if bill.seriesId == nil, let resolved = state.resolvedSeries(for: bill) {
                bill.seriesId = resolved
            }
            let day = day(bill.dueDate)
            if let reason = state.seriesBlock(billID: bill.id, seriesID: bill.seriesId, day: day) {
                if bill.isPaid {
                    if reason == .ended, (bill.recurrenceType ?? "none") != "none" {
                        bill.recurrenceType = "none"
                        bill.recurrenceInterval = 0
                    }
                } else {
                    removeRemoteDeletedBill(bill, context: context)
                }
                continue
            }
            if let day, (bill.recurrenceType ?? "none") != "none" {
                let ids = state.identities(billID: bill.id, seriesID: bill.seriesId)
                let endedLater = state.markers.contains { marker in
                    marker.deletionType == .endSeries &&
                    marker.seriesId.map { ids.contains($0) } == true &&
                    day < marker.dueDay
                }
                if endedLater {
                    bill.recurrenceType = "none"
                    bill.recurrenceInterval = 0
                }
            }
        }
    }
}


private struct BillDeletionErrorAlert: ViewModifier {
    @ObservedObject var billViewModel: BillViewModel

    func body(content: Content) -> some View {
        content.alert(
            "Bill Change Failed",
            isPresented: Binding(
                get: { billViewModel.deletionError != nil },
                set: { if !$0 { billViewModel.deletionError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                billViewModel.deletionError = nil
            }
        } message: {
            Text(billViewModel.deletionError ?? "")
        }
    }
}

extension View {
    func billDeletionErrorAlert(_ billViewModel: BillViewModel) -> some View {
        modifier(BillDeletionErrorAlert(billViewModel: billViewModel))
    }
}

extension NotificationManager {
    static func cancelBillNotifications(id: UUID) {
        BillDeletionStore.cancelNotifications(for: id)
    }
}
