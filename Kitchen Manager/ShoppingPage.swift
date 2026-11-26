import SwiftUI

struct ShoppingPage: View {
    @Environment(KitchenStore.self) private var store

    @State private var form = ShoppingItemForm()
    @State private var selectedCategory = "全部"
    @State private var quickEntry = ""
    @FocusState private var quickEntryFocused: Bool
    @State private var editingItem: ShoppingItem?
    @State private var showingSchedule = false
    @State private var showingCheckout = false

    /// Low stock that is not on the list yet: one tap away from being bought.
    private var restockCandidates: [InventoryItem] {
        KitchenBrief.restockCandidates(store: store)
            .filter { selectedCategory == "全部" || $0.category == selectedCategory }
    }

    private var currentWeekDates: [Date] {
        DateHelper.weekDates(from: DateHelper.weekStart(for: Date()))
    }

    private var resolvedDays: [String] {
        store.shoppingState.resolvedShopDays(for: currentWeekDates)
    }

    private var checkedItems: [ShoppingItem] {
        store.shoppingState.items.filter { $0.isChecked }
    }

    private var checkedEstimatedTotal: Double {
        checkedItems.reduce(0) { $0 + $1.estimatedTotalCost }
    }

    private var itemGroups: [ShoppingDayGroup] {
        store.shoppingState.itemGroups(category: selectedCategory)
    }

    private var presentCategories: [String] {
        let used = Set(store.shoppingState.items.map(\.category))
        return KitchenData.categories.filter(used.contains) + used.subtracting(KitchenData.categories).sorted()
    }

    private func shopDays(including day: String) -> [String] {
        Array(Set(resolvedDays + [DateHelper.todayKey, day])).filter { !$0.isEmpty }.sorted()
    }

