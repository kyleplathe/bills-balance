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

/// Series ids the user ended with "this and future". Later fetches must not mint new occurrences.
enum RecurringSeriesStop {
    private static let key = "bills.endedSeriesIDs"

    static func end(_ seriesId: UUID) {
        var ids = Set(stored)
        ids.insert(seriesId.uuidString.lowercased())
        UserDefaults.standard.set(Array(ids), forKey: key)
    }

    static func isEnded(_ seriesId: UUID?) -> Bool {
        guard let seriesId else { return false }
        return stored.contains(seriesId.uuidString.lowercased())
    }

    static func clear(_ seriesId: UUID) {
        var ids = Set(stored)
        ids.remove(seriesId.uuidString.lowercased())
        UserDefaults.standard.set(Array(ids), forKey: key)
    }

    private static var stored: [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }
}

@MainActor
class BillViewModel: ObservableObject {
    @Published var bills: [Bill] = []
    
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

    init(context: NSManagedObjectContext,
         notificationManager: NotificationManager = NotificationManager(),
         accountViewModel: AccountViewModel? = nil,
         billRepository: BillRepository? = nil) {
        self.context = context
        self.notificationManager = notificationManager
        self.accountViewModel = accountViewModel
        self.billRepository = billRepository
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
            ensureUpcomingOccurrences(from: fetched)
            let afterEnsure = try context.fetch(request)
            backfillBitcoinTracking(in: afterEnsure)
            let visible = filterVisibleBills(from: afterEnsure)
            bills = visible
            
            // Skip auto-pay if explicitly requested, or if we're in a skip window (e.g., during import)
            let shouldSkipAutoPay = skipAutoPay || (skipAutoPayUntil != nil && Date() < skipAutoPayUntil!)
            
            if !isProcessingAutoPay && !shouldSkipAutoPay {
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
        
        bill.name = name
        bill.amount = NSDecimalNumber(decimal: amount)
        bill.dueDate = dueDate
        bill.notes = notes
        bill.recurrenceType = recurrenceType
        bill.recurrenceInterval = recurrenceType == "none" ? 0 : Int16(max(recurrenceInterval, 1))
        bill.autoPay = autoPay
        bill.updatedAt = Date()
        bill.seriesId = recurrenceType == "none" ? nil : (bill.seriesId ?? UUID())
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
        } else if recurrenceType == "none" && previousRecurrenceType != "none" {
            removeFutureBills(for: bill)
        }
        
        saveContext()
        syncBillUpsertToCloud(bill)
    }
    
    // MARK: - Delete Bill
    func deleteBill(_ bill: Bill) {
        switch stageBillDeletion(bill) {
        case .missing:
            return
        case .removed(let id):
        saveContext()
        if let id {
            syncBillDeletionToCloud(id: id)
        }
        CloudLocalChange.enqueuePush()
    }
    }

    /// Skips a single recurring occurrence. Creates the following occurrence first when deleting
    /// this one would leave the series with nothing unpaid, so fetch cannot recreate the same date.
    func deleteBillOccurrenceOnly(_ bill: Bill) {
        guard (bill.recurrenceType ?? "none") != "none" else {
            deleteBill(bill)
            return
        }

        let wasOrphan = bill.seriesId == nil
        if wasOrphan {
            assignSharedSeriesToMatchingOrphans(of: bill)
        }

        let isLatestUnpaid = !bill.isPaid && !hasLaterUnpaidOccurrence(than: bill)
        let orphanWouldRegenerate = wasOrphan && bill.isPaid && wouldRegenerateDeletedDate(bill)
        if isLatestUnpaid || orphanWouldRegenerate {
            guard generateNextRecurringBill(from: bill) else {
                saveContext()
                refreshVisibleBillsFromStore()
                return
            }
        }

        deleteBill(bill)
        refreshVisibleBillsFromStore()
    }

    private enum StagedBillDeletion {
        case missing
        case removed(UUID?)
    }

