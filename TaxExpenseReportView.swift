import SwiftUI
import CoreData

struct TaxExpenseReportView: View {
    @EnvironmentObject private var reportsViewModel: ReportsViewModel
    @EnvironmentObject private var accountViewModel: AccountViewModel
    @EnvironmentObject private var bitcoinPriceService: BitcoinPriceService
    @EnvironmentObject private var categoryManager: CategoryManager
    @State private var expanded: Set<String> = []
    @State private var shareItem: ShareFileItem?
    @State private var selectedTransaction: LedgerEntrySheetItem?
    @State private var isVisible = false

    var body: some View {
        List {
            if let report = reportsViewModel.taxReport {
                Section {
                    Picker("Year", selection: yearBinding) {
                        ForEach(yearChoices, id: \.self) { year in
                            Text(String(year)).tag(year)
                        }
                    }
                    LabeledContent("Deductible", value: money(report.deductibleTotal))
                    if report.untaggedCount > 0 {
                        Text("\(report.untaggedCount) business expense\(report.untaggedCount == 1 ? "" : "s") still need a tax category.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                profitAndLossSection(report)
                scheduleSections(report.scheduleC, heading: "Schedule C")
                if !report.untagged.isEmpty {
                    rowSection(title: "Untagged business", rows: report.untagged, total: report.untaggedTotal)
                }
                scheduleSections(report.ownerPaid, heading: "Owner-paid")
                salesTaxSection(report)
            } else {
                ProgressView("Loading…")
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .scrollContentBackground(.hidden)
        .background(DashboardBackground())
        .navigationTitle("Tax Expense Report")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Export Tax CSV") { exportCSV() }
                    .disabled(reportsViewModel.taxReport == nil)
            }
        }
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(activityItems: item.activityItems) {
                if let url = item.url { try? FileManager.default.removeItem(at: url) }
                shareItem = nil
            }
        }
        .sheet(item: $selectedTransaction, onDismiss: {
            reportsViewModel.loadTaxExpenseReport()
        }) { item in
            TransactionEditorSheet(entry: item.entry)
                .environmentObject(accountViewModel)
                .environmentObject(bitcoinPriceService)
                .environmentObject(categoryManager)
        }
        .onAppear {
            isVisible = true
            reportsViewModel.loadTaxExpenseReport()
        }
        .onDisappear { isVisible = false }
        .onReceive(NotificationCenter.default.publisher(for: .cloudSyncDidApplyRemoteChanges)) { _ in
            if (isVisible || selectedTransaction != nil), reportsViewModel.taxReport != nil {
                reportsViewModel.loadTaxExpenseReport()
            }
        }
    }

    private func profitAndLossSection(_ report: TaxExpenseReport) -> some View {
        Section("Profit & Loss") {
            DisclosureGroup(isExpanded: expandedBinding("profit-and-loss")) {
                if report.incomeRows.isEmpty {
                    Text("No business income for this year.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(report.incomeRows) { row in
                        taxRow(row)
                    }
                }
            } label: {
                VStack(spacing: 10) {
                    LabeledContent("Gross income", value: money(report.grossIncome))
                    LabeledContent("Deductible expenses", value: money(report.deductibleTotal))
                    if report.untaggedTotal > 0 {
                        LabeledContent("Untagged business", value: money(report.untaggedTotal))
                    }
                    Divider()
                    LabeledContent("Net profit", value: money(report.netProfit))
                        .fontWeight(.semibold)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func salesTaxSection(_ report: TaxExpenseReport) -> some View {
        let quarters = ["Q1 (Jan–Mar)", "Q2 (Apr–Jun)", "Q3 (Jul–Sep)", "Q4 (Oct–Dec)"]
        return Section {
            ForEach(report.salesTaxQuarters.indices, id: \.self) { index in
                LabeledContent(quarters[index], value: money(report.salesTaxQuarters[index]))
            }
            LabeledContent("Year total", value: money(report.salesTaxTotal))
                .fontWeight(.semibold)
            if !report.salesTaxResaleRows.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Possible resale exemption")
                        .font(.subheadline.weight(.semibold))
                    Text("Business COGS / Parts with sales tax is usually exempt under MN ST3.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(report.salesTaxResaleRows) { row in
                    Button {
                        openEditor(row.objectID)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(row.title)
                                Spacer()
                                Text(money(row.tax))
                            }
                            Text("\(row.accountName) · \(row.date.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Text("Business sales tax paid")
        }
    }

    private var yearBinding: Binding<Int> {
        Binding(
            get: { reportsViewModel.taxYear },
            set: { reportsViewModel.setTaxYear($0) }
        )
    }

    private var yearChoices: [Int] {
        let current = Calendar.current.component(.year, from: Date())
        return Array((current - 5)...current).reversed()
    }

    @ViewBuilder
    private func scheduleSections(_ sections: [TaxCategorySection], heading: String) -> some View {
        if !sections.isEmpty {
            Section(heading) {
                ForEach(sections) { section in
                    DisclosureGroup(isExpanded: expandedBinding(section.id)) {
                        ForEach(section.rows) { row in
                            taxRow(row)
                        }
                    } label: {
                        HStack {
                            Text(section.name)
                            Spacer()
                            Text(money(section.deductible))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func rowSection(title: String, rows: [TaxExpenseRow], total: Decimal) -> some View {
        Section(title) {
            LabeledContent("Total", value: money(total))
            ForEach(rows) { row in
                taxRow(row)
            }
        }
    }

    private func taxRow(_ row: TaxExpenseRow) -> some View {
        Button {
            openEditor(row.objectID)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(row.merchant.isEmpty ? row.title : row.merchant)
                    Spacer()
                    Text(money(row.amount))
                }
                Text("\(row.accountName) · \(row.date.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !row.receiptNote.isEmpty {
                    Text(row.receiptNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func openEditor(_ objectID: NSManagedObjectID) {
        guard let entry = reportsViewModel.taxReportEntry(for: objectID) else {
            reportsViewModel.loadTaxExpenseReport()
            return
        }
        selectedTransaction = LedgerEntrySheetItem(entry)
    }

    private func expandedBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(id) },
            set: { isExpanded in
                if isExpanded { expanded.insert(id) } else { expanded.remove(id) }
            }
        )
    }

    private func exportCSV() {
        guard let report = reportsViewModel.taxReport else { return }
        let csv = reportsViewModel.taxCSV(report)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Tax Expenses \(report.year).csv")
        do {
            try csv.data(using: .utf8)?.write(to: url)
            shareItem = ShareFileItem(url: url)
        } catch {
            reportsViewModel.errorMessage = error.localizedDescription
        }
    }

    private func money(_ amount: Decimal) -> String {
        amount.formatted(.currency(code: "USD"))
    }
}
