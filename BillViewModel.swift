//
//  BillViewModel.swift
//  BillsAndBalance
//
//  Created on 11/5/24.
//

import Foundation
import CoreData
import SwiftUI
import UIKit
import UserNotifications

@MainActor
class BillViewModel: ObservableObject {
    @Published var bills: [Bill] = []
    @Published var deletionError: String?
    
    private let context: NSManagedObjectContext
    private let notificationManager: NotificationManager
    private let billRepository: BillRepository?
    private var isProcessingAutoPay = false
    private weak var accountViewModel: AccountViewModel?
    private var businessDayCalculator = BusinessDayCalculator()
    private var pendingRecurringBills: Set<String> = [] // Track bills being created to prevent duplicates (key format: "seriesId-dateKey")
    private var billsBeingToggled: Set<NSManagedObjectID> = [] // Track bills currently being toggled to prevent rapid duplicate calls
    private var skipAutoPayUntil: Date? = nil // Skip auto-pay processing until this date (used during import)
    private var billsByMonthCache: [Date: [Bill]] = [:]
    private var cloudSyncObserver: NSObjectProtocol?
    private var stagingDeletion = false
    private var stagedSuccessors: [Bill] = []
    private var generationReachedEnd = false
    private var awaitingInitialDeletionSync = false
    private var pendingInternalRemovals: [UUID] = []
    /// Allows tests to simulate a failed local save.
    var saveDeletionContext: ((NSManagedObjectContext) throws -> Void)?