    /// Cancels notifications, queues cloud deletes, and deletes the bill in the context without saving.
    private func stageBillDeletion(_ bill: Bill) -> StagedBillDeletion {
        let target: Bill
        if bill.objectID.isTemporaryID {
            target = bill
        } else {
            guard let existing = try? context.existingObject(with: bill.objectID) as? Bill else {
                print("⚠️ Could not find bill to delete with objectID: \(bill.objectID)")
                return .missing
            }
            target = existing
        }

        notificationManager.cancelNotification(for: target)
        let deletedID = target.id
        let shouldSync = !target.objectID.isTemporaryID
        if accountViewModel == nil {
            for entry in linkedLedgerEntries(for: target) {
                if let id = entry.id {
                    CloudDeletionQueue.record(entity: "ledger_entry", id: id)
                }
            }
        } else {
            accountViewModel?.removeLedgerEntries(for: target)
        }
        if let deletedID {
            CloudDeletionQueue.record(entity: "bill", id: deletedID)
        }
        context.delete(target)
        return .removed(shouldSync ? deletedID : nil)
    }

    private func linkedLedgerEntries(for bill: Bill) -> [LedgerEntry] {
        if let set = bill.ledgerEntries as? Set<LedgerEntry> {
            return Array(set)
        }
        if let set = bill.ledgerEntries {
            return set.compactMap { $0 as? LedgerEntry }
        }
        return []
    }

    /// Paid recurring bills with no seriesId are regenerated independently. Give matching orphans one series
    /// so deleting an occurrence cannot be recreated from a leftover paid row.
    private func assignSharedSeriesToMatchingOrphans(of bill: Bill) {
        let seriesId = bill.seriesId ?? UUID()
        bill.seriesId = seriesId
        guard let name = bill.name,
              let amount = bill.amount?.decimalValue,
              let type = bill.recurrenceType,
              type != "none" else { return }

        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.predicate = NSPredicate(format: "seriesId == nil AND name == %@ AND recurrenceType == %@", name, type)
        let orphans = (try? context.fetch(request)) ?? []
        for orphan in orphans where orphan.objectID != bill.objectID {
            guard let orphanAmount = orphan.amount?.decimalValue,
                  DuplicateBillGuard.amountsMatch(orphanAmount, amount) else { continue }
            orphan.seriesId = seriesId
            orphan.updatedAt = Date()
        }
    }

