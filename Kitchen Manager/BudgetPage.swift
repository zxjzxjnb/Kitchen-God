import SwiftUI

struct BudgetPage: View {
    @Environment(KitchenStore.self) private var store

    @State private var selectedMonth = DateHelper.monthKey(for: Date())
    @State private var editingPurchaseRecord: PurchaseRecord?
    @State private var editingTransaction: BudgetTransaction?
    @State private var showingBudgetEditor = false
    @State private var showingExpenseForm = false

    private var availableMonths: [String] {
        let dates = store.budgetState.transactions.map(\.date)
            + store.budgetState.wasteRecords.map(\.date)
            + store.budgetState.purchaseRecords.map(\.date)
        var keys = Set(dates.compactMap { DateHelper.date(from: $0).map(DateHelper.monthKey(for:)) })
        keys.insert(DateHelper.monthKey(for: Date()))
        return keys.sorted(by: >)
    }

    private func isInSelectedMonth(_ dateKey: String) -> Bool {
        guard let date = DateHelper.date(from: dateKey) else { return false }
        return DateHelper.monthKey(for: date) == selectedMonth
    }

    private var currentMonthPurchaseRecords: [PurchaseRecord] {
        store.budgetState.purchaseRecords
            .filter { isInSelectedMonth($0.date) }
            .sorted { ($0.date, $0.id.uuidString) > ($1.date, $1.id.uuidString) }
    }

    private var currentMonthOtherTransactions: [BudgetTransaction] {
        let purchaseIDs = Set(currentMonthPurchaseRecords.map(\.id))
        return store.budgetState.transactions
            .filter { isInSelectedMonth($0.date) && !purchaseIDs.contains($0.id) }
            .sorted { ($0.date, $0.id.uuidString) > ($1.date, $1.id.uuidString) }
    }

    private var currentMonthWasteRecords: [WasteRecord] {
        store.budgetState.wasteRecords
            .filter { isInSelectedMonth($0.date) }
            .sorted { ($0.date, $0.id.uuidString) > ($1.date, $1.id.uuidString) }
    }

    private var currentMonthSpent: Double {
        store.monthSpent(for: selectedMonth)
    }

    private var pendingShoppingEstimate: Double {
        guard selectedMonth == DateHelper.monthKey(for: Date()) else { return 0 }
        return store.pendingShoppingEstimate
    }

    private var projectedRemaining: Double {
        store.budgetState.monthlyBudget - currentMonthSpent - pendingShoppingEstimate
    }

    private var spentColor: Color {
        projectedRemaining >= 0 ? KitchenTheme.brandCrimson : KitchenTheme.danger
    }

    private var pendingColor: Color { spentColor.opacity(0.35) }

    /// The month's budget as one bar: spent, then what the shopping list will cost, then what is left.
    private var budgetBar: some View {
        let budget = max(store.budgetState.monthlyBudget, 0)
        let total = max(budget, currentMonthSpent + pendingShoppingEstimate, 1)
        return GeometryReader { geometry in
            HStack(spacing: 2) {
                if currentMonthSpent > 0 {
                    spentColor.frame(width: geometry.size.width * currentMonthSpent / total)
                }
                if pendingShoppingEstimate > 0 {
                    pendingColor.frame(width: geometry.size.width * pendingShoppingEstimate / total)
                }
                Color(.tertiarySystemFill)
            }
        }
        .frame(height: 8)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    private func legendLabel(_ title: String, color: Color) -> some View {
        HStack(spacing: KitchenTheme.Spacing.sm) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(title)
        }
    }

    private func monthText(_ monthKey: String) -> String {
        let parts = monthKey.split(separator: "-")
        guard parts.count == 2, let month = Int(parts[1]) else { return monthKey }
        return "\(parts[0])年\(month)月"
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: KitchenTheme.Spacing.xs) {
                    Text(projectedRemaining >= 0 ? "预计可用" : "预计超支")
                        .font(.subheadline)
                        .foregroundStyle(KitchenTheme.textSecondary)
                    Text(abs(projectedRemaining).currencyText)
                        .font(KitchenType.display.monospacedDigit())
                        .foregroundStyle(projectedRemaining >= 0 ? KitchenTheme.textPrimary : KitchenTheme.danger)
                    budgetBar
                        .padding(.top, KitchenTheme.Spacing.sm)
                }
                .padding(.vertical, KitchenTheme.Spacing.xs)

                Button { showingBudgetEditor = true } label: {
                    LabeledContent("预算") {
                        Text(store.budgetState.monthlyBudget.currencyText)
                            .foregroundStyle(KitchenTheme.brandForeground)
                    }
                }
                .foregroundStyle(KitchenTheme.textPrimary)
                .accessibilityHint("修改预算")

