import CoreFoundation
import Foundation

enum AgentTransport: String, Codable, CaseIterable { case nativeTools, structuredJSON }
struct HouseholdProfile: Codable {
    var servings: Int?
    var exclusions: [String] = []
    var preferences: [String] = []
    var equipment: [String] = []
    var minutes: Int?
    var sourceMessage: String = ""
    var updatedAt: Date = Date()
}
/// Omitted fields keep their existing values; null clears an optional number.
struct HouseholdProfilePatch: Decodable {
    private let fields: KeyedDecodingContainer<Field>
    private enum Field: String, CodingKey { case servings, minutes, exclusions, preferences, equipment }

    init(from decoder: Decoder) throws {
        fields = try decoder.container(keyedBy: Field.self)
    }

    func applying(to existing: HouseholdProfile, prompt: String) throws -> HouseholdProfile {
        var profile = existing
        if fields.contains(.servings) { profile.servings = try fields.decodeIfPresent(Int.self, forKey: .servings) }
        if fields.contains(.minutes) { profile.minutes = try fields.decodeIfPresent(Int.self, forKey: .minutes) }
        profile.exclusions = try fields.decodeIfPresent([String].self, forKey: .exclusions) ?? existing.exclusions
        profile.preferences = try fields.decodeIfPresent([String].self, forKey: .preferences) ?? existing.preferences
        profile.equipment = try fields.decodeIfPresent([String].self, forKey: .equipment) ?? existing.equipment
        profile.sourceMessage = prompt
        profile.updatedAt = Date()
        return profile
    }
}
struct MealDish: Codable, Identifiable {
    var id: UUID
    var name: String
    var ingredients: [MealIngredient]
    var steps: String
    /// Stocked seasonings and staples; listed for cooking but not checked against inventory.
    var pantry: [String]? = nil
    /// Assigned by the app; `RecipeLibrary.verified` downgrades anything it cannot reproduce.
    var source: AgentRecipeSource? = nil
}
struct MealProposal: Codable, Identifiable {
    var id: UUID
    var servings: Int?
    var minutes: Int?
    var dishes: [MealDish]
    /// Provenance is optional for legacy/manual plans.  Model-created plans
    /// are normalized to `modelDraft` at the decoder boundary.
    var source: AgentRecipeSource? = nil
    var title: String { dishes.map(\.name).joined(separator: "、") }
    var ingredients: [MealIngredient] { dishes.flatMap(\.ingredients) }
}

/// Models frequently omit generated identifiers or encode numeric values as
/// strings even when the transport advertises JSON. Normalize these structural
/// differences and assign provenance at the boundary: a dish that references a
/// library `recipeID` gets the library's content, everything else is a model
/// draft. Model-supplied `source` fields are ignored. MealBalanceService
/// validates the decoded recipe.
enum MealProposalDecoder {
    static func decode(_ data: Data, existing: MealProposal? = nil) throws -> MealProposal {
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentError.invalid("餐单 payload 必须是 JSON 对象")
        }
        let object = unwrap(raw)
        guard let rawDishes = object["dishes"] as? [[String: Any]] else {
            throw AgentError.invalid("餐单缺少 dishes 数组")
        }