    init(context: NSManagedObjectContext,
         notificationManager: NotificationManager = NotificationManager(),
         accountViewModel: AccountViewModel? = nil,
         billRepository: BillRepository? = nil,
         deferGenerationUntilSync: Bool = false) {
        self.context = context
        self.notificationManager = notificationManager
        self.accountViewModel = accountViewModel
        self.billRepository = billRepository
        BillDeletionStore.migrateLegacyStops(context: context)
        self.awaitingInitialDeletionSync = deferGenerationUntilSync
        fetchBills()
        observeCloudSync()
        // Clean up any existing duplicates on initialization (delayed to ensure context is ready)
        // Only run once per app session to avoid interfering with user deletions
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.removeDuplicateBills()
        }
    }

    deinit {
        if let cloudSyncObserver {
            NotificationCenter.default.removeObserver(cloudSyncObserver)
        }
    }

    private func observeCloudSync() {
        cloudSyncObserver = NotificationCenter.default.addObserver(
            forName: .cloudSyncDidApplyRemoteChanges,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reloadAfterCloudSync()
            }
        }
    }

    /// Reloads the visible list without generating occurrences or running auto-pay.
    func reloadAfterCloudSync() {
        refreshVisibleBillsFromStore()
    }

    /// Called once the launch sync has pulled deletions, or when the device is offline or signed out.
    func finishInitialDeletionSync() {
        guard awaitingInitialDeletionSync else { return }
        awaitingInitialDeletionSync = false
        fetchBills()
    }
    
    func attachAccountViewModel(_ accountViewModel: AccountViewModel) {
        self.accountViewModel = accountViewModel
    }
    
    // MARK: - Fetch All Bills for Month (including paid ones)
    func fetchAllBillsForMonth(_ month: Date) -> [Bill] {
        let calendar = Calendar.current
        guard let monthInterval = calendar.dateInterval(of: .month, for: month) else {
            return []
        }
        let cacheKey = calendar.startOfDay(for: monthInterval.start)
        if let cached = billsByMonthCache[cacheKey] {
            return cached
        }
        
        let monthStart = cacheKey
        
        // Get the last day of the month by getting the first day of next month and subtracting 1 day
        guard let nextMonthStart = calendar.date(byAdding: .month, value: 1, to: monthInterval.start) else {
            return []
        }
        guard let lastDayOfMonth = calendar.date(byAdding: .day, value: -1, to: nextMonthStart) else {
            return []
        }
        // Get end of the last day (23:59:59)
        let monthEnd = calendar.date(bySettingHour: 23, minute: 59, second: 59, of: lastDayOfMonth) ?? lastDayOfMonth
        
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.predicate = NSPredicate(format: "dueDate >= %@ AND dueDate <= %@",
                                       monthStart as NSDate,
                                       monthEnd as NSDate)
        request.sortDescriptors = [NSSortDescriptor(keyPath: \Bill.dueDate, ascending: true)]
        request.fetchBatchSize = 50
        
        do {
            let bills = try context.fetch(request)
            billsByMonthCache[cacheKey] = bills
            return bills
        } catch {
            print("Error fetching all bills for month: \(error)")
            return []
        }
    }

    private func invalidateMonthBillsCache() {
        billsByMonthCache.removeAll(keepingCapacity: true)
    }
    
    // MARK: - Fetch Bills
    func fetchBills(skipAutoPay: Bool = false) {
        invalidateMonthBillsCache()
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \Bill.dueDate, ascending: true)]
        request.fetchBatchSize = 50
        
        do {
            let fetched = try context.fetch(request)
            if !awaitingInitialDeletionSync {
                ensureUpcomingOccurrences(from: fetched)
            }
            let afterEnsure = try context.fetch(request)
            backfillBitcoinTracking(in: afterEnsure)
            let visible = filterVisibleBills(from: afterEnsure)
            bills = visible
            
            // Skip auto-pay if explicitly requested, or if we're in a skip window (e.g., during import)
            let shouldSkipAutoPay = skipAutoPay || (skipAutoPayUntil != nil && Date() < skipAutoPayUntil!)
            
            if !isProcessingAutoPay && !shouldSkipAutoPay && !awaitingInitialDeletionSync {
                processAutoPayBills(sourceBills: afterEnsure)
            }
            updateAppBadge()
        } catch {
            print("Error fetching bills: \(error)")
        }
    }

    private func backfillBitcoinTracking(in bills: [Bill]) {
        var didChange = false
        for bill in bills {
            guard let account = bill.account, account.isBitcoinDigitalWallet, !bill.trackInBitcoinFlag else { continue }
            bill.trackInBitcoinFlag = true
            didChange = true
        }
        guard didChange else { return }
        do {
            try context.save()
        } catch {
            print("Error backfilling Bitcoin tracking: \(error)")
        }
    }
    
    func deletionSnapshot() -> BillDeletionSnapshot {
        BillDeletionStore.snapshot(context)
    }

    func allBills() -> [Bill] {
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \Bill.dueDate, ascending: true)]
        request.fetchBatchSize = 50
        return (try? context.fetch(request)) ?? []
    }

    // MARK: - Skip Auto-Pay Processing (for import)
    func skipAutoPayProcessing(for duration: TimeInterval = 5.0) {
        skipAutoPayUntil = Date().addingTimeInterval(duration)
    }
    
    // MARK: - Check for Existing Bill
    func billExists(name: String, dueDate: Date, amount: Decimal) -> Bool {
        // Refresh context to see any recently saved bills
        context.refreshAllObjects()
        
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: dueDate)
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else { return false }
        
        // Also check pending changes in context (inserted objects that haven't been saved yet)
        let insertedObjects = context.insertedObjects
        let hasPendingDuplicate = insertedObjects.contains { object in
            guard let pendingBill = object as? Bill,
                  let pendingName = pendingBill.name,
                  let pendingDue = pendingBill.dueDate,
                  let pendingAmount = pendingBill.amount?.decimalValue else { return false }
            return pendingName == name &&
                   DuplicateBillGuard.isSameDay(pendingDue, dueDate) &&
                   DuplicateBillGuard.amountsMatch(pendingAmount, amount)
        }
        if hasPendingDuplicate {
            print("⚠️ Found pending duplicate: \(name) on \(dueDate)")
            return true
        }
        
        // Use a more flexible amount comparison to handle precision issues
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        // First get bills matching name and date
        request.predicate = NSPredicate(format: "name == %@ AND dueDate >= %@ AND dueDate < %@", 
                                       name, startOfDay as NSDate, endOfDay as NSDate)
        
        do {
            let existingBills = try context.fetch(request)
            // Filter by amount with tolerance for precision
            let matchingBills = existingBills.filter { bill in
                guard let billAmount = bill.amount?.decimalValue else { return false }
                return DuplicateBillGuard.amountsMatch(billAmount, amount)
            }
            
            if !matchingBills.isEmpty {
                print("⚠️ Found existing duplicate: \(name) on \(dueDate) - \(matchingBills.count) bill(s)")
            }
            return !matchingBills.isEmpty
        } catch {
            print("Error checking for existing bill: \(error)")
            return false
        }
    }
    
    // MARK: - Add Bill
    func addBill(name: String,
                 amount: Decimal,
                 dueDate: Date,
                 notes: String = "",
                 recurrenceType: String = "none",
                 recurrenceInterval: Int = 0,
                 autoPay: Bool = false,
                 paymentCard: String? = nil,
                 account: Account? = nil,
                 category: String? = nil,
                 trackInBitcoin: Bool = false,
                 skipDuplicateCheck: Bool = false,
                 skipSave: Bool = false) -> Bill? {
        // Check for duplicates unless explicitly skipped
        if !skipDuplicateCheck && billExists(name: name, dueDate: dueDate, amount: amount) {
            print("⚠️ Skipping duplicate bill: \(name) on \(dueDate)")
            return nil
        }
        
        let newBill = Bill(context: context)
        newBill.id = UUID()
        newBill.name = name
        newBill.amount = NSDecimalNumber(decimal: amount)
        newBill.dueDate = dueDate
        newBill.notes = notes
        newBill.recurrenceType = recurrenceType
        newBill.recurrenceInterval = recurrenceType == "none" ? 0 : Int16(max(recurrenceInterval, 1))
        newBill.autoPay = autoPay
        newBill.isPaid = false
        newBill.createdAt = Date()
        newBill.updatedAt = Date()
        newBill.seriesId = recurrenceType == "none" ? nil : UUID()
        newBill.paymentCard = paymentCard
        newBill.account = account
        newBill.category = category
        newBill.trackInBitcoinFlag = trackInBitcoin || (account?.isBitcoinDigitalWallet == true)
        
        notificationManager.scheduleNotification(for: newBill)
        
        // Only save if not skipping (for batch imports)
        if !skipSave {
            // If this bill has auto-pay enabled, skip auto-pay processing for a few seconds
            // to prevent it from being immediately processed and creating duplicates
            if autoPay {
                skipAutoPayProcessing(for: 3.0)
                print("⏸️ Skipping auto-pay processing for newly created bill: \(name)")
            }
            
            do {
                try context.save()
                // Manually refresh bills without triggering auto-pay processing
                // This prevents processAutoPayBills() from running and creating duplicates
                let request = NSFetchRequest<Bill>(entityName: "Bill")
                request.sortDescriptors = [NSSortDescriptor(keyPath: \Bill.dueDate, ascending: true)]
                let fetched = try context.fetch(request)
                let visible = filterVisibleBills(from: fetched)
                bills = visible
                accountViewModel?.refreshData()
                updateAppBadge()
                syncBillUpsertToCloud(newBill)
            } catch {
                print("Error saving new bill: \(error)")
            }
        }
        return newBill
    }
    
    // MARK: - Update Bill
    func updateBill(_ bill: Bill,
                    name: String,
                    amount: Decimal,
                    dueDate: Date,
                    notes: String,
                    recurrenceType: String,
                    recurrenceInterval: Int,
                    autoPay: Bool,
                    paymentCard: String?,
                    account: Account?,
                    applyToSeries: Bool = false,
                    category: String? = nil,
                    trackInBitcoin: Bool? = nil) {
        let originalDueDate = bill.dueDate
        let previousRecurrenceType = bill.recurrenceType ?? "none"
        let previousAccount = bill.account
        let deletionState = BillDeletionStore.snapshot(context)
        let existingSeries = bill.seriesId ?? deletionState.resolvedSeries(for: bill)
        if deletionState.isDeleted(bill.id) {
            deletionError = "This bill was deleted and can no longer be changed."
            return
        }
        if let reason = deletionState.seriesBlock(
            billID: bill.id,
            seriesID: existingSeries,
            day: BillDeletionStore.day(dueDate)
        ) {
            let unchangedPaidHistory = bill.isPaid && recurrenceType == "none" &&
                BillDeletionStore.day(originalDueDate) == BillDeletionStore.day(dueDate)
            if !unchangedPaidHistory {
                deletionError = reason == .ended
                    ? "This series has ended. Create a new bill to start a new series."
                    : "This occurrence was deleted. Choose another date or create a new bill."
                return
            }
        }
        if recurrenceType != "none", previousRecurrenceType == "none", let existingSeries {
            let ids = deletionState.identities(billID: bill.id, seriesID: existingSeries)
            if deletionState.markers.contains(where: {
                $0.deletionType == .endSeries && ($0.seriesId.map { ids.contains($0) } ?? false)
            }) {
                deletionError = "This series has ended. Create a new bill to start a new series."
                return
            }
        }

        bill.name = name
        bill.amount = NSDecimalNumber(decimal: amount)
        bill.dueDate = dueDate
        bill.notes = notes
        bill.recurrenceType = recurrenceType
        bill.recurrenceInterval = recurrenceType == "none" ? 0 : Int16(max(recurrenceInterval, 1))
        bill.autoPay = autoPay
        bill.updatedAt = Date()
        bill.seriesId = recurrenceType == "none" ? existingSeries : (existingSeries ?? UUID())
        bill.paymentCard = paymentCard
        bill.account = account
        bill.category = category
        if let trackInBitcoin {
            bill.trackInBitcoinFlag = trackInBitcoin || (account?.isBitcoinDigitalWallet == true)
        } else if account?.isBitcoinDigitalWallet == true {
            bill.trackInBitcoinFlag = true
        }
        
        // If bill is now credit card only (has paymentCard but no account), remove any ledger entries
        // Credit card payments don't affect account balances
        if let paymentCard = paymentCard, !paymentCard.isEmpty, account == nil {
            accountViewModel?.removeLedgerEntries(for: bill)
        }
        
        if previousAccount != account {
            accountViewModel?.removeLedgerEntries(for: bill)
            if bill.isPaid,
               let amountDecimal = bill.amount?.decimalValue {
                let paidDate = bill.paidDate ?? Date()
                accountViewModel?.recordLedgerEntry(for: bill,
                                                    amount: amountDecimal,
                                                    date: paidDate,
                                                    isCredit: false,
                                                    title: bill.name,
                                                    notes: bill.notes,
                                                    bitcoinPriceService: BitcoinPriceService.shared)
            }
        }
        
        notificationManager.cancelNotification(for: bill)
        if !bill.isPaid {
            notificationManager.scheduleNotification(for: bill)
        }
        
        if recurrenceType == "none" && previousRecurrenceType != "none" {
            stopSeriesAfterEditedBill(bill, originalDueDate: originalDueDate)
        }

        if applyToSeries {
            applyUpdateToFutureBills(from: bill,
                                     amount: amount,
                                     notes: notes,
                                     autoPay: autoPay,
                                     recurrenceType: recurrenceType,
                                     recurrenceInterval: recurrenceInterval,
                                     originalDueDate: originalDueDate,
                                     previousRecurrenceType: previousRecurrenceType,
                                     paymentCard: paymentCard,
                                     account: account,
                                     category: category,
                                     trackInBitcoin: bill.trackInBitcoinFlag)
        }
        
        saveContext()
        for id in pendingInternalRemovals {
            if !context.hasChanges {
                finishInternalBillRemovals([id])
            }
        }
        if !context.hasChanges {
            pendingInternalRemovals = []
        }
        syncBillUpsertToCloud(bill)
    }

    /// Turning recurrence off in the editor keeps this bill and ends the series after it.
    private func stopSeriesAfterEditedBill(_ bill: Bill, originalDueDate: Date?) {
        guard let seriesId = bill.seriesId else { return }
        let calendar = Calendar.current
        let base = bill.dueDate ?? originalDueDate ?? Date()
        guard let following = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: base)),
              let cutoff = BillDeletionStore.day(following) else { return }

        var legacy = stopOrphanRegeneration(of: bill, seriesId: seriesId)
        if bill.id == nil { bill.id = UUID() }
        legacy.insert(bill, at: 0)
        for item in legacy {
            BillDeletionStore.stage(
                BillSeriesDeletion(
                    seriesId: seriesId,
                    billId: item.id,
                    dueDay: cutoff,
                    name: bill.name,
                    amount: bill.amount?.stringValue,
                    deletionType: .endSeries
                ),
                context: context,
                pending: true
            )
        }

        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.predicate = NSPredicate(format: "seriesId == %@", seriesId as CVarArg)
        for other in (try? context.fetch(request)) ?? [] where other != bill && !other.isDeleted {
            let otherDay = BillDeletionStore.day(other.dueDate)
            if let otherDay, otherDay >= cutoff, !other.isPaid {
                stageInternalBillRemoval(other)
                if let id = other.id { pendingInternalRemovals.append(id) }
            } else {
                other.recurrenceType = "none"
                other.recurrenceInterval = 0
                CloudLocalChange.markUnsynced(other)
            }
        }
    }
    
    // MARK: - Delete Bill
    @discardableResult
    func deleteBill(_ bill: Bill) -> Bool {
        guard isAvailable(bill) else { return false }
        return performDeletionTransaction {
            var deleted: [Bill] = []
            if bill.id == nil { bill.id = UUID() }

            // A recurring occurrence deleted directly must not be generated again.
            if (bill.recurrenceType ?? "none") != "none" {
                let legacy = bill.seriesId == nil ? assignSharedSeriesToMatchingOrphans(of: bill) : []
                try stageSeriesMarkers(for: bill, type: .skipOccurrence, legacy: legacy)
            }
            try stageBillDeletion(bill)
            deleted.append(bill)
            return deleted
        }
    }

    /// Skips a single recurring occurrence. Creates the following occurrence first when deleting
    /// this one would leave the series with nothing unpaid, so fetch cannot recreate the same date.
    @discardableResult
    func deleteBillOccurrenceOnly(_ bill: Bill) -> Bool {
        guard isAvailable(bill) else { return false }
        guard (bill.recurrenceType ?? "none") != "none" else {
            return deleteBill(bill)
        }

        return performDeletionTransaction {
            let wasOrphan = bill.seriesId == nil
            let legacy = wasOrphan ? assignSharedSeriesToMatchingOrphans(of: bill) : []
            if bill.id == nil { bill.id = UUID() }
            try stageSeriesMarkers(for: bill, type: .skipOccurrence, legacy: legacy)

            let isLatestUnpaid = !bill.isPaid && !hasLaterUnpaidOccurrence(than: bill)
            let orphanWouldRegenerate = wasOrphan && bill.isPaid && wouldRegenerateDeletedDate(bill)
            if isLatestUnpaid || orphanWouldRegenerate {
                generationReachedEnd = false
                let generated = generateNextRecurringBill(from: bill, replacingSkippedOccurrence: true)
                if !generated && !generationReachedEnd {
                    throw BillDeletionError.successorFailed
                }
            }

            try stageBillDeletion(bill)
            return [bill]
        }
    }

    private enum BillDeletionError: LocalizedError {
        case successorFailed
        case missingDate

        var errorDescription: String? {
            switch self {
            case .successorFailed:
                return "The next occurrence could not be created. The original bill was kept."
            case .missingDate:
                return "This bill has no due date, so its recurring series could not be changed."
            }
        }
    }

    private func isAvailable(_ bill: Bill) -> Bool {
        !bill.isDeleted && bill.managedObjectContext != nil
    }

    /// Saves the deletion and all of its markers together. On failure, restores the
    /// context and the sync metadata to the state before the deletion.
    private func performDeletionTransaction(_ operation: () throws -> [Bill]) -> Bool {
        deletionError = nil
        let metadata = CloudDeletionMetadata.capture()

        // Commit earlier edits first so rolling back this deletion cannot discard them.
        if context.hasChanges {
            do {
                try context.save()
            } catch {
                deletionError = "Could not delete the bill: \(error.localizedDescription)"
                return false
            }
        }

        stagingDeletion = true
        stagedSuccessors = []
        defer {
            stagingDeletion = false
            stagedSuccessors = []
        }

        do {
            let deleted = try operation()
            let deletedIDs = deleted.compactMap(\.id)
            let successors = stagedSuccessors
            let changed = context.updatedObjects.compactMap { $0 as? Bill }.filter { !$0.isDeleted }

            if let saveDeletionContext {
                try saveDeletionContext(context)
            } else {
                try context.save()
            }

            for id in deletedIDs {
                CloudDeletionQueue.record(entity: "bill", id: id)
                NotificationManager.cancelBillNotifications(id: id)
            }
            for successor in successors where !successor.isDeleted {
                notificationManager.scheduleNotification(for: successor)
            }
            invalidateMonthBillsCache()
            refreshVisibleBillsFromStore()
            CloudLocalChange.enqueuePush()
            for kept in changed {
                syncBillUpsertToCloud(kept)
            }
            for id in deletedIDs {
                syncBillDeletionToCloud(id: id)
            }
            return true
        } catch {
            context.rollback()
            pendingRecurringBills.removeAll()
            CloudDeletionMetadata.restore(metadata)
            deletionError = "Could not delete the bill. \(error.localizedDescription)"
            refreshVisibleBillsFromStore()
            return false
        }
    }

    private func stageBillDeletion(_ bill: Bill) throws {
        let target: Bill
        if bill.objectID.isTemporaryID {
            target = bill
        } else {
            target = try context.existingObject(with: bill.objectID) as? Bill ?? bill
        }
        if target.id == nil { target.id = UUID() }

        // Keep financial history and account balances; only detach the deleted bill.
        for entry in linkedLedgerEntries(for: target) {
            entry.bill = nil
        }
        if let id = target.id {
            BillDeletionStore.stageTombstone(id, context: context, pending: true)
            CloudDirtySet.clear(id)
        }
        context.delete(target)
    }

    private func linkedLedgerEntries(for bill: Bill) -> [LedgerEntry] {
        BillDeletionStore.ledgerEntries(for: bill)
    }

    private func matchingLegacyOrphans(of bill: Bill, requireSameRecurrence: Bool) -> [Bill] {
        guard let name = bill.name,
              let amount = bill.amount?.decimalValue else { return [] }
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.predicate = NSPredicate(format: "seriesId == nil AND name == %@", name)
        let orphans = (try? context.fetch(request)) ?? []
        return orphans.filter { orphan in
            guard orphan != bill, !orphan.isDeleted,
                  let type = orphan.recurrenceType, type != "none",
                  let orphanAmount = orphan.amount?.decimalValue,
                  DuplicateBillGuard.amountsMatch(orphanAmount, amount) else { return false }
            if requireSameRecurrence && type != bill.recurrenceType { return false }
            return true
        }
    }

    /// Paid recurring bills with no seriesId are regenerated independently. Give matching orphans one series
    /// so deleting an occurrence cannot be recreated from a leftover paid row.
    @discardableResult
    private func assignSharedSeriesToMatchingOrphans(of bill: Bill) -> [Bill] {
        if bill.id == nil { bill.id = UUID() }
        let state = BillDeletionStore.snapshot(context)
        let seriesId = state.resolvedSeries(for: bill) ?? bill.seriesId ?? bill.id ?? UUID()
        var legacy: [Bill] = []
        if bill.seriesId == nil {
            legacy.append(bill)
        }
        bill.seriesId = seriesId
        guard let type = bill.recurrenceType, type != "none" else { return legacy }

        for orphan in matchingLegacyOrphans(of: bill, requireSameRecurrence: true) {
            if orphan.id == nil { orphan.id = UUID() }
            orphan.seriesId = seriesId
            CloudLocalChange.markUnsynced(orphan)
            legacy.append(orphan)
        }
        return legacy
    }

    /// Writes one marker per legacy bill so a stale device that still has no series ID
    /// recognizes the deletion through the original bill ID.
    private func stageSeriesMarkers(for bill: Bill, type: BillDeletionType, legacy: [Bill]) throws {
        guard let dueDay = BillDeletionStore.day(bill.dueDate) else {
            throw BillDeletionError.missingDate
        }
        let seriesId = bill.seriesId ?? bill.id
        var originalIDs: [UUID] = []
        if let id = bill.id { originalIDs.append(id) }
        for item in legacy {
            if let id = item.id, !originalIDs.contains(id) {
                originalIDs.append(id)
            }
        }
        let now = Date()
        for id in originalIDs {
            let marker = BillSeriesDeletion(
                seriesId: seriesId,
                billId: id,
                dueDay: dueDay,
                name: bill.name,
                amount: bill.amount?.stringValue,
                deletionType: type,
                deletedAt: now
            )
            BillDeletionStore.stage(marker, context: context, pending: true)
        }
    }

    private func hasLaterUnpaidOccurrence(than bill: Bill) -> Bool {
        guard let seriesId = bill.seriesId, let due = bill.dueDate else { return false }
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: due)
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.predicate = NSPredicate(format: "seriesId == %@ AND isPaid == NO", seriesId as CVarArg)
        let unpaid = (try? context.fetch(request)) ?? []
        let state = BillDeletionStore.snapshot(context)
        return unpaid.contains { other in
            guard other.objectID != bill.objectID, !other.isDeleted,
                  let otherDue = other.dueDate, state.block(other) == nil else { return false }
            return calendar.startOfDay(for: otherDue) > day
        }
    }

    private func wouldRegenerateDeletedDate(_ bill: Bill) -> Bool {
        guard let seriesId = bill.seriesId, let due = bill.dueDate else { return false }
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.predicate = NSPredicate(format: "seriesId == %@", seriesId as CVarArg)
        let series = (try? context.fetch(request)) ?? []
        let remaining = series.filter { $0.objectID != bill.objectID && !$0.isDeleted }
        guard !remaining.isEmpty, !remaining.contains(where: { !$0.isPaid }) else { return false }
        guard let latest = remaining.max(by: { ($0.dueDate ?? .distantPast) < ($1.dueDate ?? .distantPast) }),
              let latestDue = latest.dueDate,
              let type = latest.recurrenceType,
              type != "none" else { return false }
        let next = RecurrenceCalculator.nextDate(
            from: latestDue,
            type: type,
            interval: Int(max(latest.recurrenceInterval, 1))
        )
        return Calendar.current.isDate(next, inSameDayAs: due)
    }

    /// Internal cleanup removes only this row. The occurrence itself may be generated again.
    private func stageInternalBillRemoval(_ bill: Bill) {
        for entry in linkedLedgerEntries(for: bill) {
            entry.bill = nil
        }
        if let id = bill.id {
            BillDeletionStore.stageTombstone(id, context: context, pending: true)
            CloudDirtySet.clear(id)
        }
        context.delete(bill)
    }

    private func finishInternalBillRemovals(_ ids: [UUID]) {
        for id in ids {
            CloudDeletionQueue.record(entity: "bill", id: id)
            NotificationManager.cancelBillNotifications(id: id)
        }
        if !ids.isEmpty {
            CloudLocalChange.enqueuePush()
        }
    }

    /// Paid rows with no series id are what `ensureUpcomingOccurrences` uses to mint the next Affirm-style bill.
    private func stopOrphanRegeneration(of bill: Bill, seriesId: UUID) -> [Bill] {
        var result: [Bill] = []
        for orphan in matchingLegacyOrphans(of: bill, requireSameRecurrence: false) {
            if orphan.id == nil { orphan.id = UUID() }
            orphan.seriesId = seriesId
            CloudLocalChange.markUnsynced(orphan)
            result.append(orphan)
        }
        return result
    }

    // MARK: - Toggle Paid Status
    /// Returns false when a bill was deleted or its occurrence is blocked by a series marker.
    private func canChangePayment(for bill: Bill) -> Bool {
        guard isAvailable(bill) else { return false }
        let state = BillDeletionStore.snapshot(context)
        if let reason = state.block(bill) {
            deletionError = reason == .ended
                ? "This bill belongs to a series that has ended."
                : "This bill was deleted and can no longer be changed."
            return false
        }
        return true
    }

    func togglePaidStatus(for bill: Bill, viaAutoPay: Bool = false, satsAmount: Decimal? = nil) {
        guard canChangePayment(for: bill) else { return }
        // Prevent multiple rapid calls that could create duplicates
        let objectID = bill.objectID
        if billsBeingToggled.contains(objectID) {
            print("⚠️ Bill \(bill.name ?? "Unknown") is already being toggled, ignoring duplicate call")
            return
        }
        
        billsBeingToggled.insert(objectID)
        
        // Prevent multiple rapid calls that could create duplicates
        let wasPaid = bill.isPaid
        bill.isPaid.toggle()
        if bill.isPaid && !wasPaid {
            bill.paidDate = Date()
        } else if !bill.isPaid && wasPaid {
            bill.paidDate = nil
        }
        CloudLocalChange.markUnsynced(bill)
        
        if bill.isPaid && !wasPaid {
            // Marking as paid
            AutoPaySkipStore.clear(billId: bill.id, dueDate: bill.dueDate)
            if !viaAutoPay {
                notificationManager.cancelNotification(for: bill)
            }
            
            // Save first to ensure bill state is persisted
            do {
                try context.save()
            } catch {
                print("❌ Error saving bill before generating next: \(error)")
            }
            
            // Generate next recurring bill now so the series never disappears after
            // the paid row ages out of the 3-day visible window.
            if let recurrenceType = bill.recurrenceType, recurrenceType != "none" {
                generateNextRecurringBill(from: bill)
            }
            
            // Only create ledger entry for non-zero bills
            if let amountDecimal = bill.amount?.decimalValue, amountDecimal > 0 {
                let paidDate = bill.paidDate ?? Date()
                
                // Principal stays on the bill; wallet fee is attributed via feeAmount.
                // Debit amount includes fee so account balance reflects money that left.
                var debitAmount = amountDecimal
                var transactionNotes = bill.notes
                var walletFee: Decimal = 0
                
                if let account = bill.account {
                    let accountType = (account.type ?? "").trimmingCharacters(in: .whitespaces).lowercased()
                    let isDigitalWallet = accountType == "digital wallet"
                    
                    if isDigitalWallet && account.feePercentageDecimal > 0 {
                        walletFee = amountDecimal * (account.feePercentageDecimal / 100)
                        debitAmount = amountDecimal + walletFee
                        transactionNotes = FeeParsing.appendingWalletFeeNote(
                            to: transactionNotes,
                            fee: walletFee,
                            percentage: account.feePercentageDecimal
                        )
                    }
                }
                
                let entry = accountViewModel?.recordLedgerEntry(for: bill,
                                                                amount: debitAmount,
                                                                date: paidDate,
                                                                isCredit: false,
                                                                title: bill.name,
                                                                notes: transactionNotes,
                                                                bitcoinPriceService: BitcoinPriceService.shared,
                                                                satsAmount: satsAmount,
                                                                feeAmount: walletFee > 0 ? walletFee : nil)
                entry?.isReconciledFlag = false
                entry?.pendingFlag = true
            }
            // For $0 bills, just mark as paid without creating ledger entry
        } else if !bill.isPaid && wasPaid {
            // Unmarking as paid
            notificationManager.cancelNotification(for: bill)
            if let recurrenceType = bill.recurrenceType, recurrenceType != "none" {
                removeUpcomingBill(for: bill)
            }
            notificationManager.scheduleNotification(for: bill)
            accountViewModel?.removeLedgerEntries(for: bill)
            // Keep this occurrence unpaid across relaunch; auto-pay would otherwise
            // mark it paid again on the next fetchBills() / rebuild.
            if bill.autoPay {
                AutoPaySkipStore.skip(billId: bill.id, dueDate: bill.dueDate)
            }
        }
        
        // Save without triggering fetchBills() to prevent recursive calls and duplicate creation
        do {
            try context.save()
            finishInternalBillRemovals(pendingInternalRemovals)
            pendingInternalRemovals = []
            refreshVisibleBillsFromStore()
        } catch {
            if !pendingInternalRemovals.isEmpty {
                deletionError = "Could not update the bill. \(error.localizedDescription)"
                context.rollback()
                pendingInternalRemovals = []
            }
            print("Error saving bill toggle: \(error)")
        }
        syncPaidStatusToCloud(bill)
        CloudLocalChange.enqueuePush()
        
        // Remove from tracking after a short delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.billsBeingToggled.remove(objectID)
        }
    }
    
    // MARK: - Add Pending Transaction
    func addPendingTransaction(for bill: Bill) {
        // Create a ledger entry without marking the bill as paid
        // This allows projecting future bills into account balance
        
        // Check if bill already has an unreconciled pending transaction
        if let entries = bill.ledgerEntries as? Set<LedgerEntry>,
           entries.contains(where: { !$0.isReconciledFlag }) {
            // Bill already has a pending transaction, don't create another one
            return
        }
        
        guard let amountDecimal = bill.amount?.decimalValue else { return }
        
        // Skip creating pending transaction for $0 bills
        if amountDecimal == 0 {
            return
        }
        
        // Use due date or current date for the transaction
        let transactionDate = bill.dueDate ?? Date()
        
        // Principal stays on the bill; wallet fee is attributed via feeAmount.
        // Debit amount includes fee so account balance reflects money that left.
        var debitAmount = amountDecimal
        var transactionNotes = bill.notes
        var walletFee: Decimal = 0
        
        if let account = bill.account {
            let accountType = (account.type ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            let isDigitalWallet = accountType == "digital wallet"
            
            if isDigitalWallet && account.feePercentageDecimal > 0 {
                walletFee = amountDecimal * (account.feePercentageDecimal / 100)
                debitAmount = amountDecimal + walletFee
                transactionNotes = FeeParsing.appendingWalletFeeNote(
                    to: transactionNotes,
                    fee: walletFee,
                    percentage: account.feePercentageDecimal
                )
            }
            
            let entry = accountViewModel?.recordLedgerEntry(for: bill,
                                                amount: debitAmount,
                                                date: transactionDate,
                                                isCredit: false,
                                                title: bill.name,
                                                notes: transactionNotes,
                                                bitcoinPriceService: BitcoinPriceService.shared,
                                                satsAmount: nil,
                                                feeAmount: walletFee > 0 ? walletFee : nil)
            entry?.isReconciledFlag = false
            entry?.pendingFlag = true
        } else {
            // No account assigned - just use bill amount (no fees ever applied)
            accountViewModel?.recordLedgerEntry(for: bill,
                                                amount: amountDecimal,
                                                date: transactionDate,
                                                isCredit: false,
                                                title: bill.name,
                                                notes: bill.notes,
                                                bitcoinPriceService: BitcoinPriceService.shared,
                                                satsAmount: nil)
        }
        
        saveContext()
    }
    
    private func filterVisibleBills(from bills: [Bill]) -> [Bill] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -3, to: Date()) ?? Date.distantPast
        var visible: [Bill] = []
        var seenSeries: Set<UUID> = []
        
        let sortedBills = bills.sorted { first, second in
            let firstDate = first.dueDate ?? Date.distantFuture
            let secondDate = second.dueDate ?? Date.distantFuture
            return firstDate < secondDate
        }
        
        for bill in sortedBills {
            if bill.isPaid, let paidDate = bill.paidDate, paidDate < cutoff {
                continue
            }
            
            if let seriesId = bill.seriesId, !bill.isPaid {
                if seenSeries.contains(seriesId) {
                    continue
                }
                seenSeries.insert(seriesId)
            }
            
            visible.append(bill)
        }
        
        return visible
    }
    
    /// Marks a bill paid without creating a ledger entry (the ledger was already recorded or reconciled).
    /// Still grows the next recurring occurrence so the series stays on the Bills list.
    func markPaidPreservingLedger(for bill: Bill) {
        guard canChangePayment(for: bill) else { return }
        if !bill.isPaid {
            bill.isPaid = true
            bill.paidDate = Date()
            AutoPaySkipStore.clear(billId: bill.id, dueDate: bill.dueDate)
            notificationManager.cancelNotification(for: bill)
        }
        CloudLocalChange.markUnsynced(bill)

        if let recurrenceType = bill.recurrenceType, recurrenceType != "none" {
            generateNextRecurringBill(from: bill)
        }

        do {
            try context.save()
        } catch {
            print("❌ Error saving paid status: \(error)")
        }
        refreshVisibleBillsFromStore()
        syncPaidStatusToCloud(bill)
        CloudLocalChange.enqueuePush()
    }

    /// Recurring series drop out of the Bills list once the paid row is older than 3 days.
    /// If that series has no unpaid successor, create one from the latest bill.
    @discardableResult
    func ensureUpcomingOccurrences(from bills: [Bill]? = nil) -> Int {
        if awaitingInitialDeletionSync { return 0 }
        let source: [Bill]
        if let bills {
            source = bills
        } else {
            let request = NSFetchRequest<Bill>(entityName: "Bill")
            source = (try? context.fetch(request)) ?? []
        }

        var seriesLatest: [UUID: Bill] = [:]
        var unpaidSeries: Set<UUID> = []
        var orphanPaidRecurring: [Bill] = []

        let state = BillDeletionStore.snapshot(context)
        for bill in source where !bill.isDeleted {
            guard let type = bill.recurrenceType, type != "none" else { continue }
            if state.block(bill) != nil { continue }
            guard let seriesId = state.resolvedSeries(for: bill) else {
                if bill.isPaid {
                    orphanPaidRecurring.append(bill)
                }
                continue
            }
            if !bill.isPaid {
                unpaidSeries.insert(seriesId)
            }
            if let existing = seriesLatest[seriesId],
               let existingDue = existing.dueDate,
               let due = bill.dueDate,
               existingDue >= due {
                continue
            }
            seriesLatest[seriesId] = bill
        }

        var created = 0
        for (seriesId, latest) in seriesLatest where !unpaidSeries.contains(seriesId) {
            if generateNextRecurringBill(from: latest) {
                created += 1
            }
        }
        for bill in orphanPaidRecurring {
            if generateNextRecurringBill(from: bill) {
                created += 1
            }
        }
        return created
    }

    private func refreshVisibleBillsFromStore() {
        invalidateMonthBillsCache()
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \Bill.dueDate, ascending: true)]
        request.fetchBatchSize = 50
        do {
            let fetched = try context.fetch(request)
            bills = filterVisibleBills(from: fetched)
            accountViewModel?.refreshData()
            updateAppBadge()
        } catch {
            print("Error refreshing bills: \(error)")
        }
    }

    /// Marks a bill paid from an imported Strike (or similar) payment and records BTC/fee history.
    func applyImportedPayment(
        to bill: Bill,
        paidDate: Date,
        usdAmount: Decimal,
        btcAmount: Decimal?,
        feeUSD: Decimal?,
        btcPrice: Decimal?,
        notes: String
    ) {
        guard canChangePayment(for: bill) else { return }
        let wasPaid = bill.isPaid
        bill.isPaid = true
        bill.paidDate = paidDate
        bill.updatedAt = Date()
        AutoPaySkipStore.clear(billId: bill.id, dueDate: bill.dueDate)
        notificationManager.cancelNotification(for: bill)

        if !wasPaid, let recurrenceType = bill.recurrenceType, recurrenceType != "none" {
            generateNextRecurringBill(from: bill)
        }

        let sats: Decimal? = {
            guard let btc = btcAmount, btc != 0 else { return nil }
            return btc.magnitude * 100_000_000
        }()

        let entry = accountViewModel?.recordLedgerEntry(
            for: bill,
            amount: usdAmount.magnitude,
            date: paidDate,
            isCredit: false,
            title: bill.name,
            notes: notes,
            bitcoinPriceService: BitcoinPriceService.shared,
            satsAmount: sats
        )
        if let fee = feeUSD, fee > 0 {
            entry?.feeAmount = NSDecimalNumber(decimal: fee.magnitude)
        }
        if let price = btcPrice, price > 0 {
            entry?.btcPriceAtTransaction = NSDecimalNumber(decimal: price)
        }
        entry?.isReconciledFlag = true
        entry?.pendingFlag = false
        if let entry {
            CloudLocalChange.markUnsynced(entry)
        }

        saveContextAndRefresh()
        CloudLocalChange.enqueuePush()
    }

    @discardableResult
    private func generateNextRecurringBill(from bill: Bill, replacingSkippedOccurrence: Bool = false) -> Bool {
        guard isAvailable(bill),
              let recurrenceType = bill.recurrenceType, recurrenceType != "none",
              let dueDate = bill.dueDate else { return false }
        let state = BillDeletionStore.snapshot(context)
        if state.isDeleted(bill.id) && !replacingSkippedOccurrence { return false }
        let sourceBlock = state.seriesBlock(
            billID: bill.id,
            seriesID: bill.seriesId,
            day: BillDeletionStore.day(dueDate)
        )
        if sourceBlock == .ended {
            generationReachedEnd = true
            return false
        }
        if sourceBlock == .skipped && !replacingSkippedOccurrence { return false }

        if bill.seriesId == nil {
            // Legacy bills use their original ID so every device derives the same series.
            bill.seriesId = state.resolvedSeries(for: bill) ?? bill.id ?? UUID()
        }
        guard let seriesId = bill.seriesId else { return false }

        let interval = Int(max(bill.recurrenceInterval, 1))
        var nextDate = RecurrenceCalculator.nextDate(from: dueDate, type: recurrenceType, interval: interval)
        let calendar = Calendar.current
        while let reason = state.seriesBlock(
            billID: nil,
            seriesID: seriesId,
            day: BillDeletionStore.day(nextDate)
        ) {
            if reason == .ended {
                generationReachedEnd = true
                return false
            }
            let following = RecurrenceCalculator.nextDate(from: nextDate, type: recurrenceType, interval: interval)
            guard following > nextDate else { return false }
            nextDate = following
        }
        let pendingKey = DuplicateBillGuard.pendingKey(seriesId: seriesId, date: nextDate, calendar: calendar)
        
        // Check if we're already creating this bill (prevent duplicate calls)
        if pendingRecurringBills.contains(pendingKey) {
            print("⚠️ Duplicate prevention: Already creating bill for series \(seriesId.uuidString) on \(nextDate)")
            return false
        }
        
        // Check database for existing bills - use name, date, and amount for more comprehensive duplicate detection
        do {
            // Check by seriesId first (for recurring bills)
            let seriesRequest = NSFetchRequest<Bill>(entityName: "Bill")
            seriesRequest.predicate = NSPredicate(format: "seriesId == %@", seriesId as CVarArg)
            let seriesBills = try context.fetch(seriesRequest)
            let alreadyExistsInSeries = seriesBills.contains { candidate in
                guard candidate != bill, let candidateDue = candidate.dueDate else { return false }
                return calendar.isDate(candidateDue, inSameDayAs: nextDate)
            }
            if alreadyExistsInSeries {
                print("⚠️ Duplicate prevention: Bill already exists in series \(seriesId.uuidString) on \(nextDate)")
                return true
            }
            
            // Also check by name, date, and amount (catches duplicates even without seriesId)
            guard let billName = bill.name, let billAmount = bill.amount?.decimalValue else { return false }
            let startOfNextDate = calendar.startOfDay(for: nextDate)
            guard let endOfNextDate = calendar.date(byAdding: .day, value: 1, to: startOfNextDate) else { return false }
            
            let nameDateRequest = NSFetchRequest<Bill>(entityName: "Bill")
            nameDateRequest.predicate = NSPredicate(format: "name == %@ AND dueDate >= %@ AND dueDate < %@",
                                                    billName, startOfNextDate as NSDate, endOfNextDate as NSDate)
            let nameDateBills = try context.fetch(nameDateRequest)
            let matchingBills = nameDateBills.filter { candidate in
                guard candidate != bill, let candidateAmount = candidate.amount?.decimalValue else { return false }
                let amountMatches = DuplicateBillGuard.amountsMatch(candidateAmount, billAmount)
                return amountMatches
            }
            if !matchingBills.isEmpty {
                print("⚠️ Duplicate prevention: Bill with same name, date, and amount already exists: \(billName) on \(nextDate)")
                return true
            }
            
            // Also check pending changes in context (inserted objects)
            let insertedObjects = context.insertedObjects
            let hasPendingDuplicate = insertedObjects.contains { object in
                guard let pendingBill = object as? Bill,
                      pendingBill != bill,
                      let pendingName = pendingBill.name,
                      let pendingDue = pendingBill.dueDate,
                      let pendingAmount = pendingBill.amount?.decimalValue else { return false }
                
                // Check if it matches by seriesId and date, or by name/date/amount
                let matchesBySeries = pendingBill.seriesId == seriesId && calendar.isDate(pendingDue, inSameDayAs: nextDate)
                let matchesByNameDateAmount = pendingName == billName &&
                                            calendar.isDate(pendingDue, inSameDayAs: nextDate) &&
                                            DuplicateBillGuard.amountsMatch(pendingAmount, billAmount)
                
                return matchesBySeries || matchesByNameDateAmount
            }
            if hasPendingDuplicate {
                print("⚠️ Duplicate prevention: Pending bill already being created for \(billName) on \(nextDate)")
                return true
            }
        } catch {
            print("❌ Error checking for duplicates: \(error)")
            return false
        }
        
        // Mark this bill as being created BEFORE creating it
        pendingRecurringBills.insert(pendingKey)
        
        let nextBill = Bill(context: context)
        nextBill.id = UUID()
        nextBill.name = bill.name
        nextBill.amount = bill.amount
        nextBill.dueDate = nextDate
        nextBill.notes = bill.notes
        nextBill.recurrenceType = bill.recurrenceType
        nextBill.recurrenceInterval = bill.recurrenceInterval
        nextBill.autoPay = bill.autoPay
        nextBill.isPaid = false
        nextBill.seriesId = seriesId
        nextBill.createdAt = Date()
        CloudLocalChange.markUnsynced(nextBill)
        nextBill.paymentCard = bill.paymentCard
        nextBill.account = bill.account
        nextBill.category = bill.category
        nextBill.trackInBitcoinFlag = bill.trackInBitcoinFlag
        
        if stagingDeletion {
            stagedSuccessors.append(nextBill)
            pendingRecurringBills.remove(pendingKey)
            return true
        }

        // Save immediately to prevent duplicates from multiple calls
        do {
            try context.save()
            notificationManager.scheduleNotification(for: nextBill)
            print("✅ Created next recurring bill: \(bill.name ?? "Unknown") for \(nextDate)")
            pendingRecurringBills.remove(pendingKey)
            return true
        } catch {
            print("❌ Error saving next recurring bill: \(error)")
            context.delete(nextBill)
            if let id = nextBill.id { CloudDirtySet.clear(id) }
            pendingRecurringBills.remove(pendingKey)
            return false
        }
    }
    
    private func removeUpcomingBill(for bill: Bill) {
        guard let recurrenceType = bill.recurrenceType, recurrenceType != "none",
              let seriesId = bill.seriesId,
              let dueDate = bill.dueDate else { return }

        let state = BillDeletionStore.snapshot(context)
        let interval = Int(max(bill.recurrenceInterval, 1))
        var nextDate = RecurrenceCalculator.nextDate(from: dueDate, type: recurrenceType, interval: interval)
        while let reason = state.seriesBlock(billID: nil, seriesID: seriesId, day: BillDeletionStore.day(nextDate)) {
            if reason == .ended { return }
            let following = RecurrenceCalculator.nextDate(from: nextDate, type: recurrenceType, interval: interval)
            guard following > nextDate else { return }
            nextDate = following
        }
        let calendar = Calendar.current

        do {
            let request = NSFetchRequest<Bill>(entityName: "Bill")
            request.predicate = NSPredicate(format: "seriesId == %@", seriesId as CVarArg)
            request.sortDescriptors = [NSSortDescriptor(keyPath: \Bill.dueDate, ascending: true)]
            let seriesBills = try context.fetch(request)
            if let upcoming = seriesBills.first(where: { candidate in
                guard candidate != bill, !candidate.isDeleted, let candidateDue = candidate.dueDate else { return false }
                return !candidate.isPaid && calendar.isDate(candidateDue, inSameDayAs: nextDate)
            }) {
                stageInternalBillRemoval(upcoming)
                if let id = upcoming.id {
                    pendingInternalRemovals.append(id)
                }
            }
        } catch {
            print("Error removing upcoming bill: \(error)")
        }
    }

    private func applyUpdateToFutureBills(from bill: Bill,
                                          amount: Decimal,
                                          notes: String,
                                          autoPay: Bool,
                                          recurrenceType: String,
                                          recurrenceInterval: Int,
                                          originalDueDate: Date?,
                                          previousRecurrenceType: String,
                                          paymentCard: String?,
                                          account: Account?,
                                          category: String?,
                                          trackInBitcoin: Bool) {
        guard let seriesId = bill.seriesId else { return }
        
        do {
            let request = NSFetchRequest<Bill>(entityName: "Bill")
            request.predicate = NSPredicate(format: "seriesId == %@", seriesId as CVarArg)
            request.sortDescriptors = [NSSortDescriptor(keyPath: \Bill.dueDate, ascending: true)]
            let seriesBills = try context.fetch(request)
            let baseDay = BillDeletionStore.day(originalDueDate ?? bill.dueDate)
            let futureBills = seriesBills.filter { candidate in
                guard candidate != bill, !candidate.isDeleted, !candidate.isPaid else { return false }
                guard let baseDay, let candidateDay = BillDeletionStore.day(candidate.dueDate) else { return true }
                return candidateDay >= baseDay
            }

            if recurrenceType == "none" {
                return
            }

            for futureBill in futureBills {
                futureBill.name = bill.name
                futureBill.amount = NSDecimalNumber(decimal: amount)
                futureBill.notes = notes
                futureBill.autoPay = autoPay
                futureBill.recurrenceType = recurrenceType
                futureBill.recurrenceInterval = Int16(max(recurrenceInterval, 1))
                futureBill.updatedAt = Date()
                futureBill.account = account
                futureBill.paymentCard = paymentCard
                futureBill.category = category
                futureBill.trackInBitcoinFlag = trackInBitcoin
                
                if let originalDueDate,
                   let newBaseDate = bill.dueDate,
                   let futureDue = futureBill.dueDate {
                    let interval = futureDue.timeIntervalSince(originalDueDate)
                    futureBill.dueDate = newBaseDate.addingTimeInterval(interval)
                }
                
                notificationManager.cancelNotification(for: futureBill)
                if !futureBill.isPaid {
                    notificationManager.scheduleNotification(for: futureBill)
                }
            }
        } catch {
            print("Error updating future bills: \(error)")
        }
    }
    
    private func getNextRecurrenceDate(from date: Date, type: String, interval: Int) -> Date {
        RecurrenceCalculator.nextDate(from: date, type: type, interval: interval)
    }
    
    // MARK: - Delete Recurring Series
    @discardableResult
    func deleteRecurringBillAndFuture(_ bill: Bill) -> Bool {
        guard isAvailable(bill) else { return false }
        let recurrence = bill.recurrenceType ?? "none"
        guard recurrence != "none" else {
            return deleteBill(bill)
        }

        return performDeletionTransaction {
            guard let cutoff = BillDeletionStore.day(bill.dueDate) else {
                throw BillDeletionError.missingDate
            }
            var legacy: [Bill] = []
            if bill.seriesId == nil {
                legacy = assignSharedSeriesToMatchingOrphans(of: bill)
            }
            if bill.id == nil { bill.id = UUID() }
            let seriesId = bill.seriesId ?? bill.id ?? UUID()
            bill.seriesId = seriesId
            for orphan in stopOrphanRegeneration(of: bill, seriesId: seriesId) {
                legacy.append(orphan)
            }

            try stageSeriesMarkers(for: bill, type: .endSeries, legacy: legacy)

            let request = NSFetchRequest<Bill>(entityName: "Bill")
            request.predicate = NSPredicate(format: "seriesId == %@", seriesId as CVarArg)
            let seriesBills = try context.fetch(request)
            var deleted: [Bill] = []

            for candidate in seriesBills where !candidate.isDeleted {
                let candidateDay = BillDeletionStore.day(candidate.dueDate)
                let isThisOrLater = candidate == bill || (candidateDay.map { $0 >= cutoff } ?? false)
                if isThisOrLater && !candidate.isPaid {
                    try stageBillDeletion(candidate)
                    deleted.append(candidate)
                } else {
                    candidate.recurrenceType = "none"
                    candidate.recurrenceInterval = 0
                    CloudLocalChange.markUnsynced(candidate)
                }
            }
            return deleted
        }
    }

    // MARK: - Remove Duplicate Bills
    func removeDuplicateBills() {
        if awaitingInitialDeletionSync { return }
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \Bill.dueDate, ascending: true)]
        
        do {
            let allBills = try context.fetch(request)
            let calendar = Calendar.current
            var seenBills: [String: [Bill]] = [:]
            
            // Group bills by name, due date, and amount (more comprehensive duplicate detection)
            for bill in allBills {
                guard let name = bill.name,
                      let dueDate = bill.dueDate,
                      let amount = bill.amount?.decimalValue else { continue }
                
                let dateKey = calendar.startOfDay(for: dueDate).timeIntervalSince1970
                let amountKey = String(describing: amount)
                
                // Create key from name, date, and amount (catches duplicates even without seriesId)
                let key = "\(name)-\(dateKey)-\(amountKey)"
                
                if seenBills[key] == nil {
                    seenBills[key] = []
                }
                seenBills[key]?.append(bill)
            }
            
            // Remove duplicates, keeping the oldest one
            var removedCount = 0
            var removedIDs: [UUID] = []
            for (_, bills) in seenBills where bills.count > 1 {
                for bill in duplicateRowsToRemove(from: bills) {
                    print("🗑️ Removing duplicate bill: \(bill.name ?? "Unknown") - \(bill.dueDate?.formatted() ?? "No date")")
                    stageInternalBillRemoval(bill)
                    if let id = bill.id { removedIDs.append(id) }
                    removedCount += 1
                }
            }
            
            if removedCount > 0 {
                do {
                    try context.save()
                    finishInternalBillRemovals(removedIDs)
                    print("✅ Removed \(removedCount) duplicate bills")
                    fetchBills() // Refresh the list
                } catch {
                    context.rollback()
                    deletionError = "Could not remove duplicate bills. \(error.localizedDescription)"
                    print("❌ Error saving after removing duplicates: \(error)")
                }
            } else {
                print("✅ No duplicate bills found")
            }
        } catch {
            print("❌ Error removing duplicate bills: \(error)")
        }
    }
    
    // MARK: - Clear All Data
    func clearAllBills() -> (success: Bool, message: String) {
        do {
            // Fetch all bills
            let request = NSFetchRequest<Bill>(entityName: "Bill")
            let allBills = try context.fetch(request)
            
            // Cancel all notifications first
            for bill in allBills {
                notificationManager.cancelNotification(for: bill)
            }
            
            // Delete all bills individually (works better with CloudKit)
            var removedIDs: [UUID] = []
            for bill in allBills {
                stageInternalBillRemoval(bill)
                if let id = bill.id { removedIDs.append(id) }
            }

            // Save context
            try context.save()
            finishInternalBillRemovals(removedIDs)
            fetchBills()
            
            return (true, "All bills cleared successfully")
        } catch {
            return (false, "Error clearing bills: \(error.localizedDescription)")
        }
    }
    
    // MARK: - Comprehensive Cleanup (for user-initiated cleanup)
    /// Keeps paid history and separate series. Among equivalent rows, keeps the oldest.
    private func duplicateRowsToRemove(from bills: [Bill]) -> [Bill] {
        let sorted = bills.sorted {
            if $0.isPaid != $1.isPaid { return $0.isPaid }
            return ($0.createdAt ?? Date.distantPast) < ($1.createdAt ?? Date.distantPast)
        }
        var kept: [Bill] = []
        var removed: [Bill] = []
        for bill in sorted {
            let duplicate = kept.contains { other in
                if let a = other.seriesId, let b = bill.seriesId { return a == b }
                return true
            }
            if duplicate && !bill.isPaid {
                removed.append(bill)
            } else {
                kept.append(bill)
            }
        }
        return removed
    }

    func performComprehensiveCleanup() -> (duplicatesRemoved: Int, message: String) {
        var totalRemoved = 0
        var removedIDs: [UUID] = []
        
        // Refresh context to see all current bills
        context.refreshAllObjects()
        
        // Remove duplicates using improved detection
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \Bill.dueDate, ascending: true)]
        
        do {
            let allBills = try context.fetch(request)
            let calendar = Calendar.current
            var seenBills: [String: [Bill]] = [:]
            
            print("🔍 Checking \(allBills.count) bills for duplicates...")
            
            // Group bills by name, due date, and amount (more comprehensive)
            for bill in allBills {
                guard let name = bill.name,
                      let dueDate = bill.dueDate,
                      let amount = bill.amount?.decimalValue else { continue }
                
                let dateKey = calendar.startOfDay(for: dueDate).timeIntervalSince1970
                // Use a normalized amount string to handle precision issues
                let amountKey = NSDecimalNumber(decimal: amount).stringValue
                let key = "\(name)-\(dateKey)-\(amountKey)"
                
                if seenBills[key] == nil {
                    seenBills[key] = []
                }
                seenBills[key]?.append(bill)
            }
            
            // Remove duplicates, keeping the oldest one
            for (_, bills) in seenBills where bills.count > 1 {
                print("⚠️ Found \(bills.count) duplicate bills for: \(bills.first?.name ?? "Unknown")")
                for bill in duplicateRowsToRemove(from: bills) {
                    print("🗑️ Removing duplicate: \(bill.name ?? "Unknown") - \(bill.dueDate?.formatted() ?? "No date")")
                    stageInternalBillRemoval(bill)
                    if let id = bill.id { removedIDs.append(id) }
                    totalRemoved += 1
                }
            }
            
            if totalRemoved > 0 {
                try context.save()
                finishInternalBillRemovals(removedIDs)
                print("✅ Cleanup complete: Removed \(totalRemoved) duplicate bills")
                fetchBills()
            } else {
                print("✅ No duplicates found in \(allBills.count) bills")
            }
            
            return (totalRemoved, totalRemoved > 0 ? "Removed \(totalRemoved) duplicate bills" : "No duplicates found")
        } catch {
            print("❌ Error during cleanup: \(error)")
            if !removedIDs.isEmpty && context.hasChanges {
                context.rollback()
            }
            return (0, "Error during cleanup: \(error.localizedDescription)")
        }
    }
    
    // MARK: - Helper Methods
    private func processAutoPayBills(sourceBills: [Bill]) {
        let calendar = Calendar.current
        let now = Date()
        
        let autoPayBills: [Bill] = sourceBills.compactMap { bill in
            let processingDate = businessDayCalculator.processingDate(for: bill, businessDaysBefore: 3)
            let isSkipped = AutoPaySkipStore.isSkipped(billId: bill.id, dueDate: bill.dueDate)
            guard AutoPayProcessing.shouldProcess(
                autoPay: bill.autoPay,
                isPaid: bill.isPaid,
                hasAccount: bill.account != nil,
                createdAt: bill.createdAt,
                processingDate: processingDate,
                isSkipped: isSkipped,
                now: now,
                calendar: calendar
            ) else {
                if bill.autoPay, !bill.isPaid, isSkipped {
                    print("⏸️ Skipping auto-pay for \(bill.name ?? "Bill") – unpaid override for this due date")
                } else if bill.autoPay, !bill.isPaid, bill.account == nil {
                    print("Skipping auto-pay for \(bill.name ?? "Bill") – no debt account linked.")
                } else if bill.autoPay, !bill.isPaid, let createdAt = bill.createdAt, now.timeIntervalSince(createdAt) < AutoPayProcessing.newBillGracePeriod {
                    print("⏸️ Skipping auto-pay for newly created bill: \(bill.name ?? "Bill") (created \(String(format: "%.1f", now.timeIntervalSince(createdAt)))s ago)")
                }
                return nil
            }
            return bill
        }
        
        guard !autoPayBills.isEmpty else { return }
        
        isProcessingAutoPay = true
        defer { isProcessingAutoPay = false }
        
        for bill in autoPayBills {
            if billsBeingToggled.contains(bill.objectID) {
                continue
            }
            if wouldHoldAutoPay(bill) {
                let account = bill.account
                notificationManager.deliverShortfallNotification(
                    for: bill,
                    accountName: account?.name ?? "this account",
                    reserve: account?.reserveBalanceDecimal ?? 0
                )
                continue
            }
            notificationManager.cancelNotification(for: bill)
            notificationManager.deliverAutoPayNotification(for: bill)
            
            // Mark paid and create a pending ledger row. Clearing happens on the account.
            togglePaidStatus(for: bill, viaAutoPay: true)
        }
    }
    
    func isRunningInSimulator() -> Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }
    
    func wouldHoldAutoPay(_ bill: Bill) -> Bool {
        guard let account = bill.account, let accountViewModel else { return false }
        return AutoPayShortfall.wouldHold(
            autoPay: bill.autoPay,
            isPaid: bill.isPaid,
            currencyCode: account.currencyCode,
            currentBalance: accountViewModel.totalBalance(for: account),
            billAmount: bill.amountDecimal,
            feePercentage: account.feePercentageDecimal,
            reserve: account.reserveBalanceDecimal
        )
    }

    private func saveContext() {
        do {
            try context.save()
            invalidateMonthBillsCache()
            // Don't call fetchBills() here - it can trigger processAutoPayBills() which might create duplicates
            // Instead, let the caller decide when to refresh
            accountViewModel?.refreshData()
            updateAppBadge()
        } catch {
            print("Error saving context: \(error)")
        }
    }
    
    // Separate method for saving and refreshing (use when you need to refresh after save)
    private func saveContextAndRefresh() {
        do {
            try context.save()
            fetchBills() // Refresh the list
            accountViewModel?.refreshData()
            updateAppBadge()
        } catch {
            print("Error saving context: \(error)")
        }
    }

    private func syncBillUpsertToCloud(_ bill: Bill) {
        guard let billRepository else { return }
        Task {
            do {
                try await billRepository.upsertBill(bill)
            } catch {
                print("Error syncing bill to cloud: \(error)")
            }
        }
    }

    private func syncPaidStatusToCloud(_ bill: Bill) {
        guard let billRepository, let billID = bill.id else { return }
        Task {
            do {
                try await billRepository.setPaidStatus(for: billID, isPaid: bill.isPaid)
            } catch {
                print("Error syncing bill paid status: \(error)")
            }
        }
    }

    private func syncBillDeletionToCloud(id: UUID) {
        guard let billRepository else { return }
        Task {
            do {
                try await billRepository.deleteBill(id: id)
            } catch {
                print("Error deleting cloud bill: \(error)")
            }
        }
    }
    
    // MARK: - Update App Badge
    func updateAppBadge() {
        let calendar = Calendar.current
        let now = Date()
        
        // Count unpaid bills that are due today or overdue
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.predicate = NSPredicate(format: "isPaid == NO")
        
        do {
            let unpaidBills = try context.fetch(request)
            let dueOrOverdueCount = unpaidBills.filter { bill in
                guard let dueDate = bill.dueDate else { return false }
                let dueStart = calendar.startOfDay(for: dueDate)
                let todayStart = calendar.startOfDay(for: now)
                return dueStart <= todayStart
            }.count
            
            DispatchQueue.main.async {
                UNUserNotificationCenter.current().setBadgeCount(dueOrOverdueCount) { error in
                    if let error = error {
                        print("Error setting badge count: \(error.localizedDescription)")
                    }
                }
            }
        } catch {
            print("Error updating badge: \(error)")
            DispatchQueue.main.async {
                UNUserNotificationCenter.current().setBadgeCount(0) { error in
                    if let error = error {
                        print("Error resetting badge count: \(error.localizedDescription)")
                    }
                }
            }
        }
    }
}

