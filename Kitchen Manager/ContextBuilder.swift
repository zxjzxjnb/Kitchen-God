import Foundation

/// Task-scoped facts are rebuilt on every read; conversation text is never the inventory source.
enum ContextBuilder {
    struct Request: Decodable {
        var inventoryQuery: String?
        var offset: Int?
        var inventoryOffset: Int?
        var shoppingOffset: Int?
        var date: String?

        init(
            inventoryQuery: String? = nil,
            offset: Int? = nil,
            date: String? = nil,
            inventoryOffset: Int? = nil,
            shoppingOffset: Int? = nil
        ) {
            self.inventoryQuery = inventoryQuery
            self.offset = offset
            self.inventoryOffset = inventoryOffset
            self.shoppingOffset = shoppingOffset
            self.date = date
        }
    }
    struct Context: Encodable {
        var today: String
        var inventory: [InventoryItem]
        var inventoryTotal: Int
        var nextInventoryOffset: Int?
        var shopping: [ShoppingItem]
        var shoppingTotal: Int
        var nextShoppingOffset: Int?
        var menus: [String: [String: String]]
        var budgetRemaining: Double
        var profile: HouseholdProfile
        var proposals: [MealProposal]
        var alerts: [String]
    }
    static func build(store: KitchenStore, proposals: [MealProposal], request: Request? = nil) -> Context {
        let query = request?.inventoryQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let filtered = store.inventoryItems.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        // `offset` was the original single cursor. Keep it as a compatibility
        // fallback, while new callers can page inventory and shopping
        // independently so one large list cannot hide the other.
        let legacyOffset = max(0, request?.offset ?? 0)
        let inventoryOffset = min(max(0, request?.inventoryOffset ?? legacyOffset), filtered.count)
        let inventory = Array(filtered.dropFirst(inventoryOffset).prefix(60))
        let start = DateHelper.key(for: Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date())
        let end = DateHelper.key(for: Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date())
        let menus = store.mealPlans
        // Date selection is explicit so older plans can be queried without sending the archive.
        let selected = menus.filter { key, _ in
            if let date = request?.date { return key == date }
            return key >= start && key <= end
        }
        let shopping = store.shoppingState.items.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        let shoppingOffset = min(max(0, request?.shoppingOffset ?? legacyOffset), shopping.count)
        let shoppingPage = Array(shopping.dropFirst(shoppingOffset).prefix(60))
        return Context(today: DateHelper.todayKey, inventory: inventory, inventoryTotal: filtered.count,
                       nextInventoryOffset: inventoryOffset + inventory.count < filtered.count ? inventoryOffset + inventory.count : nil,
                       shopping: shoppingPage, shoppingTotal: shopping.count,
                       nextShoppingOffset: shoppingOffset + shoppingPage.count < shopping.count ? shoppingOffset + shoppingPage.count : nil,
                       menus: selected.mapValues { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) }) },
                       budgetRemaining: store.projectedBudgetRemaining, profile: store.agentState.profile, proposals: proposals,
                       alerts: inventory.compactMap { item in
                           if let expiry = item.expiryDate, expiry < DateHelper.todayKey { return item.name + " 已超过记录的到期日，不计入可用库存" }
                           return nil
                       })
    }
}
