import Foundation

/// Read-only summaries of the kitchen for the overview page, the chat welcome
/// and the plan pickers. Kept free of SwiftUI so the rules can be unit-tested.
enum KitchenBrief {
    struct MealTarget: Identifiable, Hashable {
        let dateKey: String
        let slot: MealSlot

        var id: String { dateKey + ":" + slot.rawValue }
    }

    static let mainSlots: [MealSlot] = [.breakfast, .lunch, .dinner]

    // MARK: - Meals

    /// The meal the clock points at: breakfast until 10:00, lunch until 14:00, then dinner.
    static func currentSlot(at date: Date = Date()) -> MealSlot {
        switch Calendar.current.component(.hour, from: date) {
        case ..<10: return .breakfast
        case ..<14: return .lunch
        default: return .dinner
        }
    }

    /// Today's next meal that has not been eaten, starting from the current slot.
    static func focusSlot(store: KitchenStore, now: Date = Date()) -> MealSlot? {
        let today = DateHelper.key(for: now)
        let current = currentSlot(at: now)
        return mainSlots
            .drop { $0 != current }
            .first { !store.isMealCompleted(dateKey: today, slot: $0) }
    }

    /// The next breakfast, lunch and dinner slots from now on; after 21:00 the list starts tomorrow.
    static func upcomingTargets(now: Date = Date(), count: Int = 4) -> [MealTarget] {
        let calendar = Calendar.current
        let lateEvening = calendar.component(.hour, from: now) >= 21
        var targets: [MealTarget] = []
        var day = now
        var slots = lateEvening ? [] : Array(mainSlots.drop { $0 != currentSlot(at: now) })
        while targets.count < count {
            targets += slots.map { MealTarget(dateKey: DateHelper.key(for: day), slot: $0) }
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            slots = mainSlots
        }
        return Array(targets.prefix(count))
    }

    /// "今天晚餐", "明天早餐", otherwise "11/14 周六午餐".
    static func label(for target: MealTarget, now: Date = Date()) -> String {
        DateHelper.relativeLabel(forKey: target.dateKey, today: DateHelper.key(for: now)) + target.slot.title
    }

    static func plannedDish(_ target: MealTarget, store: KitchenStore) -> String? {
        let dish = store.mealPlans[target.dateKey]?[target.slot]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return dish.isEmpty ? nil : dish
    }

    /// Where a newly picked dish should go: the first free slot of that day, from the current meal on when it is today.
    static func defaultPlanSlot(dateKey: String, store: KitchenStore, now: Date = Date()) -> MealSlot {
        let isToday = dateKey == DateHelper.key(for: now)
        let candidates = isToday ? Array(mainSlots.drop { $0 != currentSlot(at: now) }) : mainSlots
        let free = candidates.first { plannedDish(MealTarget(dateKey: dateKey, slot: $0), store: store) == nil }
        return free ?? (isToday ? currentSlot(at: now) : .dinner)
    }

