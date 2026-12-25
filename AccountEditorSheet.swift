//
//  AccountEditorSheet.swift
//  BillsAndBalance
//
//  Created on 1/25/26.
//

import SwiftUI
import CoreData

struct AccountEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let account: Account?
    let onSave: (AccountEditorResult) -> Void

    @State private var name: String
    @State private var type: String
    @State private var startingBalance: String
    @State private var isHidden: Bool
    @State private var currency: String
    @State private var btcDisplayFormat: String
    @State private var feePercentage: String
    @State private var reserveBalance: String
    @State private var scope: String
    @State private var institution: String
    @State private var last4: String
    @State private var creditLimit: String
    @State private var statementDay: String
    @State private var paymentDueDay: String
    @State private var aliasesText: String
    @State private var balanceInputFormat: String = "sats"
    @FocusState private var isBalanceFocused: Bool

    let accountTypes = ["checking", "savings", "credit", "cash", "investment", "digital wallet", "real estate", "mortgage", "installment loan"]
    let currencies = ["USD", "BTC"]
    let btcDisplayFormats = ["sats", "bitcoin"]

    private var isBTCWallet: Bool {
        type.lowercased() == "digital wallet" && currency == "BTC"
    }

    private var balanceKind: MoneyKind {
        if isBTCWallet {
            return MoneyFormatting.kindForBTCDisplay(balanceInputFormat)
        }
        return .usd
    }

    private var parsedBalance: Decimal? {
        if startingBalance.trimmingCharacters(in: .whitespaces).isEmpty { return 0 }
        return MoneyFormatting.parse(startingBalance, kind: balanceKind)
    }

    private var parsedFee: Decimal? {
        if feePercentage.trimmingCharacters(in: .whitespaces).isEmpty { return 0 }
        return MoneyFormatting.parse(feePercentage, kind: .percent)
    }

    private var parsedReserve: Decimal? {
        if isBTCWallet { return 0 }
        if reserveBalance.trimmingCharacters(in: .whitespaces).isEmpty { return 0 }
        return MoneyFormatting.parse(reserveBalance, kind: .usd)
    }

    private var canSave: Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, parsedBalance != nil, let fee = parsedFee, parsedReserve != nil else {
            return false
        }
        return fee >= 0 && fee <= 100
    }

    private var detailsFooter: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Account name is required"
        }
        if let fee = parsedFee, fee < 0 || fee > 100 {
            return "Fee percentage must be between 0 and 100"
        }
        if parsedFee == nil {
            return "Enter a valid fee percentage"
        }
        return nil
    }

    private var balanceFooter: String? {
        if parsedBalance == nil {
            return "Enter a valid opening balance"
        }
        return nil
    }

    init(account: Account?, onSave: @escaping (AccountEditorResult) -> Void) {
        self.account = account
        self.onSave = onSave

        if let account {
            _name = State(initialValue: account.name ?? "")
            _type = State(initialValue: Self.editorAccountType(account.type ?? "cash"))
            _isHidden = State(initialValue: account.isHiddenFlag)
            _currency = State(initialValue: account.currencyCode)
            _btcDisplayFormat = State(initialValue: account.btcDisplayFormat ?? "sats")
            if account.currencyCode == "BTC" {
                _balanceInputFormat = State(initialValue: account.btcDisplayFormat ?? "sats")
            }
            let fee = account.feePercentageDecimal
            _feePercentage = State(initialValue: fee == 0 ? "" : MoneyFormatting.format(fee, kind: .percent))
            let reserve = account.reserveBalanceDecimal
            _reserveBalance = State(initialValue: reserve == 0 ? "" : MoneyFormatting.format(reserve, kind: .usd))
            _scope = State(initialValue: account.accountScope)
            _institution = State(initialValue: account.institutionValue)
            _last4 = State(initialValue: account.last4Value)
            _creditLimit = State(initialValue: account.creditLimitDecimal.map { MoneyFormatting.format($0, kind: .usd) } ?? "")
            _statementDay = State(initialValue: account.statementDayValue.map(String.init) ?? "")
            _paymentDueDay = State(initialValue: account.paymentDueDayValue.map(String.init) ?? "")
            _aliasesText = State(initialValue: account.aliases.joined(separator: ", "))

            if let balance = account.startingBalance, balance.decimalValue != 0 {
                let value = balance.decimalValue
                if account.currencyCode == "BTC" {
                    _startingBalance = State(initialValue: MoneyFormatting.displayString(forBTC: value, displayFormat: account.btcDisplayFormat ?? "sats"))
                } else {
                    _startingBalance = State(initialValue: MoneyFormatting.format(value, kind: .usd))
                }
            } else {
                _startingBalance = State(initialValue: "")
            }
        } else {
            _name = State(initialValue: "")
            _type = State(initialValue: "cash")
            _startingBalance = State(initialValue: "")
            _isHidden = State(initialValue: false)
            _currency = State(initialValue: "USD")
            _btcDisplayFormat = State(initialValue: "sats")
            _feePercentage = State(initialValue: "")
            _reserveBalance = State(initialValue: "")
            _balanceInputFormat = State(initialValue: "sats")
            _scope = State(initialValue: "personal")
            _institution = State(initialValue: "")
            _last4 = State(initialValue: "")
            _creditLimit = State(initialValue: "")
            _statementDay = State(initialValue: "")
            _paymentDueDay = State(initialValue: "")
            _aliasesText = State(initialValue: "")
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    Picker("Type", selection: $type) {
                        ForEach(accountTypes, id: \.self) { accountType in
                            Text(accountTypeDisplayName(for: accountType)).tag(accountType)
                        }
                    }
                    .pickerStyle(.menu)
                    Picker("Books", selection: $scope) {
                        Text("Personal").tag("personal")
                        Text("Business").tag("business")
                    }
                    TextField("Institution", text: $institution)
                    TextField("Last 4", text: $last4)
                        .keyboardType(.numberPad)
                    if let limit = MoneyFormatting.parse(creditLimit, kind: .usd), creditLimit.isEmpty == false {
                        Text("Limit \(MoneyFormatting.format(limit, kind: .usd))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    MoneyTextField(
                        text: $creditLimit,
                        kind: .usd,
                        placeholder: "Credit limit",
                        accessibilityLabel: "Credit limit"
                    )
                    if type.lowercased() == "credit" {
                        TextField("Statement day", text: $statementDay)
                            .keyboardType(.numberPad)
                        TextField("Payment due day", text: $paymentDueDay)
                            .keyboardType(.numberPad)
                        TextField("Aliases, separated by commas", text: $aliasesText)
                    }

                    if type.lowercased() == "digital wallet" {
                        Picker("Currency", selection: $currency) {
                            ForEach(currencies, id: \.self) { curr in
                                Text(curr).tag(curr)
                            }
                        }
                        .pickerStyle(.menu)

                        if currency == "BTC" {
                            Picker("Display Format", selection: $btcDisplayFormat) {
                                ForEach(btcDisplayFormats, id: \.self) { format in
                                    Text(format == "sats" ? "Sats" : "Bitcoin").tag(format)
                                }
                            }
                            .pickerStyle(.menu)
                            .onChange(of: btcDisplayFormat) { oldValue, newValue in
                                balanceInputFormat = newValue
                                convertStartingBalanceToNewFormat(from: oldValue, to: newValue)
                            }
                        }

                        HStack {
                            Text("Fee Percentage")
                            Spacer(minLength: 12)
                            MoneyTextField(
                                text: $feePercentage,
                                kind: .percent,
                                placeholder: "0.000",
                                accessibilityLabel: "Fee percentage",
                                suffix: "%",
                                textAlignment: .trailing
                            )
                            .frame(maxWidth: 160)
                        }
                    }

                    if account != nil {
                        Toggle("Hide account", isOn: $isHidden)
                    }
                } header: {
                    Text("Account Details")
                } footer: {
                    if let detailsFooter {
                        Text(detailsFooter)
                    } else if account != nil {
                        Text("Hidden accounts are left out of Current Balance and the accounts list. Use Show Inactive Accounts to view them without adding them back to the total.")
                    }
                }

                Section {
                    if isBTCWallet {
                        Picker("", selection: $balanceInputFormat) {
                            Text("Sats").tag("sats")
                            Text("BTC").tag("bitcoin")
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: balanceInputFormat) { oldValue, newValue in
                            btcDisplayFormat = newValue
                            convertStartingBalanceToNewFormat(from: oldValue, to: newValue)
                        }
                        .accessibilityLabel("Balance input format")
                    }

                    MoneyAmountHeader(
                        text: $startingBalance,
                        kind: balanceKind,
                        tone: .neutral,
                        accessibilityLabel: "Opening balance",
                        isFocused: $isBalanceFocused
                    )
                } header: {
                    Text("Opening Balance")
                } footer: {
                    if let balanceFooter {
                        Text(balanceFooter)
                    } else if type.lowercased() == "credit" || AccountClassification.isLongTermLiability(type) {
                        Text("Enter the amount owed as a negative balance, matching credit cards.")
                    } else if AccountClassification.isLongTermAsset(type) {
                        Text("Enter the property value. Real estate stays out of Current Balance and counts toward Net Worth.")
                    }
                }

                if !isBTCWallet {
                    Section {
                        HStack {
                            Text("Keep at least")
                            Spacer(minLength: 12)
                            MoneyTextField(
                                text: $reserveBalance,
                                kind: .usd,
                                placeholder: "0.00",
                                accessibilityLabel: "Keep at least",
                                textAlignment: .trailing
                            )
                            .frame(maxWidth: 160)
                        }
                    } header: {
                        Text("Reserve")
                    } footer: {
                        if parsedReserve == nil {
                            Text("Enter a valid reserve amount")
                        } else {
                            Text("Auto-pay waits if paying a bill would leave this account below this amount.")
                        }
                    }
                }
            }
            .navigationTitle(account == nil ? "New Account" : "Edit Account")
            .navigationBarTitleDisplayMode(.inline)
            .formEntryChrome()
            .toolbar {
                FormSheetToolbar(
                    canSave: canSave,
                    onClose: { dismiss() },
                    onSave: saveAccount
                )
            }
        }
    }

    private func accountTypeDisplayName(for type: String) -> String {
        switch type.lowercased() {
        case "checking": return "Checking"
        case "savings": return "Savings"
        case "credit": return "Credit"
        case "cash": return "Cash"
        case "investment": return "Investment"
        case "digital wallet": return "Digital Wallet"
        case "real estate": return "Real Estate"
        case "mortgage": return "Mortgage"
        case "installment loan", "loan": return "Installment Loan"
        default: return type.capitalized
        }
    }

    /// Keep the type picker on a known tag. Legacy `loan` accounts open as installment loans.
    private static func editorAccountType(_ type: String) -> String {
        let value = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "loan" { return "installment loan" }
        return type
    }

    private func convertStartingBalanceToNewFormat(from oldFormat: String, to newFormat: String) {
        guard !startingBalance.isEmpty, oldFormat != newFormat else { return }
        guard let number = MoneyFormatting.parse(startingBalance, kind: MoneyFormatting.kindForBTCDisplay(oldFormat)), number > 0 else { return }

        if oldFormat == "sats" && newFormat == "bitcoin" {
            startingBalance = MoneyFormatting.format(MoneyFormatting.btc(fromSats: number), kind: .bitcoin)
        } else if oldFormat == "bitcoin" && newFormat == "sats" {
            startingBalance = MoneyFormatting.format(MoneyFormatting.sats(fromBTC: number), kind: .sats)
        }
    }

    private func saveAccount() {
        guard canSave else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        var balanceDecimal = parsedBalance ?? 0
        if currency == "BTC" && balanceInputFormat == "sats" {
            balanceDecimal = MoneyFormatting.btc(fromSats: balanceDecimal)
        }
        let feeDecimal = parsedFee ?? 0
        let aliases = aliasesText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        onSave(AccountEditorResult(
            name: trimmedName,
            type: type,
            startingBalance: balanceDecimal,
            isHidden: isHidden,
            currency: currency,
            btcDisplayFormat: btcDisplayFormat,
            feePercentage: feeDecimal,
            startingBalanceUSD: nil,
            startingBalanceBTCPrice: nil,
            reserve: parsedReserve ?? 0,
            scope: scope,
            institution: institution.trimmingCharacters(in: .whitespaces),
            last4: String(last4.filter(\.isNumber).suffix(4)),
            creditLimit: creditLimit.trimmingCharacters(in: .whitespaces).isEmpty ? nil : MoneyFormatting.parse(creditLimit, kind: .usd),
            statementDay: Int(statementDay),
            paymentDueDay: Int(paymentDueDay),
            aliases: aliases
        ))
        dismiss()
    }
}