    private func hasLaterUnpaidOccurrence(than bill: Bill) -> Bool {
        guard let seriesId = bill.seriesId, let due = bill.dueDate else { return false }
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: due)
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.predicate = NSPredicate(format: "seriesId == %@ AND isPaid == NO", seriesId as CVarArg)
        let unpaid = (try? context.fetch(request)) ?? []
        return unpaid.contains { other in
            guard other.objectID != bill.objectID, let otherDue = other.dueDate else { return false }
            return calendar.startOfDay(for: otherDue) > day
        }
    }

    private func wouldRegenerateDeletedDate(_ bill: Bill) -> Bool {
        guard let seriesId = bill.seriesId, let due = bill.dueDate else { return false }
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.predicate = NSPredicate(format: "seriesId == %@", seriesId as CVarArg)
        let series = (try? context.fetch(request)) ?? []
        let remaining = series.filter { $0.objectID != bill.objectID }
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

    private func endRecurrence(on bill: Bill) {
        bill.recurrenceType = "none"
        bill.recurrenceInterval = 0
        CloudLocalChange.markUnsynced(bill)
        saveContext()
        syncBillUpsertToCloud(bill)
        refreshVisibleBillsFromStore()
        CloudLocalChange.enqueuePush()
    }

    private func queueBillDeletion(_ bill: Bill) {
        if let id = bill.id {
            CloudDeletionQueue.record(entity: "bill", id: id)
        }
    }

    /// Paid rows with no series id are what `ensureUpcomingOccurrences` uses to mint the next Affirm-style bill.
    private func stopOrphanRegeneration(name: String?, amount: Decimal?) {
        guard let name, let amount else { return }
        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.predicate = NSPredicate(format: "name == %@ AND seriesId == nil AND recurrenceType != %@", name, "none")
        let orphans = (try? context.fetch(request)) ?? []
        for orphan in orphans {
            guard let orphanAmount = orphan.amount?.decimalValue,
                  DuplicateBillGuard.amountsMatch(orphanAmount, amount) else { continue }
            orphan.recurrenceType = "none"
            orphan.recurrenceInterval = 0
            CloudLocalChange.markUnsynced(orphan)
        }
    }
    
    // MARK: - Toggle Paid Status
    func togglePaidStatus(for bill: Bill, viaAutoPay: Bool = false, satsAmount: Decimal? = nil) {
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
            refreshVisibleBillsFromStore()
        } catch {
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

        for bill in source {
            guard let type = bill.recurrenceType, type != "none" else { continue }
            guard let seriesId = bill.seriesId else {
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
    private func generateNextRecurringBill(from bill: Bill) -> Bool {
        guard let recurrenceType = bill.recurrenceType, recurrenceType != "none",
              let dueDate = bill.dueDate else { return false }
        if RecurringSeriesStop.isEnded(bill.seriesId) { return false }
        
        if bill.seriesId == nil {
            bill.seriesId = UUID()
        }
        guard let seriesId = bill.seriesId else { return false }
        
        let nextDate = RecurrenceCalculator.nextDate(from: dueDate, type: recurrenceType, interval: Int(max(bill.recurrenceInterval, 1)))
        let calendar = Calendar.current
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
        
        notificationManager.scheduleNotification(for: nextBill)
        
        // Save immediately to prevent duplicates from multiple calls
        do {
            try context.save()
            print("✅ Created next recurring bill: \(bill.name ?? "Unknown") for \(nextDate)")
            pendingRecurringBills.remove(pendingKey)
            return true
        } catch {
            print("❌ Error saving next recurring bill: \(error)")
            pendingRecurringBills.remove(pendingKey)
            return false
        }
    }
    
    private func removeUpcomingBill(for bill: Bill) {
        guard let recurrenceType = bill.recurrenceType, recurrenceType != "none",
              let seriesId = bill.seriesId,
              let dueDate = bill.dueDate else { return }
        
        let nextDate = RecurrenceCalculator.nextDate(from: dueDate, type: recurrenceType, interval: Int(max(bill.recurrenceInterval, 1)))
        let calendar = Calendar.current
        
        do {
            let request = NSFetchRequest<Bill>(entityName: "Bill")
            request.predicate = NSPredicate(format: "seriesId == %@", seriesId as CVarArg)
            request.sortDescriptors = [NSSortDescriptor(keyPath: \Bill.dueDate, ascending: true)]
            let seriesBills = try context.fetch(request)
            if let upcoming = seriesBills.first(where: { candidate in
                guard candidate != bill, let candidateDue = candidate.dueDate else { return false }
                return !candidate.isPaid && calendar.isDate(candidateDue, inSameDayAs: nextDate)
            }) {
                notificationManager.cancelNotification(for: upcoming)
                queueBillDeletion(upcoming)
                context.delete(upcoming)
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
            let futureBills = seriesBills.filter { $0 != bill }
            
            if recurrenceType == "none" {
                for futureBill in futureBills {
                    notificationManager.cancelNotification(for: futureBill)
                    queueBillDeletion(futureBill)
                    context.delete(futureBill)
                }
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
    
    private func removeFutureBills(for bill: Bill) {
        guard let seriesId = bill.seriesId else { return }
        do {
            let request = NSFetchRequest<Bill>(entityName: "Bill")
            request.predicate = NSPredicate(format: "seriesId == %@", seriesId as CVarArg)
            let seriesBills = try context.fetch(request)
            for futureBill in seriesBills where futureBill != bill {
                notificationManager.cancelNotification(for: futureBill)
                queueBillDeletion(futureBill)
                context.delete(futureBill)
            }
        } catch {
            print("Error removing future bills: \(error)")
        }
    }
    
    private func getNextRecurrenceDate(from date: Date, type: String, interval: Int) -> Date {
        RecurrenceCalculator.nextDate(from: date, type: type, interval: interval)
    }
    
    // MARK: - Delete Recurring Series
    func deleteRecurringBillAndFuture(_ bill: Bill) {
        let recurrence = bill.recurrenceType ?? "none"
        guard recurrence != "none" else {
            deleteBill(bill)
            return
        }
        guard let seriesId = bill.seriesId else {
            endRecurrence(on: bill)
            stopOrphanRegeneration(name: bill.name, amount: bill.amount?.decimalValue)
            saveContext()
            CloudLocalChange.enqueuePush()
            return
        }
        RecurringSeriesStop.end(seriesId)
        stopOrphanRegeneration(name: bill.name, amount: bill.amount?.decimalValue)

        let request = NSFetchRequest<Bill>(entityName: "Bill")
        request.predicate = NSPredicate(format: "seriesId == %@", seriesId as CVarArg)

        do {
            let seriesBills = try context.fetch(request)
            let calendar = Calendar.current
            let cutoff = bill.dueDate.map { calendar.startOfDay(for: $0) }
            var deletedIDs: [UUID] = []
            var earlier: [Bill] = []

            for candidate in seriesBills {
                let isThisBill = candidate.objectID == bill.objectID
                let isThisOrLater: Bool = {
                    guard let cutoff, let due = candidate.dueDate else { return false }
                    return calendar.startOfDay(for: due) >= cutoff
                }()
                if isThisBill || isThisOrLater {
                    if case .removed(let id) = stageBillDeletion(candidate), let id {
                        deletedIDs.append(id)
                    }
                } else {
                    earlier.append(candidate)
                }
            }

            for kept in earlier {
                kept.recurrenceType = "none"
                kept.recurrenceInterval = 0
                CloudLocalChange.markUnsynced(kept)
            }

            saveContext()
            refreshVisibleBillsFromStore()
            CloudLocalChange.enqueuePush()
            for kept in earlier {
                syncBillUpsertToCloud(kept)
            }
            for id in deletedIDs {
                syncBillDeletionToCloud(id: id)
            }
        } catch {
            print("Error deleting recurring bills: \(error)")
        }
    }
    
    // MARK: - Remove Duplicate Bills
    func removeDuplicateBills() {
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
            for (_, bills) in seenBills where bills.count > 1 {
                // Sort by creation date, keep the oldest
                let sortedBills = bills.sorted { ($0.createdAt ?? Date.distantPast) < ($1.createdAt ?? Date.distantPast) }
                
                // Delete all except the first (oldest) one
                for bill in sortedBills.dropFirst() {
                    print("🗑️ Removing duplicate bill: \(bill.name ?? "Unknown") - \(bill.dueDate?.formatted() ?? "No date")")
                    notificationManager.cancelNotification(for: bill)
                    queueBillDeletion(bill)
                    context.delete(bill)
                    removedCount += 1
                }
            }
            
            if removedCount > 0 {
                do {
                    try context.save()
                    print("✅ Removed \(removedCount) duplicate bills")
                    fetchBills() // Refresh the list
                } catch {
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
            for bill in allBills {
                queueBillDeletion(bill)
                context.delete(bill)
            }
            
            // Save context
            try context.save()
            fetchBills()
            
            return (true, "All bills cleared successfully")
        } catch {
            return (false, "Error clearing bills: \(error.localizedDescription)")
        }
    }
    
    // MARK: - Comprehensive Cleanup (for user-initiated cleanup)
    func performComprehensiveCleanup() -> (duplicatesRemoved: Int, message: String) {
        var totalRemoved = 0
        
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
                let sortedBills = bills.sorted { ($0.createdAt ?? Date.distantPast) < ($1.createdAt ?? Date.distantPast) }
                
                for bill in sortedBills.dropFirst() {
                    print("🗑️ Removing duplicate: \(bill.name ?? "Unknown") - \(bill.dueDate?.formatted() ?? "No date")")
                    notificationManager.cancelNotification(for: bill)
                    queueBillDeletion(bill)
                    context.delete(bill)
                    totalRemoved += 1
                }
            }
            
            if totalRemoved > 0 {
                try context.save()
                print("✅ Cleanup complete: Removed \(totalRemoved) duplicate bills")
                fetchBills()
            } else {
                print("✅ No duplicates found in \(allBills.count) bills")
            }
            
            return (totalRemoved, totalRemoved > 0 ? "Removed \(totalRemoved) duplicate bills" : "No duplicates found")
        } catch {
            print("❌ Error during cleanup: \(error)")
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

