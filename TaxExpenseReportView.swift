import SwiftUI

struct TaxExpenseReportView: View {
    @EnvironmentObject private var reportsViewModel: ReportsViewModel
    @State private var expanded: Set<String> = []
    @State private var shareItem: ShareFileItem?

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
                scheduleSections(report.scheduleC, heading: "Schedule C")
                if !report.untagged.isEmpty {
                    rowSection(title: "Untagged business", rows: report.untagged, total: report.untaggedTotal)
                }
                scheduleSections(report.ownerPaid, heading: "Owner-paid")
            } else {
                ProgressView("Loading…")
            }
        }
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
        .onAppear { reportsViewModel.loadTaxExpenseReport() }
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
