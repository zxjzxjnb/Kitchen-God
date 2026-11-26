import Foundation

struct MealEvaluation: Codable {
    var missing: [MealIngredient]
    var findings: [String]
    var estimatedCost: Double
    enum Status: String, Codable { case checked, incomplete, blocked }
    var status: Status
    var blocked: Bool { status == .blocked }

    /// Notes attached to every evaluation. The model reads all findings; the
    /// proposal card keeps these behind a disclosure and leads with the rest.
    private static let routinePrefixes = ["菜谱来源：", "常备调料和主食未核对库存", "忌口检查依据", "食材类别："]

    var routineFindings: [String] {
        findings.filter { finding in Self.routinePrefixes.contains(where: finding.hasPrefix) }
    }

    var notableFindings: [String] {
        findings.filter { finding in !Self.routinePrefixes.contains(where: finding.hasPrefix) }
    }
}
enum MealBalanceService {
    static func evaluate(_ proposal: MealProposal, store: KitchenStore) throws -> MealEvaluation {
        guard !proposal.dishes.isEmpty, proposal.dishes.count <= 8,
              proposal.servings.map({ (1...30).contains($0) }) ?? true,
              proposal.minutes.map({ (1...480).contains($0) }) ?? true,
              Set(proposal.dishes.map(\.id)).count == proposal.dishes.count,
              proposal.dishes.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw AgentError.invalid("餐单、菜名、人数或用时无效")
        }
        let exclusions = store.agentState.profile.exclusions.map { KitchenData.normalizedIngredientName($0) }.filter { !$0.isEmpty }
        let excludedCategories = Set(exclusions).intersection(KitchenData.categories.filter { $0 != "其他" })
        var findings: [String] = []
        var status = MealEvaluation.Status.checked
        for dish in proposal.dishes {
            if dish.ingredients.isEmpty {
                status = .incomplete
                findings.append("\(dish.name) 缺少食材明细")
            }
        }

        var grouped: [String: MealIngredient] = [:]
        for ingredient in proposal.ingredients {
            let name = ingredient.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let unit = ingredient.unit.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !unit.isEmpty, ingredient.quantity.isFinite, ingredient.quantity > 0 else {
                throw AgentError.invalid("食材需要有效名称、正数数量和单位")
            }
            // Use the same normalized identity as inventory and shopping. A
            // proposal containing “新鲜鸡蛋” and “鸡蛋” should not produce
            // two independent shortages.
            let key = KitchenData.normalizedIngredientName(name) + ":" + unit.lowercased()
            grouped[key] = MealIngredient(
                name: grouped[key]?.name ?? name,
                quantity: (grouped[key]?.quantity ?? 0) + ingredient.quantity,
                unit: grouped[key]?.unit ?? unit
            )
        }
        var missing: [MealIngredient] = []; var categories = Set<String>(); var cost = 0.0
        for ingredient in grouped.values.sorted(by: { $0.name < $1.name }) {
            let category = KitchenData.categoryGuess(for: ingredient.name); categories.insert(category)
            let matches = store.inventoryItems.filter { KitchenData.isSameTrackedIngredient($0.name, ingredient.name) }
            let ingredientCategories = Set(matches.map(\.category)).union([category])
            if ingredientCategories == ["其他"] {
                findings.append("\(ingredient.name) 的食物分类未知")
                if !excludedCategories.isEmpty, status == .checked { status = .incomplete }
            }
            if !excludedCategories.isDisjoint(with: ingredientCategories) || exclusions.contains(where: {
                KitchenData.normalizedIngredientName(ingredient.name).contains($0)
            }) {
                findings.append("\(ingredient.name) 与家庭忌口冲突")
                status = .blocked
            }
            let usable = matches.filter { $0.unit == ingredient.unit && isUsable($0) }
            if matches.contains(where: { $0.unit != ingredient.unit }) { findings.append("\(ingredient.name) 存在不同单位，未自动换算") }
            let available = usable.reduce(0) { partial, item in
                partial + (item.quantityValue.isFinite ? max(0, item.quantityValue) : 0)
            }
            let shortage = max(0, ingredient.quantity - available)
            if shortage > 0 {
                missing.append(MealIngredient(name: ingredient.name, quantity: shortage, unit: ingredient.unit))
                cost += shortage * KitchenData.estimatedUnitPrice(for: ingredient.name, category: category, unit: ingredient.unit)
            }
        }
        guard cost.isFinite, grouped.values.allSatisfy({ $0.quantity.isFinite }) else {
            throw AgentError.invalid("食材总量或估价超出范围")
        }
        for dish in proposal.dishes {
            let pantry = dish.pantry ?? []
            let description = KitchenData.normalizedIngredientName(([dish.name, dish.steps] + pantry).joined(separator: " "))
            if exclusions.contains(where: { description.contains($0) })
                || pantry.contains(where: { excludedCategories.contains(KitchenData.categoryGuess(for: $0)) }) {
                findings.append("\(dish.name) 的菜名、做法或常备配料提到家庭忌口，请核对")
                if status == .checked { status = .incomplete }
            }
        }
        if cost > store.projectedBudgetRemaining { findings.append("缺货估价超出当前预算余额") }
        let draftNames = proposal.dishes.filter { $0.source?.kind != .curated }.map(\.name)
        if proposal.source?.kind == .curated {
            findings.append("菜谱来源：内置菜谱库")
        } else if draftNames.count < proposal.dishes.count {
            findings.append("菜谱来源：" + draftNames.joined(separator: "、") + " 为模型草案，其余来自内置菜谱库")
        } else {
            findings.append("菜谱来源：模型草案")
        }
        if proposal.dishes.contains(where: { !($0.pantry ?? []).isEmpty }) {
            findings.append("常备调料和主食未核对库存")
        }
        findings.append("忌口检查依据列出的食材、已知类别和文字匹配，请核对实际配料")
        findings.append("食材类别：" + categories.sorted().joined(separator: "、") + "；仅作定性搭配参考")
        if !categories.contains("蔬菜") { findings.append("未识别到蔬菜，可考虑补充搭配") }
        let recent = store.mealPlans.filter { $0.key >= DateHelper.key(for: Calendar.current.date(byAdding: .day, value: -7, to: Date())!) && $0.key <= DateHelper.todayKey }.values.flatMap { $0.values }
        let recentNames = Set(recent.flatMap { title in
            title.split(separator: "、").map { KitchenData.normalizedIngredientName(String($0)) }
        })
        if proposal.dishes.contains(where: { recentNames.contains(KitchenData.normalizedIngredientName($0.name)) }) {
            findings.append("近期菜单已有相同菜品，可考虑轮换；计划不代表实际摄入")
        }
        return MealEvaluation(missing: missing, findings: findings, estimatedCost: cost, status: status)
    }

    nonisolated static func isUsable(_ item: InventoryItem) -> Bool {
        guard let expiry = item.expiryDate else { return true }
        guard let date = DateHelper.date(from: expiry) else { return false }
        return DateHelper.key(for: date) >= DateHelper.todayKey
    }
}

