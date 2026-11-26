import SwiftUI

struct AddInventorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var form = InventoryForm()
    let onAdd: (InventoryForm) -> Void

    private var canAdd: Bool {
        !form.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $form.name)
                        // The name usually settles unit and category; both stay editable below.
                        .onChange(of: form.name) { _, newValue in
                            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard trimmed.count >= 2 else { return }
                            form.category = KitchenData.categoryGuess(for: trimmed)
                            form.unit = KitchenData.unitGuess(for: trimmed, category: form.category)
                        }
                    HStack {
                        TextField("数量", text: $form.quantity)
                            .keyboardType(.decimalPad)
                        Picker("单位", selection: $form.unit) {
                            ForEach(KitchenData.unitOptions(including: form.unit), id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }
                    Picker("分类", selection: $form.category) {
                        ForEach(KitchenData.categories, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("单价 €/\(form.unit)", text: $form.unitPrice)
                        .keyboardType(.decimalPad)
                }

                Section {
                    TextField("最低库存", text: $form.threshold)
                        .keyboardType(.decimalPad)
                    TextField("保鲜天数", text: $form.freshnessDays)
                        .keyboardType(.numberPad)
                    Toggle("过期日期", isOn: Binding(
                        get: { form.expiryDate != nil },
                        set: { form.expiryDate = $0 ? Date() : nil }
                    ))
                    if form.expiryDate != nil {
                        DatePicker(
                            "过期日期",
                            selection: Binding(
                                get: { form.expiryDate ?? Date() },
                                set: { form.expiryDate = $0 }
                            ),
                            displayedComponents: .date
                        )
                        .labelsHidden()
                    }
                }
            }
            .navigationTitle("添加食材")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") { onAdd(form) }
                        .disabled(!canAdd)
                }
            }
        }
    }
}

struct InventoryEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: InventoryItem
    let onSave: (InventoryItem) -> Void
    let onDelete: () -> Void

    @State private var name: String
    @State private var unit: String
    @State private var category: String
    @State private var quantity: String
    @State private var unitPrice: String
    @State private var threshold: String
    @State private var expiryEnabled: Bool
    @State private var expiryDate: Date
    @State private var freshnessDays: String
    @State private var addedDate: Date

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(item: InventoryItem, onSave: @escaping (InventoryItem) -> Void, onDelete: @escaping () -> Void) {
        self.item = item
        self.onSave = onSave
        self.onDelete = onDelete
        _name = State(initialValue: item.name)
        _unit = State(initialValue: item.unit)
        _category = State(initialValue: item.category)
        _quantity = State(initialValue: item.quantity)
        _unitPrice = State(initialValue: item.unitPrice?.cleanString ?? "")
        _threshold = State(initialValue: item.threshold?.cleanString ?? "")
        _expiryEnabled = State(initialValue: item.expiryDate != nil)
        _expiryDate = State(initialValue: item.expiryDate.flatMap(DateHelper.date(from:)) ?? Date())
        _freshnessDays = State(initialValue: item.freshnessDays > 0 ? "\(item.freshnessDays)" : "")
        _addedDate = State(initialValue: DateHelper.date(from: item.addedDate) ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("名称") {
                        TextField("名称", text: $name)
                            .multilineTextAlignment(.trailing)
                    }
                    numberRow("数量", text: $quantity, placeholder: "0", suffix: unit)
                    Picker("单位", selection: $unit) {
                        ForEach(KitchenData.unitOptions(including: unit), id: \.self) { Text($0).tag($0) }
                    }
                    Picker("分类", selection: $category) {
                        ForEach(KitchenData.categoryOptions(including: category), id: \.self) { Text($0).tag($0) }
                    }
                    numberRow("单价", text: $unitPrice, placeholder: "自动估算", suffix: "€/\(unit)")
                }

                Section {
                    numberRow("最低库存", text: $threshold, placeholder: "不提醒", suffix: unit)
                    numberRow("保鲜天数", text: $freshnessDays, placeholder: "不追踪", suffix: "天")
                    DatePicker("入库日期", selection: $addedDate, displayedComponents: .date)
                    Toggle("过期日期", isOn: $expiryEnabled)
                    if expiryEnabled {
                        DatePicker("过期日期", selection: $expiryDate, displayedComponents: .date)
                            .labelsHidden()
                    }
                }

                Section {
                    Button("移除", role: .destructive) {
                        onDelete()
                        dismiss()
                    }
                }
            }
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(trimmedName.isEmpty)
                }
            }
        }
    }

    private func numberRow(_ title: String, text: Binding<String>, placeholder: String, suffix: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(placeholder, text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
            Text(suffix)
                .foregroundStyle(KitchenTheme.textSecondary)
        }
    }

    private func save() {
        onSave(
            InventoryItem(
                id: item.id,
                name: trimmedName,
                quantity: quantity.isEmpty ? "0" : quantity,
                unit: unit,
                category: category,
                unitPrice: Double(unitPrice),
                threshold: Double(threshold),
                expiryDate: expiryEnabled ? DateHelper.key(for: expiryDate) : nil,
                freshnessDays: Int(freshnessDays) ?? 0,
                addedDate: DateHelper.key(for: addedDate),
                usageSuggestion: trimmedName == item.name && category == item.category
                    ? item.usageSuggestion
                    : InventoryRecommendation.suggestion(for: trimmedName, category: category)
            )
        )
        dismiss()
    }
}
