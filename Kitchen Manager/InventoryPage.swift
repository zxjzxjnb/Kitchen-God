import SwiftUI

struct InventoryPage: View {
    @Environment(KitchenStore.self) private var store

    @State private var selectedCategory = "全部"
    @State private var showingAddForm = false
    @State private var editingItem: InventoryItem?
    @State private var removalCandidate: InventoryItem?

    private var filteredItems: [InventoryItem] {
        store.inventoryItems.filter { selectedCategory == "全部" || $0.category == selectedCategory }
    }

    private var presentCategories: [String] {
        let used = Set(store.inventoryItems.map(\.category))
        return KitchenData.categories.filter(used.contains) + used.subtracting(KitchenData.categories).sorted()
    }

    private var priorityItems: [InventoryItem] {
        filteredItems.filter { insight(for: $0).focus != nil }.sorted(by: sortItems)
    }

    private var categorySections: [(category: String, items: [InventoryItem])] {
        let grouped = Dictionary(grouping: filteredItems.filter { insight(for: $0).focus == nil }, by: \.category)
        return presentCategories.compactMap { category in
            guard let items = grouped[category], !items.isEmpty else { return nil }
            return (category, items.sorted(by: sortItems))
        }
    }

    var body: some View {
        List {
            if presentCategories.count > 1 {
                CategoryFilterBar(categories: presentCategories, selection: $selectedCategory)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            if !priorityItems.isEmpty {
                inventorySection(title: "需要处理", items: priorityItems)
            }
            ForEach(categorySections, id: \.category) { section in
                inventorySection(title: selectedCategory == "全部" ? section.category : "", items: section.items)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(KitchenTheme.background)
        .overlay {
            if filteredItems.isEmpty {
                ContentUnavailableView("还没有食材", systemImage: "archivebox")
            }
        }
        .navigationTitle(KitchenRoute.inventory.title)
        .navigationBarTitleDisplayMode(.inline)
        .animation(.snappy(duration: 0.28), value: selectedCategory)
        .onChange(of: presentCategories) { _, categories in
            if !categories.contains(selectedCategory) { selectedCategory = "全部" }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingAddForm = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("添加食材")
            }
        }
        .sheet(isPresented: $showingAddForm) {
            AddInventorySheet { addInventoryItem($0) }
        }
        .sheet(item: $editingItem) { item in
            InventoryEditSheet(
                item: item,
                onSave: { updated in
                    guard let index = store.inventoryItems.firstIndex(where: { $0.id == updated.id }) else { return }
                    store.inventoryItems[index] = updated
                },
                onDelete: { removalCandidate = item }
            )
        }
        .confirmationDialog(
            removalCandidate?.name ?? "",
            isPresented: Binding(
                get: { removalCandidate != nil },
                set: { if !$0 { removalCandidate = nil } }
            ),
            titleVisibility: .visible,
            presenting: removalCandidate
        ) { item in
            Button("用完了") { consumeInventoryItem(item) }
            if !isOnShoppingList(item) {
                Button("用完了，加入购物清单") {
                    store.addToShoppingList(restocking: item)
                    consumeInventoryItem(item)
                    store.showToast("\(item.name)已加入购物清单", kind: .success)
                }
            }
            Button("丢弃（浪费 \(item.estimatedRemainingValue.currencyText)）", role: .destructive) {
                discardInventoryItem(item)
            }
            Button("取消", role: .cancel) { removalCandidate = nil }
        }
    }

    private func isOnShoppingList(_ item: InventoryItem) -> Bool {
        store.shoppingState.items.contains { !$0.isChecked && KitchenData.isSameTrackedIngredient($0.name, item.name) }
    }

    private func restock(_ item: InventoryItem) {
        if store.addToShoppingList(restocking: item) {
            store.showToast("\(item.name)已加入购物清单", kind: .success)
        } else {
            store.showToast("\(item.name)已在购物清单", kind: .info)
        }
    }

    private func inventorySection(title: String, items: [InventoryItem]) -> some View {
        Section {
            ForEach(items) { item in
                InventoryItemRow(
                    item: item,
                    status: insight(for: item).status,
                    onAdjust: { adjustQuantity(for: item, delta: $0) },
                    onEdit: { editingItem = item }
                )
                .swipeActions(edge: .trailing) {
                    Button("移除") { removalCandidate = item }
                        .tint(KitchenTheme.danger)
                }
                .swipeActions(edge: .leading) {
                    Button("加入购物") { restock(item) }
                        .tint(KitchenTheme.brandCrimson)
                }
                .contextMenu {
                    Button("编辑") { editingItem = item }
                    Button("加入购物清单") { restock(item) }
                    Button("移除", role: .destructive) { removalCandidate = item }
                }
            }
        } header: {
            if !title.isEmpty { Text(title) }
        }
    }

    private func addInventoryItem(_ form: InventoryForm) {
        let trimmed = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let freshnessValue = Int(form.freshnessDays) ?? KitchenData.defaultFreshness[form.category] ?? 0
        let item = InventoryItem(
            name: trimmed,
            quantity: form.quantity.isEmpty ? "0" : form.quantity,
            unit: form.unit,
            category: form.category,
            unitPrice: Double(form.unitPrice),
            threshold: Double(form.threshold),
            expiryDate: form.expiryDate.map(DateHelper.key(for:)),
            freshnessDays: freshnessValue,
            addedDate: DateHelper.todayKey,
            usageSuggestion: InventoryRecommendation.suggestion(for: trimmed, category: form.category)
        )
        store.inventoryItems.append(item)
        showingAddForm = false
    }

    private func adjustQuantity(for item: InventoryItem, delta: Double) {
        guard let index = store.inventoryItems.firstIndex(where: { $0.id == item.id }) else { return }
        let current = Double(store.inventoryItems[index].quantity) ?? 0
        let next = current + delta
        // Nothing left: ask whether it was used up or thrown away, and offer to buy it again.
        guard next > 0 else {
            removalCandidate = item
            return
        }
        store.inventoryItems[index].quantity = next.cleanString
    }

    private func consumeInventoryItem(_ item: InventoryItem) {
        store.inventoryItems.removeAll { $0.id == item.id }
        removalCandidate = nil
    }

    private func discardInventoryItem(_ item: InventoryItem) {
        store.recordWaste(for: item)
        store.inventoryItems.removeAll { $0.id == item.id }
        removalCandidate = nil
        store.showToast("已计入浪费 \(item.estimatedRemainingValue.currencyText)", kind: .warning)
    }

    private func sortItems(_ lhs: InventoryItem, _ rhs: InventoryItem) -> Bool {
        let leftInsight = insight(for: lhs)
        let rightInsight = insight(for: rhs)

        if leftInsight.sortRank != rightInsight.sortRank {
            return leftInsight.sortRank < rightInsight.sortRank
        }

        let leftCategoryOrder = KitchenData.categories.firstIndex(of: lhs.category) ?? Int.max
        let rightCategoryOrder = KitchenData.categories.firstIndex(of: rhs.category) ?? Int.max

        if leftCategoryOrder != rightCategoryOrder {
            return leftCategoryOrder < rightCategoryOrder
        }

        return lhs.name.localizedCompare(rhs.name) == .orderedAscending
    }

    private func insight(for item: InventoryItem) -> InventoryItemInsight {
        AlertEngine.insight(for: item)
    }
}