@MainActor
final class ActionExecutor {
    let store: KitchenStore
    let recipePolicy: AgentRecipePolicy
    init(store: KitchenStore, recipePolicy: AgentRecipePolicy = AgentRecipePolicy()) {
        self.store = store
        self.recipePolicy = recipePolicy
    }
    func prepare(_ input: KitchenChange) throws -> KitchenChange {
        var change = input
        if change.kind == .schedule || change.kind == .complete {
            guard let date = change.date, DateHelper.date(from: date).map({ DateHelper.key(for: $0) == date }) == true, change.slot != nil else { throw AgentError.invalid("请指定有效日期和餐次") }
        }
        if change.kind == .shopping {
            let date = change.date ?? DateHelper.todayKey
            guard DateHelper.date(from: date).map({ DateHelper.key(for: $0) == date }) == true else {
                throw AgentError.invalid("请指定有效的购物日期")
            }
            change.date = date
        }
        if change.kind == .complete, let date = change.date, let slot = change.slot {
            guard store.mealPlans[date]?[slot]?.isEmpty == false else { throw AgentError.invalid("这餐还没有菜单") }
            guard !store.isMealCompleted(dateKey: date, slot: slot) else { throw AgentError.invalid("这餐已标记完成") }
        }
        if change.kind == .schedule || change.kind == .shopping {
            guard let input = change.proposal else { throw AgentError.invalid("缺少餐单") }
            let proposal = RecipeLibrary.verified(input)
            try recipePolicy.restricted(by: store.agentState).validate(proposal.source)
            change.proposal = proposal
            let evaluation = try MealBalanceService.evaluate(proposal, store: store)
            guard evaluation.status == .checked else { throw AgentError.invalid(evaluation.findings.joined(separator: "；")) }
        }
        if change.kind == .checkout {
            guard let items = change.purchases, !items.isEmpty,
                  Set(items.compactMap(\.shoppingItemID)).count == items.count,
                  items.allSatisfy({ line in line.quantityValue > 0 && line.unitPrice.isFinite && line.unitPrice >= 0 && store.shoppingState.items.contains(where: { $0.id == line.shoppingItemID && $0.name == line.name && $0.unit == line.unit }) }) else { throw AgentError.invalid("采购明细必须对应有效购物项，并包含实际数量和单价") }
        }
        if change.kind == .deleteMeals {
            guard let targets = change.mealTargets, !targets.isEmpty, targets.count <= 28,
                  targets.allSatisfy({ store.mealPlans[$0.date]?[$0.slot] != nil }) else { throw AgentError.invalid("请指定要删除的现有菜单") }
        }
        if change.kind == .profile {
            guard let profile = change.profile,
                  profile.servings.map({ (1...30).contains($0) }) ?? true,
                  profile.minutes.map({ (1...480).contains($0) }) ?? true else { throw AgentError.invalid("家庭档案无效") }
        }
        change.expectedState = try store.agentSnapshot().fingerprint()
        return change
    }
    func commit(_ change: KitchenChange) throws -> ActionReceipt {
        try Task.checkCancellation()
        if let receipt = store.agentState.receipts.first(where: { $0.id == change.id }) { return receipt }
        guard try store.agentSnapshot().matchesFingerprint(change.expectedState) else { throw AgentError.invalid("厨房数据已变化，请重新生成变更后再执行") }
        let validated = try prepare(change)
        let before = store.agentSnapshot()
        var result: ActionReceipt!
        try store.atomicAgentWrite {
            switch validated.kind {
            case .schedule:
                let proposal = validated.proposal!; let date = validated.date!; let slot = validated.slot!
                store.assignMeal(proposal.title, dateKey: date, slot: slot, ingredients: proposal.ingredients.map { RecipeIngredient(name: $0.name, quantity: $0.quantity, unit: $0.unit, currentQuantity: "", shortageQuantity: 0, needToBuy: false) })
                store.agentState.entries[date + ":" + slot.rawValue] = MealPlanEntry(proposal: proposal, date: date, slot: slot)
                if validated.addShopping == true {
                    try addShopping(proposal, day: date, selected: validated.shoppingIngredients)
                }
            case .shopping:
                try addShopping(validated.proposal!, day: validated.date ?? DateHelper.todayKey,
                                selected: validated.shoppingIngredients)
            case .complete:
                _ = store.completeMeal(dateKey: validated.date!, slot: validated.slot!)
            case .checkout:
                guard store.checkoutShoppingTrip(lineItems: validated.purchases!) else { throw AgentError.invalid("结算未完成") }
            case .deleteMeals:
                for target in validated.mealTargets! { store.updateMeal("", dateKey: target.date, slot: target.slot) }
            case .profile: store.agentState.profile = validated.profile!
            }
            result = ActionReceipt(id: validated.id, summary: validated.summary, before: before, after: try store.agentSnapshot().fingerprint())
            store.agentState.receipts.append(result)
            store.agentState.trimReceipts()
        }
        return result
    }
    private func addShopping(_ proposal: MealProposal, day: String, selected: [MealIngredient]? = nil) throws {
        let evaluation = try MealBalanceService.evaluate(proposal, store: store)
        let items = (selected ?? evaluation.missing).map { ingredient -> RecipeIngredient in
            let pending = store.shoppingState.items.filter { !$0.isChecked && $0.unit == ingredient.unit && KitchenData.isSameTrackedIngredient($0.name, ingredient.name) }.reduce(0) { $0 + $1.quantityValue }
            let shortage = max(0, ingredient.quantity - pending)
            return RecipeIngredient(name: ingredient.name, quantity: ingredient.quantity, unit: ingredient.unit, currentQuantity: "", shortageQuantity: shortage, needToBuy: shortage > 0)
        }
        _ = store.syncMissingIngredientsToShoppingList(items, preferredDay: day)
    }
    func undo(_ id: UUID, operationID: UUID? = nil) throws -> String {
        try Task.checkCancellation()
        if let operationID, let replay = store.agentState.undoReceipts?[operationID] { return replay.summary }
        guard let index = store.agentState.receipts.firstIndex(where: { $0.id == id }) else { throw AgentError.invalid("找不到操作记录") }
        let receipt = store.agentState.receipts[index]
        if receipt.undone { return "该操作已撤销" }
        guard try store.agentSnapshot().matchesFingerprint(receipt.after) else { throw AgentError.invalid("操作后数据已被修改，无法安全撤销，请在厨房页面调整") }
        let summary = "已撤销：" + receipt.summary
        try store.atomicAgentWrite {
            store.restoreAgentSnapshot(receipt.before)
            store.agentState.receipts[index].undone = true
            if let operationID {
                var commands = store.agentState.undoReceipts ?? [:]
                commands[operationID] = UndoReceipt(targetID: id, summary: summary)
                store.agentState.undoReceipts = commands
            }
        }
        return summary
    }
}