    var body: some View {
        List {
            if presentCategories.count > 1 {
                CategoryFilterBar(categories: presentCategories, selection: $selectedCategory)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            ForEach(itemGroups) { group in
                Section {
                    ForEach(group.items) { item in
                        ShoppingItemRow(item: item) { toggleItem(item) }
                            .swipeActions(edge: .trailing) {
                                Button("删除", role: .destructive) { deleteItem(item) }
                                Button("编辑") { edit(item) }
                            }
                            .swipeActions(edge: .leading) {
                                if item.day != DateHelper.todayKey {
                                    Button("今天") { assignItemToDay(item, day: DateHelper.todayKey) }
                                        .tint(KitchenTheme.brandCrimson)
                                }
                            }
                            .contextMenu {
                                Button("编辑") { edit(item) }
                                Picker("购物日", selection: Binding(
                                    get: { item.day },
                                    set: { assignItemToDay(item, day: $0) }
                                )) {
                                    Text("未分配").tag("")
                                    ForEach(shopDays(including: item.day), id: \.self) { day in
                                        Text(day == DateHelper.todayKey ? "今天" : DateHelper.shortLabel(forKey: day)).tag(day)
                                    }
                                }
                                .pickerStyle(.menu)
                                Button("删除", role: .destructive) { deleteItem(item) }
                            }
                    }
                } header: {
                    HStack {
                        Text(group.title())
                        Spacer()
                        if group.day.isEmpty {
                            Button("移到今天") { assignVisibleUnassigned() }
                                .font(.subheadline)
                        }
                    }
                    .textCase(nil)
                }
            }

            if !restockCandidates.isEmpty {
                Section("库存不足") {
                    ForEach(restockCandidates) { item in
                        Button {
                            store.addToShoppingList(restocking: item)
                        } label: {
                            HStack(spacing: KitchenTheme.Spacing.md) {
                                Image(systemName: "plus.circle")
                                    .font(.title3)
                                    .foregroundStyle(KitchenTheme.brandForeground)
                                Text(item.name)
                                    .foregroundStyle(KitchenTheme.textPrimary)
                                Spacer(minLength: 0)
                                Text("剩 \(item.quantity)\(item.unit)")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(KitchenTheme.textSecondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("把\(item.name)加入购物清单")
                        .accessibilityValue("剩 \(item.quantity)\(item.unit)")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(KitchenTheme.background)
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if itemGroups.isEmpty && restockCandidates.isEmpty && !quickEntryFocused {
                ContentUnavailableView("清单是空的", systemImage: "cart")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: KitchenTheme.Spacing.sm) {
                quickAddField
                if !quickEntryFocused { checkoutButton }
            }
            .padding(.horizontal, KitchenTheme.Spacing.lg)
            .padding(.top, KitchenTheme.Spacing.sm)
            .padding(.bottom, KitchenTheme.Spacing.sm)
            .background(KitchenTheme.background)
        }
        .navigationTitle(KitchenRoute.shopping.title)
        .navigationBarTitleDisplayMode(.inline)
        .animation(.snappy(duration: 0.22), value: checkedItems.count)
        .onChange(of: presentCategories) { _, categories in
            if !categories.contains(selectedCategory) { selectedCategory = "全部" }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showingSchedule = true } label: { Image(systemName: "calendar") }
                    .accessibilityLabel("购物日")
            }
            if quickEntryFocused {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { quickEntryFocused = false }
                }
            }
        }
        .sheet(item: $editingItem) { item in
            EditShoppingItemSheet(form: $form, shopDays: shopDays(including: form.day)) {
                saveEdits(to: item)
            }
        }
        .sheet(isPresented: $showingSchedule) {
            ShoppingScheduleSheet(weekDates: currentWeekDates)
        }
        .sheet(isPresented: $showingCheckout) { CheckoutSheet(checkedItems: checkedItems) }
    }

    /// Typing a line and pressing return adds it; the keyboard stays up for the next one.
    private var quickAddField: some View {
        HStack(spacing: KitchenTheme.Spacing.sm) {
            Image(systemName: "plus")
                .font(.body.weight(.semibold))
                .foregroundStyle(KitchenTheme.brandForeground)
                .accessibilityHidden(true)
            TextField("鸡蛋 12个", text: $quickEntry)
                .focused($quickEntryFocused)
                .submitLabel(.done)
                .onSubmit(addQuickEntry)
                .accessibilityLabel("添加购物项")
                .accessibilityHint("可以带数量和单位，例如 鸡蛋 12个")
        }
        .padding(.horizontal, KitchenTheme.Spacing.lg)
        .frame(minHeight: 50)
        .background(KitchenTheme.surface, in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color(.separator).opacity(0.25), lineWidth: 0.5)
        }
        .contentShape(Capsule())
        .onTapGesture { quickEntryFocused = true }
    }

    @ViewBuilder
    private var checkoutButton: some View {
        if !checkedItems.isEmpty {
            Button { showingCheckout = true } label: {
                Text("结算 \(checkedEstimatedTotal.currencyText)")
                    .font(.body.weight(.semibold).monospacedDigit())
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(KitchenTheme.brandCrimson)
            .controlSize(.large)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: - Actions

    private func addQuickEntry() {
        guard store.addShoppingEntry(quickEntry) != nil else {
            quickEntryFocused = false
            return
        }
        quickEntry = ""
        // The new row must be visible even when a category filter was on.
        selectedCategory = "全部"
        // Return resigns the field after this handler; take focus back once it has.
        quickEntryFocused = true
        Task { @MainActor in quickEntryFocused = true }
    }

    private func edit(_ item: ShoppingItem) {
        form = ShoppingItemForm(
            name: item.name,
            quantity: item.quantity,
            unit: item.unit,
            category: item.category,
            day: item.day,
            estimatedUnitPrice: item.estimatedUnitPrice?.cleanString ?? ""
        )
        editingItem = item
    }

    private func saveEdits(to item: ShoppingItem) {
        let trimmed = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = store.shoppingState.items.firstIndex(where: { $0.id == item.id }) else { return }
        store.shoppingState.items[index].name = trimmed
        store.shoppingState.items[index].quantity = form.quantity.isEmpty ? "1" : form.quantity
        store.shoppingState.items[index].unit = form.unit
        store.shoppingState.items[index].category = form.category
        store.shoppingState.items[index].day = form.day
        store.shoppingState.items[index].estimatedUnitPrice = Double(form.estimatedUnitPrice)
        editingItem = nil
    }

    private func toggleItem(_ item: ShoppingItem) {
        guard let index = store.shoppingState.items.firstIndex(where: { $0.id == item.id }) else { return }
        store.shoppingState.items[index].isChecked.toggle()
    }

    private func deleteItem(_ item: ShoppingItem) {
        store.shoppingState.items.removeAll { $0.id == item.id }
    }

    private func assignItemToDay(_ item: ShoppingItem, day: String) {
        guard let index = store.shoppingState.items.firstIndex(where: { $0.id == item.id }) else { return }
        store.shoppingState.items[index].day = day
    }

    private func assignVisibleUnassigned() {
        for i in store.shoppingState.items.indices where store.shoppingState.items[i].day.isEmpty {
            if selectedCategory == "全部" || store.shoppingState.items[i].category == selectedCategory {
                store.shoppingState.items[i].day = DateHelper.todayKey
            }
        }
    }
}

// MARK: - Shopping Item Row

private struct ShoppingItemRow: View {
    let item: ShoppingItem
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: KitchenTheme.Spacing.md) {
                Image(systemName: item.isChecked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.isChecked ? KitchenTheme.brandForeground : KitchenTheme.textTertiary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .strikethrough(item.isChecked)
                        .foregroundStyle(item.isChecked ? KitchenTheme.textSecondary : KitchenTheme.textPrimary)
                    Text("\(item.quantity)\(item.unit) · \(item.estimatedTotalCost.currencyText)")
                        .font(.subheadline)
                        .foregroundStyle(KitchenTheme.textSecondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.name)，\(item.quantity)\(item.unit)")
        .accessibilityValue(item.isChecked ? "已勾选" : "未勾选")
        .sensoryFeedback(.selection, trigger: item.isChecked)
    }
}

// MARK: - Schedule Sheet

private struct ShoppingScheduleSheet: View {
    @Environment(KitchenStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let weekDates: [Date]

    @State private var showingFixedDays = false

    private var resolvedDays: [String] {
        store.shoppingState.resolvedShopDays(for: weekDates)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(weekDates, id: \.self) { date in
                        let key = DateHelper.key(for: date)
                        Toggle(DateHelper.shortLabel(forKey: key), isOn: Binding(
                            get: { resolvedDays.contains(key) },
                            set: { _ in toggleShoppingDay(key) }
                        ))
                    }
                }
                Section {
                    NavigationLink("每周购物日") { FixedShopDaysView() }
                }
            }
            .navigationTitle("购物日")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showingFixedDays) { FixedShopDaysView() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func toggleShoppingDay(_ day: String) {
        if let date = DateHelper.date(from: day) {
            let weekday = Calendar.current.component(.weekday, from: date)
            let normalized = weekday == 1 ? 7 : weekday - 1
            if store.shoppingState.fixedShopWeekdays.contains(normalized) {
                showingFixedDays = true
                return
            }
        }
        if let index = store.shoppingState.shopDays.firstIndex(of: day) {
            store.shoppingState.shopDays.remove(at: index)
        } else {
            store.shoppingState.shopDays.append(day)
            store.shoppingState.shopDays.sort()
        }
    }
}

private struct FixedShopDaysView: View {
    @Environment(KitchenStore.self) private var store

    var body: some View {
        Form {
            ForEach(1...7, id: \.self) { day in
                Toggle(DateHelper.weekdayNames[day - 1], isOn: Binding(
                    get: { store.shoppingState.fixedShopWeekdays.contains(day) },
                    set: { enabled in
                        if enabled {
                            store.shoppingState.fixedShopWeekdays.insert(day)
                        } else {
                            store.shoppingState.fixedShopWeekdays.remove(day)
                        }
                    }
                ))
            }
        }
        .navigationTitle("每周购物日")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Checkout Sheet

struct CheckoutSheet: View {
    @Environment(KitchenStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let checkedItems: [ShoppingItem]
    @State private var lineItems: [PurchaseLineItem] = []

    private var total: Double {
        lineItems.reduce(0) { $0 + $1.totalCost }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach($lineItems) { $item in
                        CheckoutLineRow(item: $item)
                    }
                    .onDelete { lineItems.remove(atOffsets: $0) }
                }

                Section {
                    LabeledContent("合计") {
                        Text(total.currencyText)
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(KitchenTheme.textPrimary)
                    }
                }
            }
            .navigationTitle("结算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("入库") { confirm() }
                        .disabled(lineItems.isEmpty)
                }
            }
        }
        .presentationDetents([.large])
        .onAppear {
            lineItems = checkedItems.map { item in
                PurchaseLineItem(
                    shoppingItemID: item.id,
                    name: item.name,
                    quantity: item.quantity.isEmpty ? "1" : item.quantity,
                    unit: item.unit,
                    unitPrice: item.effectiveUnitPrice,
                    category: item.category
                )
            }
        }
    }

    private func confirm() {
        guard store.checkoutShoppingTrip(lineItems: lineItems) else {
            store.showToast("至少保留一项有名称和数量的商品", kind: .error)
            return
        }
        store.showToast("\(lineItems.count) 项已入库，支出 \(total.currencyText)", kind: .success)
        dismiss()
    }
}

/// Name and subtotal on top; "quantity unit × € price" below, so the
/// arithmetic explains the fields without per-field labels.
struct CheckoutLineRow: View {
    @Binding var item: PurchaseLineItem

    var body: some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.sm) {
            HStack {
                Text(item.name)
                    .fontWeight(.semibold)
                Spacer()
                Text(item.totalCost.currencyText)
                    .monospacedDigit()
                    .foregroundStyle(KitchenTheme.textSecondary)
            }

            HStack(spacing: 6) {
                TextField("1", text: $item.quantity)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .modifier(InlineFieldStyle(width: 56))
                    .accessibilityLabel("数量")
                Text(item.unit)
                Text("×")
                    .foregroundStyle(KitchenTheme.textTertiary)
                Text("€")
                TextField("0", value: $item.unitPrice, format: .number)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .modifier(InlineFieldStyle(width: 72))
                    .accessibilityLabel("单价")
                Spacer(minLength: 0)
            }
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(KitchenTheme.textSecondary)
        }
        .padding(.vertical, KitchenTheme.Spacing.xs)
    }
}

struct InlineFieldStyle: ViewModifier {
    let width: CGFloat

    func body(content: Content) -> some View {
        content
            .foregroundStyle(KitchenTheme.textPrimary)
            .padding(.horizontal, KitchenTheme.Spacing.sm)
            .padding(.vertical, 6)
            .frame(width: width)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Edit Shopping Item Sheet

/// Adding is a typed line on the page; this sheet corrects what the line guessed.
private struct EditShoppingItemSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var form: ShoppingItemForm
    let shopDays: [String]
    let onSave: () -> Void

    private var canSave: Bool {
        !form.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("名称") {
                        TextField("名称", text: $form.name)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("数量") {
                        TextField("1", text: $form.quantity)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Picker("单位", selection: $form.unit) {
                        ForEach(KitchenData.unitOptions(including: form.unit), id: \.self) { Text($0).tag($0) }
                    }
                    Picker("分类", selection: $form.category) {
                        ForEach(KitchenData.categoryOptions(including: form.category), id: \.self) { Text($0).tag($0) }
                    }
                }

                Section {
                    LabeledContent("单价") {
                        HStack(spacing: KitchenTheme.Spacing.xs) {
                            TextField("自动估算", text: $form.estimatedUnitPrice)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                            Text("€/\(form.unit)")
                                .foregroundStyle(KitchenTheme.textSecondary)
                        }
                    }
                    Picker("购物日", selection: $form.day) {
                        Text("未分配").tag("")
                        ForEach(shopDays, id: \.self) { day in
                            Text(DateHelper.relativeLabel(forKey: day)).tag(day)
                        }
                    }
                }
            }
            .navigationTitle("编辑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { onSave() }
                        .disabled(!canSave)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