    /// A planned meal carries a recipe when any dish lists ingredients or steps.
    static func hasRecipe(_ target: MealTarget, store: KitchenStore) -> Bool {
        store.agentState.entries[target.id]?.proposal.dishes.contains {
            !$0.ingredients.isEmpty || !$0.steps.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? false
    }

    // MARK: - Ingredients

    /// How much of a recipe ingredient the usable inventory cannot cover.
    static func shortage(of ingredient: MealIngredient, store: KitchenStore) -> Double {
        let available = store.inventoryItems
            .filter {
                $0.unit == ingredient.unit
                    && KitchenData.isSameTrackedIngredient($0.name, ingredient.name)
                    && MealBalanceService.isUsable($0)
            }
            .reduce(0) { $0 + $1.quantityValue }
        return max(0, ingredient.quantity - available)
    }

    /// Recorded ingredients of a planned, uneaten meal that the inventory cannot cover.
    static func missingIngredients(_ target: MealTarget, store: KitchenStore) -> [MealIngredient] {
        guard !store.isMealCompleted(dateKey: target.dateKey, slot: target.slot) else { return [] }
        return (store.mealIngredients[target.dateKey]?[target.slot] ?? []).compactMap { ingredient in
            let missing = shortage(of: ingredient, store: store)
            return missing > 0 ? MealIngredient(name: ingredient.name, quantity: missing, unit: ingredient.unit) : nil
        }
    }

    /// One line under a planned meal naming what still has to be bought, such as "还缺 鸡蛋、葱".
    static func missingNote(for target: MealTarget, store: KitchenStore) -> String? {
        let missing = missingIngredients(target, store: store).map(\.name)
        guard !missing.isEmpty else { return nil }
        return "还缺 " + missing.prefix(3).joined(separator: "、") + (missing.count > 3 ? " 等 \(missing.count) 样" : "")
    }

    // MARK: - Inventory

    struct AttentionItem: Identifiable {
        let item: InventoryItem
        let status: InventoryStatusInfo
        /// Still good to cook with: neither past its expiry date nor past its freshness window.
        let isUsable: Bool

        var id: UUID { item.id }
    }

    /// Food that is expired, stale or about to be, most urgent first. Low stock alone is a shopping matter.
    static func attentionItems(store: KitchenStore, now: Date = Date()) -> [AttentionItem] {
        let alerts = AlertEngine.compute(inventory: store.inventoryItems, now: now)
        let spoiled = Set(alerts.expired.map(\.id)).union(alerts.notFresh.map(\.id))
        let urgent = spoiled.union(alerts.expiringSoon.map(\.id))
        return store.inventoryItems
            .filter { urgent.contains($0.id) }
            .compactMap { item -> (AttentionItem, Int)? in
                let insight = AlertEngine.insight(for: item, now: now)
                guard let status = insight.status else { return nil }
                return (AttentionItem(item: item, status: status, isUsable: !spoiled.contains(item.id)), insight.sortRank)
            }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    /// Low-stock ingredients that are not waiting on the shopping list yet.
    static func restockCandidates(store: KitchenStore) -> [InventoryItem] {
        let low = Set(store.alerts.lowStock.map(\.id))
        return store.inventoryItems.filter { item in
            low.contains(item.id) && !store.shoppingState.items.contains {
                !$0.isChecked && KitchenData.isSameTrackedIngredient($0.name, item.name)
            }
        }
    }

    // MARK: - Chat

    /// The question for 灶王爷 about food that should be used soon; nil when nothing usable is urgent.
    /// Spoiled food is left out: the app does not suggest eating it.
    static func useSoonQuestion(store: KitchenStore, now: Date = Date()) -> String? {
        let names = attentionItems(store: store, now: now).filter(\.isUsable).prefix(3).map(\.item.name)
        guard !names.isEmpty else { return nil }
        return names.joined(separator: "、") + "得尽快吃，怎么用掉"
    }

    static func mealQuestion(for target: MealTarget, now: Date = Date()) -> String {
        let isToday = target.dateKey == DateHelper.key(for: now)
        switch target.slot {
        case .breakfast: return isToday ? "早饭吃什么" : "明天早饭吃什么"
        case .lunch: return isToday ? "午饭吃什么" : "明天午饭吃什么"
        case .dinner: return isToday ? "今晚吃什么" : "明天晚饭吃什么"
        case .drinks: return "喝点什么"
        }
    }

    /// Opening questions on the empty chat page, built from the clock and the kitchen's state.
    static func starters(store: KitchenStore, now: Date = Date()) -> [String] {
        var result: [String] = []
        if let next = upcomingTargets(now: now, count: 1).first {
            if let dish = plannedDish(next, store: store), !store.isMealCompleted(dateKey: next.dateKey, slot: next.slot) {
                result.append((dish.count <= 8 ? dish : label(for: next, now: now)) + "怎么做")
            } else {
                result.append(mealQuestion(for: next, now: now))
            }
        }
        result.append(useSoonQuestion(store: store, now: now) ?? "现有食材能做什么")
        let plannedDinners = upcomingTargets(now: now, count: 9)
            .filter { $0.slot == .dinner && plannedDish($0, store: store) != nil }
        if plannedDinners.count < 2 { result.append("排一下接下来三天的晚餐") }
        return result
    }
}