        let curated = try rawDishes.map { rawDish -> CuratedRecipe? in
            guard let id = recipeID(rawDish) else { return nil }
            guard let recipe = RecipeLibrary.recipe(id: id) else {
                throw AgentError.invalid("内置菜谱库里没有 ID 为 \(id) 的菜谱，请先用 search_recipes 查询")
            }
            return recipe
        }
        let names = rawDishes.enumerated().compactMap { index, rawDish in curated[index]?.name ?? string(rawDish["name"]) }
        let existingMatches = existing.map { candidate in
            uuid(object["id"]) == candidate.id || names.contains(where: { name in candidate.dishes.contains(where: { $0.name == name }) })
        } ?? false
        let proposalID = uuid(object["id"]) ?? (existingMatches ? existing?.id : nil) ?? UUID()
        let servings = try optionalInt(object["servings"], field: "人数")
        var minutes = try optionalInt(object["minutes"], field: "用时")
        if let servings, !RecipeLibrary.servingsRange.contains(servings) { throw AgentError.invalid("人数必须在 1 到 30 之间") }
        let dishes = try rawDishes.enumerated().map { index, rawDish -> MealDish in
            let name = curated[index]?.name ?? string(rawDish["name"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let matched = existingMatches ? existing?.dishes.first(where: { $0.name == name }) ?? existing?.dishes[safe: index] : nil
            let dishID = uuid(rawDish["id"]) ?? matched?.id ?? UUID()
            if let recipe = curated[index] {
                return RecipeLibrary.dish(for: recipe, servings: servings ?? recipe.servings, id: dishID)
            }
            let ingredients: [MealIngredient]
            if let rawIngredients = rawDish["ingredients"] as? [[String: Any]] {
                ingredients = try rawIngredients.map { rawIngredient in
                    guard let ingredientName = string(rawIngredient["name"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let unit = string(rawIngredient["unit"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !ingredientName.isEmpty, !unit.isEmpty,
                          let quantity = number(rawIngredient["quantity"]), quantity.isFinite else {
                        throw AgentError.invalid("食材需要有效名称、数量和单位")
                    }
                    return MealIngredient(name: ingredientName, quantity: quantity, unit: unit)
                }
            } else if rawDish["ingredients"] == nil || rawDish["ingredients"] is NSNull {
                ingredients = []
            } else {
                throw AgentError.invalid("菜品 ingredients 必须是数组")
            }
            return MealDish(id: dishID, name: name, ingredients: ingredients, steps: string(rawDish["steps"]) ?? "", source: .modelDraft)
        }
        let curatedMinutes = curated.compactMap { $0?.minutes }
        if minutes == nil, curatedMinutes.count == dishes.count { minutes = curatedMinutes.max() }
        return MealProposal(id: proposalID, servings: servings, minutes: minutes, dishes: dishes, source: RecipeLibrary.proposalSource(for: dishes))
    }

    private static func recipeID(_ rawDish: [String: Any]) -> String? {
        let value = string(rawDish["recipeID"] ?? rawDish["recipeId"] ?? rawDish["recipe_id"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    private static func unwrap(_ object: [String: Any]) -> [String: Any] {
        for key in ["proposal", "mealProposal", "meal"] {
            if let nested = object[key] as? [String: Any] { return nested }
        }
        return object
    }

    private static func uuid(_ value: Any?) -> UUID? {
        guard let value = value as? String else { return nil }
        return UUID(uuidString: value.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func string(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        return nil
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() {
            return value.doubleValue
        }
        if let value = value as? String { return Double(value.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func optionalInt(_ value: Any?, field: String) throws -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        guard let number = number(value), let integer = Int(exactly: number) else {
            throw AgentError.invalid(field + "必须是整数")
        }
        return integer
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

struct MealPlanEntry: Codable {
    var proposal: MealProposal
    var date: String
    var slot: MealSlot
}
struct AgentKitchenSnapshot: Codable {
    var inventory: [InventoryItem]
    var shopping: ShoppingState
    var plans: [String: [MealSlot: String]]
    var ingredients: [String: [MealSlot: [MealIngredient]]]
    var completed: [String: Set<MealSlot>]
    var budget: BudgetState
    var profile: HouseholdProfile
    var entries: [String: MealPlanEntry]
    var deductions: [String: [InventoryItem]]
    func matchesFingerprint(_ fingerprint: Data?) throws -> Bool {
        guard let fingerprint else { return false }
        let current = try self.fingerprint()
        if fingerprint == current { return true }

        // Older snapshots serialized the shopping weekday Set in arbitrary order.
        guard var legacy = try? JSONSerialization.jsonObject(with: fingerprint) as? [String: Any],
              var shopping = legacy["shopping"] as? [String: Any],
              let weekdays = shopping["fixedShopWeekdays"] as? [Int] else { return false }
        shopping["fixedShopWeekdays"] = weekdays.sorted()
        legacy["shopping"] = shopping
        return try JSONSerialization.data(withJSONObject: legacy, options: [.sortedKeys]) == current
    }

    func fingerprint() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        // Sets and enum-key dictionaries do not have canonical JSON ordering.
        let object: [String: Any] = [
            "inventory": try JSONSerialization.jsonObject(with: encoder.encode(inventory)),
            "shopping": try JSONSerialization.jsonObject(with: encoder.encode(shopping)),
            "plans": plans.mapValues { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) }) },
            "ingredients": try JSONSerialization.jsonObject(with: encoder.encode(ingredients.mapValues { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) }) })),
            "completed": completed.mapValues { $0.map(\.rawValue).sorted() },
            "budget": try JSONSerialization.jsonObject(with: encoder.encode(budget)),
            "profile": try JSONSerialization.jsonObject(with: encoder.encode(profile)),
            "entries": try JSONSerialization.jsonObject(with: encoder.encode(entries)),
            "deductions": try JSONSerialization.jsonObject(with: encoder.encode(deductions))]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
struct ActionReceipt: Codable, Identifiable {
    var id: UUID
    var summary: String
    var before: AgentKitchenSnapshot
    var after: Data
    var undone = false
}
struct UndoReceipt: Codable {
    var targetID: UUID
    var summary: String
}

struct AgentState: Codable {
    var version = 1
    var transport: AgentTransport = .nativeTools
    var profile = HouseholdProfile()
    var entries: [String: MealPlanEntry] = [:]
    var receipts: [ActionReceipt] = []
    var undoReceipts: [UUID: UndoReceipt]?
    var deductions: [String: [InventoryItem]] = [:]
    /// nil means allowed, for archives written before the setting existed.
    var allowsModelDrafts: Bool?

    static let receiptLimit = 32

    mutating func trimReceipts(limit: Int = AgentState.receiptLimit) {
        guard limit > 0, receipts.count > limit else { return }
        receipts = Array(receipts.suffix(limit))
    }
}
struct KitchenChange: Codable, Identifiable {
    enum Kind: String, Codable { case schedule, shopping, complete, profile, checkout, deleteMeals }
    var id: UUID
    var kind: Kind
    var proposal: MealProposal?
    var date: String?
    var slot: MealSlot?
    var addShopping: Bool?
    /// Optional subset of shortages selected by the legacy recipe assistant.
    /// Chat requests leave this nil and add all currently missing ingredients.
    var shoppingIngredients: [MealIngredient]?
    var profile: HouseholdProfile?
    var purchases: [PurchaseLineItem]?
    var mealTargets: [MealTarget]?
    struct MealTarget: Codable { var date: String; var slot: MealSlot }
    var expectedState: Data?
    var summary: String {
        // Receipts keep this text, so dates stay absolute ("11/12 周四") rather than "今天".
        let day = DateHelper.shortLabel(forKey:)
        switch kind {
        case .schedule: return "安排 \(date.map(day) ?? "") \(slot?.title ?? "")：\(proposal?.title ?? "")\(addShopping == true ? "，并补充购物清单" : "")"
        case .shopping: return "将 \(proposal?.title ?? "") 的缺货加入 \(day(date ?? DateHelper.todayKey)) 的购物清单"
        case .complete: return "标记 \(date.map(day) ?? "") \(slot?.title ?? "") 已做完并扣减库存"
        case .checkout: return "结算采购：" + (purchases ?? []).map { "\($0.name) \($0.quantity)\($0.unit)，单价 \($0.unitPrice.currencyText)" }.joined(separator: "；")
        case .deleteMeals: return "删除菜单：" + (mealTargets ?? []).map { "\(day($0.date)) \($0.slot.title)" }.joined(separator: "、")
        case .profile: return "更新家庭偏好：\(profile?.preferences.joined(separator: "、") ?? "")；忌口：\(profile?.exclusions.joined(separator: "、") ?? "")"
        }
    }
}
/// Model input contains references and patch fields only. It cannot set transaction state.
struct KitchenChangeRequest: Decodable {
    var kind: KitchenChange.Kind
    var proposalID: UUID?
    var date: String?
    var slot: MealSlot?
    var addShopping: Bool?
    var profile: HouseholdProfilePatch?
    var purchases: [PurchaseLineItem]?
    var mealTargets: [KitchenChange.MealTarget]?
}

enum AgentError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let message) = self { return message }; return nil }
}