                LabeledContent {
                    Text(currentMonthSpent.currencyText)
                } label: {
                    legendLabel("已支出", color: spentColor)
                }
                if pendingShoppingEstimate > 0 {
                    LabeledContent {
                        Text(pendingShoppingEstimate.currencyText)
                    } label: {
                        legendLabel("待结算", color: pendingColor)
                    }
                }
            } header: {
                Menu {
                    Picker("月份", selection: $selectedMonth) {
                        ForEach(availableMonths, id: \.self) { month in
                            Text(monthText(month)).tag(month)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(monthText(selectedMonth))
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                    }
                }
                .frame(minHeight: 44)
                .textCase(nil)
                .accessibilityLabel("月份，\(monthText(selectedMonth))")
            }
            .monospacedDigit()

            if !currentMonthPurchaseRecords.isEmpty {
                Section("采购") {
                    ForEach(currentMonthPurchaseRecords) { record in
                        Button { editingPurchaseRecord = record } label: {
                            LedgerRow(title: record.summaryText,
                                      subtitle: DateHelper.shortDate(forKey: record.date),
                                      amount: record.totalAmount)
                        }
                    }
                }
            }

            if !currentMonthOtherTransactions.isEmpty {
                Section("其他支出") {
                    ForEach(currentMonthOtherTransactions) { tx in
                        Button { editingTransaction = tx } label: {
                            LedgerRow(title: tx.note.isEmpty ? tx.category : tx.note,
                                      subtitle: tx.note.isEmpty
                                        ? DateHelper.shortDate(forKey: tx.date)
                                        : "\(DateHelper.shortDate(forKey: tx.date)) · \(tx.category)",
                                      amount: tx.amount)
                        }
                    }
                }
            }

            if !currentMonthWasteRecords.isEmpty {
                Section("浪费") {
                    ForEach(currentMonthWasteRecords) { record in
                        LedgerRow(title: record.itemName,
                                  subtitle: DateHelper.shortDate(forKey: record.date),
                                  amount: record.amount)
                            // A discard logged by mistake can be taken back.
                            .swipeActions(edge: .trailing) {
                                Button("删除", role: .destructive) {
                                    store.budgetState.wasteRecords.removeAll { $0.id == record.id }
                                }
                            }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(KitchenTheme.background)
        .navigationTitle(KitchenRoute.budget.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingExpenseForm = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("记一笔")
            }
        }
        .sheet(isPresented: $showingExpenseForm) {
            BudgetEditSheet(transaction: nil, onSave: { tx in
                store.budgetState.transactions.append(tx)
                if let date = DateHelper.date(from: tx.date) {
                    selectedMonth = DateHelper.monthKey(for: date)
                }
            })
        }
        .sheet(item: $editingPurchaseRecord) { record in
            PurchaseRecordEditSheet(
                record: record,
                onSave: { updated in
                    let didSave = store.updatePurchaseRecord(updated)
                    if didSave { store.showToast("库存已同步") }
                    return didSave
                },
                onDelete: {
                    store.deletePurchaseRecord(record)
                    store.showToast("库存已回退")
                }
            )
        }
        .sheet(item: $editingTransaction) { tx in
            BudgetEditSheet(
                transaction: tx,
                onSave: { updated in
                    guard let index = store.budgetState.transactions.firstIndex(where: { $0.id == updated.id }) else { return }
                    store.budgetState.transactions[index] = updated
                },
                onDelete: {
                    store.budgetState.transactions.removeAll { $0.id == tx.id }
                }
            )
        }
        .sheet(isPresented: $showingBudgetEditor) {
            BudgetLimitSheet(currentBudget: store.budgetState.monthlyBudget) { newBudget in
                store.budgetState.monthlyBudget = newBudget
            }
        }
    }
}

private struct LedgerRow: View {
    let title: String
    let subtitle: String
    let amount: Double

    var body: some View {
        HStack(spacing: KitchenTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(KitchenTheme.textPrimary)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(KitchenTheme.textSecondary)
            }
            Spacer()
            Text(amount.currencyText)
                .monospacedDigit()
                .foregroundStyle(KitchenTheme.textPrimary)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Purchase Record Edit

struct PurchaseRecordEditSheet: View {
    @Environment(\.dismiss) private var dismiss

    let record: PurchaseRecord
    let onSave: (PurchaseRecord) -> Bool
    let onDelete: () -> Void

    @State private var date: Date
    @State private var lineItems: [PurchaseLineItem]
    @State private var errorMessage = ""

    init(record: PurchaseRecord, onSave: @escaping (PurchaseRecord) -> Bool, onDelete: @escaping () -> Void) {
        self.record = record
        self.onSave = onSave
        self.onDelete = onDelete
        _date = State(initialValue: DateHelper.date(from: record.date) ?? Date())
        _lineItems = State(initialValue: record.items)
    }

    private var totalAmount: Double {
        lineItems.reduce(0) { $0 + $1.totalCost }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("日期", selection: $date, displayedComponents: .date)
                }

                Section {
                    ForEach($lineItems) { $item in
                        PurchaseLineItemEditor(item: $item)
                    }
                    .onDelete { lineItems.remove(atOffsets: $0) }

                    Button {
                        lineItems.append(
                            PurchaseLineItem(name: "", quantity: "1", unit: "个", unitPrice: 0, category: "其他")
                        )
                    } label: {
                        Label("添加", systemImage: "plus")
                    }
                } footer: {
                    Text("修改会同步到库存。")
                }

                Section {
                    LabeledContent("合计") {
                        Text(totalAmount.currencyText)
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(KitchenTheme.textPrimary)
                    }
                    if !errorMessage.isEmpty {
                        Text(errorMessage)
                            .foregroundStyle(KitchenTheme.danger)
                    }
                }

                Section {
                    Button("删除", role: .destructive) {
                        onDelete()
                        dismiss()
                    }
                }
            }
            .navigationTitle("采购")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func save() {
        let updated = PurchaseRecord(
            id: record.id,
            date: DateHelper.key(for: date),
            totalAmount: totalAmount,
            items: lineItems
        )
        if onSave(updated) {
            dismiss()
        } else {
            errorMessage = "至少保留一项有名称和数量的商品"
        }
    }
}

private struct PurchaseLineItemEditor: View {
    @Binding var item: PurchaseLineItem

    var body: some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.sm) {
            HStack {
                TextField("名称", text: $item.name)
                    .fontWeight(.semibold)
                Picker("分类", selection: $item.category) {
                    ForEach(KitchenData.categories, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            HStack(spacing: 6) {
                TextField("1", text: $item.quantity)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .modifier(InlineFieldStyle(width: 56))
                    .accessibilityLabel("数量")
                TextField("单位", text: $item.unit)
                    .textInputAutocapitalization(.never)
                    .modifier(InlineFieldStyle(width: 52))
                Text("×")
                    .foregroundStyle(KitchenTheme.textTertiary)
                Text("€")
                TextField("0", value: $item.unitPrice, format: .number)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .modifier(InlineFieldStyle(width: 72))
                    .accessibilityLabel("单价")
                Spacer(minLength: 0)
                Text(item.totalCost.currencyText)
            }
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(KitchenTheme.textSecondary)
        }
        .padding(.vertical, KitchenTheme.Spacing.xs)
    }
}

// MARK: - Expense Edit

struct BudgetEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let transaction: BudgetTransaction?
    let onSave: (BudgetTransaction) -> Void
    var onDelete: (() -> Void)? = nil

    @State private var amount: String
    @State private var category: String
    @State private var note: String
    @State private var date: Date
    @FocusState private var isAmountFocused: Bool

    init(transaction: BudgetTransaction?, onSave: @escaping (BudgetTransaction) -> Void, onDelete: (() -> Void)? = nil) {
        self.transaction = transaction
        self.onSave = onSave
        self.onDelete = onDelete
        _amount = State(initialValue: transaction?.amount.cleanString ?? "")
        _category = State(initialValue: transaction?.category ?? "买菜")
        _note = State(initialValue: transaction?.note ?? "")
        _date = State(initialValue: transaction.flatMap { DateHelper.date(from: $0.date) } ?? Date())
    }

    private var parsedAmount: Double? {
        Double(amount).flatMap { $0 > 0 ? $0 : nil }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("€")
                            .foregroundStyle(KitchenTheme.textSecondary)
                        TextField("0.00", text: $amount)
                            .keyboardType(.decimalPad)
                            .focused($isAmountFocused)
                    }
                    .font(.title2.weight(.semibold).monospacedDigit())

                    Picker("分类", selection: $category) {
                        ForEach(KitchenData.budgetCategories, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("备注", text: $note)
                    DatePicker("日期", selection: $date, displayedComponents: .date)
                }

                if let onDelete {
                    Section {
                        Button("删除", role: .destructive) {
                            onDelete()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(transaction == nil ? "记一笔" : "支出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(transaction == nil ? "添加" : "保存") { save() }
                        .disabled(parsedAmount == nil)
                }
            }
            .onAppear { if transaction == nil { isAmountFocused = true } }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        guard let parsedAmount else { return }
        onSave(BudgetTransaction(
            id: transaction?.id ?? UUID(),
            amount: parsedAmount,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            category: category,
            date: DateHelper.key(for: date)
        ))
        dismiss()
    }
}

// MARK: - Monthly Budget

struct BudgetLimitSheet: View {
    @Environment(\.dismiss) private var dismiss
    let currentBudget: Double
    let onSave: (Double) -> Void

    @State private var amount: String
    @FocusState private var isFocused: Bool

    init(currentBudget: Double, onSave: @escaping (Double) -> Void) {
        self.currentBudget = currentBudget
        self.onSave = onSave
        _amount = State(initialValue: currentBudget.cleanString)
    }

    var body: some View {
        NavigationStack {
            Form {
                HStack {
                    Text("€")
                        .foregroundStyle(KitchenTheme.textSecondary)
                    TextField("300", text: $amount)
                        .keyboardType(.decimalPad)
                        .focused($isFocused)
                }
                .font(.title2.weight(.semibold).monospacedDigit())
            }
            .navigationTitle("月预算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let newBudget = Double(amount), newBudget > 0 else { return }
                        onSave(newBudget)
                        dismiss()
                    }
                    .disabled((Double(amount) ?? 0) <= 0)
                }
            }
            .onAppear { isFocused = true }
        }
        .presentationDetents([.medium])
    }
}