// MARK: - Business Day Calculator
private struct BusinessDayCalculator {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        return calendar
    }()
    
    private var holidaysCache: [Int: Set<Date>] = [:]
    private let lock = NSLock()
    
    mutating func processingDate(for bill: Bill, businessDaysBefore days: Int) -> Date? {
        guard let dueDate = bill.dueDate else { return nil }
        let dueStart = calendar.startOfDay(for: dueDate)
        return subtractBusinessDays(from: dueStart, count: days)
    }
    
    mutating func subtractBusinessDays(from date: Date, count: Int) -> Date {
        guard count > 0 else { return date }
        var remaining = count
        var candidate = date
        
        while remaining > 0 {
            guard let previous = calendar.date(byAdding: .day, value: -1, to: candidate) else {
                break
            }
            candidate = previous
            if isBusinessDay(candidate) {
                remaining -= 1
            }
        }
        
        return candidate
    }
    
    mutating func isBusinessDay(_ date: Date) -> Bool {
        if calendar.isDateInWeekend(date) { return false }
        return !isHoliday(date)
    }
    
    private mutating func isHoliday(_ date: Date) -> Bool {
        let normalized = calendar.startOfDay(for: date)
        let year = calendar.component(.year, from: normalized)
        
        if holidays(for: year).contains(normalized) { return true }
        if holidays(for: year - 1).contains(normalized) { return true }
        if holidays(for: year + 1).contains(normalized) { return true }
        
        return false
    }
    
    private mutating func holidays(for year: Int) -> Set<Date> {
        if let cached = holidaysCache[year] {
            return cached
        }
        
        var holidays: Set<Date> = []
        
        func addObserved(month: Int, day: Int, year: Int) {
            var components = DateComponents()
            components.year = year
            components.month = month
            components.day = day
            guard let rawDate = calendar.date(from: components) else { return }
            let normalized = calendar.startOfDay(for: rawDate)
            holidays.insert(normalized)
            
            if calendar.isDateInWeekend(normalized) {
                let weekday = calendar.component(.weekday, from: normalized)
                if weekday == 7, let observed = calendar.date(byAdding: .day, value: -1, to: normalized) {
                    holidays.insert(calendar.startOfDay(for: observed))
                } else if weekday == 1, let observed = calendar.date(byAdding: .day, value: 1, to: normalized) {
                    holidays.insert(calendar.startOfDay(for: observed))
                }
            }
        }
        
        func nthWeekday(of month: Int, weekday: Int, occurrence: Int, year: Int) -> Date? {
            var components = DateComponents()
            components.year = year
            components.month = month
            components.weekday = weekday
            components.weekdayOrdinal = occurrence
            return calendar.date(from: components).map { calendar.startOfDay(for: $0) }
        }
        
        func lastWeekday(of month: Int, weekday: Int, year: Int) -> Date? {
            var components = DateComponents()
            components.year = year
            components.month = month + 1
            components.day = 0
            guard let endOfMonth = calendar.date(from: components) else { return nil }
            var current = calendar.startOfDay(for: endOfMonth)
            while calendar.component(.weekday, from: current) != weekday {
                guard let previous = calendar.date(byAdding: .day, value: -1, to: current) else { break }
                current = previous
            }
            return current
        }
        
        addObserved(month: 1, day: 1, year: year)
        if let mlkDay = nthWeekday(of: 1, weekday: 2, occurrence: 3, year: year) { holidays.insert(mlkDay) }
        if let presidentsDay = nthWeekday(of: 2, weekday: 2, occurrence: 3, year: year) { holidays.insert(presidentsDay) }
        if let memorialDay = lastWeekday(of: 5, weekday: 2, year: year) { holidays.insert(memorialDay) }
        addObserved(month: 6, day: 19, year: year)
        addObserved(month: 7, day: 4, year: year)
        if let laborDay = nthWeekday(of: 9, weekday: 2, occurrence: 1, year: year) { holidays.insert(laborDay) }
        if let columbusDay = nthWeekday(of: 10, weekday: 2, occurrence: 2, year: year) { holidays.insert(columbusDay) }
        addObserved(month: 11, day: 11, year: year)
        if let thanksgiving = nthWeekday(of: 11, weekday: 5, occurrence: 4, year: year) { holidays.insert(thanksgiving) }
        addObserved(month: 12, day: 25, year: year)
        
        lock.lock()
        holidaysCache[year] = holidays
        lock.unlock()
        
        return holidays
    }
}

