import Foundation

/// A recipe owned and reviewed by the app.  The model can only reference it
/// by ID; the app supplies its ingredients, steps and provenance.
struct CuratedRecipe: Identifiable, Equatable {
    let id: String
    let name: String
    var aliases: [String] = []
    let tags: [String]
    let servings: Int
    let minutes: Int
    /// Inventory-tracked ingredients, written in the app's default inventory units.
    let ingredients: [MealIngredient]
    /// Seasonings, aromatics and staples assumed to be stocked; not checked against inventory.
    let pantry: [String]
    let steps: [String]
}

enum RecipeLibrary {
    static let version = "2026.11"
    static let servingsRange = 1...30

    static func recipe(id: String) -> CuratedRecipe? {
        byID[id.trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    /// Exact dish-name or alias lookup, used before asking a model to draft a recipe.
    static func match(dishName: String) -> CuratedRecipe? {
        let target = KitchenData.normalizedIngredientName(dishName)
        guard !target.isEmpty else { return nil }
        return recipes.first { recipe in
            ([recipe.name] + recipe.aliases).contains { KitchenData.normalizedIngredientName($0) == target }
        }
    }

    static var allTags: [String] {
        var seen = Set<String>()
        return recipes.flatMap(\.tags).filter { seen.insert($0).inserted }
    }

    static func source(for recipe: CuratedRecipe) -> AgentRecipeSource {
        AgentRecipeSource(kind: .curated, title: recipe.name, identifier: recipe.id, note: "内置菜谱 v" + version)
    }

    static func scaledIngredients(_ recipe: CuratedRecipe, servings: Int) -> [MealIngredient] {
        let factor = Double(servings) / Double(recipe.servings)
        return recipe.ingredients.map { item in
            // Whole-count items stay whole (no 1.5 eggs); fractional items round to halves.
            let step = item.quantity.rounded() == item.quantity ? 1.0 : 0.5
            let quantity = max(step, ((item.quantity * factor) / step).rounded() * step)
            return MealIngredient(name: item.name, quantity: quantity, unit: item.unit)
        }
    }

    static func formattedSteps(_ recipe: CuratedRecipe, servings: Int) -> String {
        var lines = recipe.steps.enumerated().map { "\($0.offset + 1). \($0.element)" }
        if servings != recipe.servings {
            lines.append("注：常备调料和步骤里的克数按 \(recipe.servings) 人份写，现为 \(servings) 人份，请按比例增减。")
        }
        return lines.joined(separator: "\n")
    }

    static func dish(for recipe: CuratedRecipe, servings: Int, id: UUID = UUID()) -> MealDish {
        MealDish(
            id: id,
            name: recipe.name,
            ingredients: scaledIngredients(recipe, servings: servings),
            steps: formattedSteps(recipe, servings: servings),
            pantry: recipe.pantry,
            source: source(for: recipe)
        )
    }

    /// A proposal is curated only when every dish is.  Mixed proposals stay
    /// model drafts so draft policy still applies to the whole plan.
    static func proposalSource(for dishes: [MealDish]) -> AgentRecipeSource {
        guard !dishes.isEmpty, dishes.allSatisfy({ $0.source?.kind == .curated }) else { return .modelDraft }
        return AgentRecipeSource(kind: .curated, identifier: dishes.compactMap(\.source?.identifier).joined(separator: ","))
    }

    /// Re-derives provenance from library content.  A dish keeps `curated`
    /// only if it is byte-for-byte what the library would produce, so stored
    /// or edited proposals cannot claim a source they no longer match.
    static func verified(_ proposal: MealProposal) -> MealProposal {
        var result = proposal
        result.dishes = proposal.dishes.map { dish in
            var dish = dish
            if dish.source?.kind == .curated,
               let id = dish.source?.identifier,
               let recipe = recipe(id: id) {
                let expected = self.dish(for: recipe, servings: proposal.servings ?? recipe.servings, id: dish.id)
                if dish.name == expected.name, dish.ingredients == expected.ingredients,
                   dish.steps == expected.steps, dish.pantry == expected.pantry {
                    dish.source = expected.source
                    return dish
                }
            }
            dish.source = .modelDraft
            return dish
        }
        result.source = proposalSource(for: result.dishes)
        return result
    }

    // MARK: - Search

    struct SearchRequest: Decodable {
        var query: String?
        var ingredients: [String]?
        var tags: [String]?
        var maxMinutes: Int?
        var servings: Int?
        var limit: Int?

        init(query: String? = nil, ingredients: [String]? = nil, tags: [String]? = nil, maxMinutes: Int? = nil, servings: Int? = nil, limit: Int? = nil) {
            self.query = query
            self.ingredients = ingredients
            self.tags = tags
            self.maxMinutes = maxMinutes
            self.servings = servings
            self.limit = limit
        }

        private enum Keys: String, CodingKey { case query, ingredients, tags, maxMinutes, servings, limit }

        /// Models often send lists as comma-separated strings and numbers as strings.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            query = try? container.decodeIfPresent(String.self, forKey: .query)
            ingredients = Self.list(container, .ingredients)
            tags = Self.list(container, .tags)
            maxMinutes = Self.integer(container, .maxMinutes)
            servings = Self.integer(container, .servings)
            limit = Self.integer(container, .limit)
        }

        private static func list(_ container: KeyedDecodingContainer<Keys>, _ key: Keys) -> [String]? {
            if let values = try? container.decodeIfPresent([String].self, forKey: key) { return values }
            guard let text = try? container.decodeIfPresent(String.self, forKey: key) else { return nil }
            return text.components(separatedBy: CharacterSet(charactersIn: ",，、 ")).filter { !$0.isEmpty }
        }

        private static func integer(_ container: KeyedDecodingContainer<Keys>, _ key: Keys) -> Int? {
            if let value = try? container.decodeIfPresent(Int.self, forKey: key) { return value }
            guard let text = try? container.decodeIfPresent(String.self, forKey: key) else { return nil }
            return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    struct Match {
        let recipe: CuratedRecipe
        let servings: Int
        let ingredients: [MealIngredient]
        let missing: [MealIngredient]
        let expiring: [String]
        let score: Int

        var availableNames: [String] {
            ingredients.filter { item in !missing.contains(where: { $0.name == item.name }) }.map(\.name)
        }
    }

    struct SearchHit: Encodable {
        let recipeID: String
        let name: String
        let servings: Int
        let minutes: Int
        let tags: [String]
        let ingredients: [String]
        let missing: [String]
        let usesExpiring: [String]
    }

    struct SearchResult: Encodable {
        let libraryVersion: String
        let total: Int
        let hiddenByExclusions: Int
        let results: [SearchHit]
        let note: String
    }

    static func rankedMatches(_ request: SearchRequest, store: KitchenStore) -> (matches: [Match], hiddenByExclusions: Int) {
        let normalize = KitchenData.normalizedIngredientName
        let query = normalize(request.query ?? "")
        let wanted = (request.ingredients ?? []).map(normalize).filter { !$0.isEmpty }
        let tags = (request.tags ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let profile = store.agentState.profile
        let exclusions = profile.exclusions.map(normalize).filter { !$0.isEmpty }
        let requestedServings = request.servings ?? profile.servings
        let soon = DateHelper.key(for: Calendar.current.date(byAdding: .day, value: 2, to: Date()) ?? Date())
        let usable = store.inventoryItems.filter(MealBalanceService.isUsable)
        let expiringNames = usable.filter { ($0.expiryDate ?? "9999") <= soon }.map(\.name)

        var hidden = 0
        var matches: [Match] = []
        for recipe in recipes {
            if let maxMinutes = request.maxMinutes, recipe.minutes > maxMinutes { continue }
            if !tags.allSatisfy(recipe.tags.contains) { continue }
            var score = 0
            if !query.isEmpty {
                let names = ([recipe.name] + recipe.aliases).map(normalize)
                if names.contains(query) { score += 100 }
                else if names.contains(where: { $0.contains(query) || query.contains($0) }) { score += 60 }
                else if recipe.ingredients.contains(where: { normalize($0.name).contains(query) || query.contains(normalize($0.name)) }) { score += 30 }
                else if recipe.tags.contains(where: { query.contains($0) }) { score += 20 }
                else { continue }
            }
            let wantedHits = wanted.filter { want in
                recipe.ingredients.contains { normalize($0.name).contains(want) || want.contains(normalize($0.name)) }
            }.count
            if !wanted.isEmpty && wantedHits == 0 { continue }
            if conflicts(recipe, exclusions: exclusions) { hidden += 1; continue }

            let servings = requestedServings.flatMap { servingsRange.contains($0) ? $0 : nil } ?? recipe.servings
            let ingredients = scaledIngredients(recipe, servings: servings)
            let missing = ingredients.compactMap { item -> MealIngredient? in
                let available = usable
                    .filter { $0.unit == item.unit && KitchenData.isSameTrackedIngredient($0.name, item.name) }
                    .reduce(0) { $0 + max(0, $1.quantityValue.isFinite ? $1.quantityValue : 0) }
                let shortage = item.quantity - available
                return shortage > 0 ? MealIngredient(name: item.name, quantity: shortage, unit: item.unit) : nil
            }
            let expiring = ingredients.map(\.name).filter { name in
                expiringNames.contains { KitchenData.isSameTrackedIngredient($0, name) }
            }
            score += wantedHits * 25 + (ingredients.count - missing.count) * 10 - missing.count * 5 + expiring.count * 15
            matches.append(Match(recipe: recipe, servings: servings, ingredients: ingredients, missing: missing, expiring: expiring, score: score))
        }
        matches.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.missing.count != rhs.missing.count { return lhs.missing.count < rhs.missing.count }
            if lhs.recipe.minutes != rhs.recipe.minutes { return lhs.recipe.minutes < rhs.recipe.minutes }
            return lhs.recipe.id < rhs.recipe.id
        }
        return (matches, hidden)
    }

    static func search(_ request: SearchRequest, store: KitchenStore) -> SearchResult {
        let ranked = rankedMatches(request, store: store)
        let limit = min(max(request.limit ?? 8, 1), 12)
        let hits = ranked.matches.prefix(limit).map { match in
            SearchHit(
                recipeID: match.recipe.id,
                name: match.recipe.name,
                servings: match.servings,
                minutes: match.recipe.minutes,
                tags: match.recipe.tags,
                ingredients: match.ingredients.map { "\($0.name) \($0.quantity.cleanString)\($0.unit)" },
                missing: match.missing.map { "\($0.name) \($0.quantity.cleanString)\($0.unit)" },
                usesExpiring: match.expiring
            )
        }
        return SearchResult(
            libraryVersion: version,
            total: ranked.matches.count,
            hiddenByExclusions: ranked.hiddenByExclusions,
            results: Array(hits),
            note: hits.isEmpty
                ? "内置菜谱库中没有符合条件的菜。可放宽条件再查，或如实告诉用户。"
                : "已排除与家庭忌口冲突的菜；missing 为库存不足的主料，常备调料不核对库存。"
        )
    }

    // MARK: - Detail

    struct DetailRequest {
        let recipeID: String
        let servings: Int?

        init(recipeID: String, servings: Int? = nil) {
            self.recipeID = recipeID
            self.servings = servings
        }

        init(payload: Data) throws {
            guard let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
                throw AgentError.invalid("get_recipe 的 payload 必须是 JSON 对象")
            }
            guard let id = (object["recipeID"] ?? object["recipeId"] ?? object["recipe_id"] ?? object["id"]) as? String,
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AgentError.invalid("get_recipe 需要 recipeID")
            }
            recipeID = id
            if let number = object["servings"] as? Int { servings = number }
            else if let text = object["servings"] as? String { servings = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            else { servings = nil }
        }
    }

    struct RecipeDetail: Encodable {
        let recipeID: String
        let name: String
        let servings: Int
        let minutes: Int
        let tags: [String]
        let ingredients: [MealIngredient]
        let pantry: [String]
        let steps: String
        let source: AgentRecipeSource
        let usage: String
    }

    static func detail(_ request: DetailRequest) throws -> RecipeDetail {
        guard let recipe = recipe(id: request.recipeID) else {
            throw AgentError.invalid("内置菜谱库里没有 ID 为 \(request.recipeID) 的菜谱，请先用 search_recipes 查询")
        }
        let servings = request.servings ?? recipe.servings
        guard servingsRange.contains(servings) else { throw AgentError.invalid("人数必须在 1 到 30 之间") }
        return RecipeDetail(
            recipeID: recipe.id,
            name: recipe.name,
            servings: servings,
            minutes: recipe.minutes,
            tags: recipe.tags,
            ingredients: scaledIngredients(recipe, servings: servings),
            pantry: recipe.pantry,
            steps: formattedSteps(recipe, servings: servings),
            source: source(for: recipe),
            usage: "在 evaluate_meal_proposal 的 dishes[] 中写 {\"recipeID\":\"\(recipe.id)\"}，应用会按餐单人数填入以上用料和步骤。"
        )
    }

    // MARK: - Exclusions

    static func conflicts(_ recipe: CuratedRecipe, exclusions: [String]) -> Bool {
        guard !exclusions.isEmpty else { return false }
        let excludedCategories = Set(exclusions).intersection(KitchenData.categories.filter { $0 != "其他" })
        let names = recipe.ingredients.map(\.name) + recipe.pantry
        if names.contains(where: { excludedCategories.contains(KitchenData.categoryGuess(for: $0)) }) { return true }
        let text = KitchenData.normalizedIngredientName(([recipe.name] + recipe.tags + names + recipe.steps).joined())
        return exclusions.contains(where: text.contains)
    }

    // MARK: - Data

    private static let byID: [String: CuratedRecipe] = Dictionary(recipes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    private static func item(_ name: String, _ quantity: Double, _ unit: String) -> MealIngredient {
        MealIngredient(name: name, quantity: quantity, unit: unit)
    }

    static let recipes: [CuratedRecipe] = [
        // MARK: 蛋类家常
        CuratedRecipe(
            id: "tomato-scrambled-eggs", name: "番茄炒蛋", aliases: ["西红柿炒鸡蛋", "西红柿炒蛋", "番茄炒鸡蛋"],
            tags: ["家常", "快手", "下饭"], servings: 2, minutes: 15,
            ingredients: [item("番茄", 2, "个"), item("鸡蛋", 3, "个")],
            pantry: ["食用油 2 汤匙", "盐 2 克", "白糖 5 克", "葱 1 根"],
            steps: [
                "番茄顶部划十字，开水烫 30 秒后去皮切块；鸡蛋加一小撮盐打散，葱切葱花。",
                "热锅倒 1 汤匙油，油热后倒入蛋液，凝固成大块立即盛出。",
                "补少许油，下番茄中火翻炒 2–3 分钟，压出汤汁，加盐和白糖调味。",
                "倒回鸡蛋翻匀，撒葱花出锅。"
            ]),
        CuratedRecipe(
            id: "chive-scrambled-eggs", name: "韭菜炒鸡蛋", aliases: ["韭菜炒蛋"],
            tags: ["家常", "快手", "下饭"], servings: 2, minutes: 10,
            ingredients: [item("韭菜", 1, "束"), item("鸡蛋", 3, "个")],
            pantry: ["食用油 2 汤匙", "盐 2 克"],
            steps: [
                "韭菜洗净沥干，切 3 厘米段；鸡蛋加一小撮盐打散。",
                "热油下蛋液，炒至八成熟盛出。",
                "原锅大火下韭菜快炒 30 秒至变软，加盐。",
                "倒回鸡蛋翻匀即出锅，韭菜久炒会出水变老。"
            ]),
        CuratedRecipe(
            id: "zucchini-eggs", name: "西葫芦炒鸡蛋", aliases: ["西葫芦炒蛋"],
            tags: ["家常", "快手", "清淡"], servings: 2, minutes: 15,
            ingredients: [item("西葫芦", 1, "根"), item("鸡蛋", 2, "个")],
            pantry: ["食用油 2 汤匙", "盐 2 克", "蒜 2 瓣"],
            steps: [
                "西葫芦对半切开后切薄片；鸡蛋打散，蒜切末。",
                "热油炒散鸡蛋，凝固后盛出。",
                "补少许油炒香蒜末，下西葫芦大火炒 2 分钟至微软。",
                "倒回鸡蛋，加盐翻匀出锅。"
            ]),
        CuratedRecipe(
            id: "onion-eggs", name: "洋葱炒鸡蛋", aliases: ["洋葱炒蛋"],
            tags: ["家常", "快手", "下饭"], servings: 2, minutes: 15,
            ingredients: [item("洋葱", 1, "个"), item("鸡蛋", 3, "个")],
            pantry: ["食用油 2 汤匙", "盐 2 克", "生抽 1 茶匙"],
            steps: [
                "洋葱切丝；鸡蛋打散。",
                "热油炒散鸡蛋，凝固后盛出。",
                "原锅中火炒洋葱丝 2 分钟至透明出甜味。",
                "倒回鸡蛋，加盐和生抽翻匀出锅。"
            ]),
        CuratedRecipe(
            id: "steamed-egg-custard", name: "蒸水蛋", aliases: ["鸡蛋羹", "蒸蛋", "蒸鸡蛋"],
            tags: ["清淡", "快手", "早餐"], servings: 2, minutes: 15,
            ingredients: [item("鸡蛋", 3, "个")],
            pantry: ["温水约 250 毫升", "盐 1 克", "生抽 1 茶匙", "香油 1/2 茶匙"],
            steps: [
                "鸡蛋加盐打散，倒入约 1.5 倍蛋液量的温水搅匀，过筛并撇去浮沫。",
                "碗口盖盘子或扎了小孔的保鲜膜。",
                "水开后放入锅中，中小火蒸 8–10 分钟，至晃动时中心不再流动。",
                "出锅后淋生抽和香油。"
            ]),
        // MARK: 素菜
        CuratedRecipe(
            id: "hot-sour-potato-shreds", name: "酸辣土豆丝", aliases: ["土豆丝", "醋溜土豆丝", "青椒土豆丝"],
            tags: ["素菜", "快手", "下饭", "微辣"], servings: 2, minutes: 20,
            ingredients: [item("土豆", 2, "个"), item("青椒", 1, "个")],
            pantry: ["食用油 2 汤匙", "干辣椒 3 个", "白醋 1 汤匙", "盐 2 克", "蒜 2 瓣"],
            steps: [
                "土豆去皮切细丝，清水冲洗两遍去掉表面淀粉，泡水备用；青椒切丝，蒜切末。",
                "热油小火煸香蒜末和干辣椒。",
                "转大火下沥干的土豆丝翻炒 2 分钟，沿锅边淋入白醋。",
                "加青椒丝和盐再炒 30 秒，土豆丝断生仍爽脆即出锅。"
            ]),
        CuratedRecipe(
            id: "di-san-xian", name: "地三鲜",
            tags: ["素菜", "下饭"], servings: 2, minutes: 30,
            ingredients: [item("土豆", 1, "个"), item("茄子", 1, "根"), item("青椒", 1, "个")],
            pantry: ["食用油 4 汤匙", "生抽 1 汤匙", "蚝油 1 汤匙", "白糖 5 克", "淀粉 1 茶匙", "蒜 3 瓣"],
            steps: [
                "土豆、茄子切滚刀块，青椒掰成小块；生抽、蚝油、糖、淀粉加 3 汤匙水调成料汁。",
                "中火多放些油，把土豆块煎至表面金黄、筷子能扎透，盛出。",
                "茄子下锅炒软后盛出。",
                "留底油炒香蒜末，倒回土豆、茄子和青椒，淋入料汁大火翻炒至收汁。"
            ]),
        CuratedRecipe(
            id: "braised-eggplant", name: "红烧茄子", aliases: ["烧茄子"],
            tags: ["素菜", "下饭"], servings: 2, minutes: 25,
            ingredients: [item("茄子", 2, "根")],
            pantry: ["食用油 3 汤匙", "生抽 1.5 汤匙", "老抽 1 茶匙", "白糖 10 克", "淀粉 1 茶匙", "蒜 4 瓣"],
            steps: [
                "茄子切滚刀块，撒少许盐拌匀静置 10 分钟，挤去渗出的水分；蒜切末。",
                "生抽、老抽、糖、淀粉加 4 汤匙水调成料汁。",
                "热油中火把茄子炒软，表面微焦。",
                "下蒜末炒香，倒入料汁翻炒至汤汁浓稠包裹茄子。"
            ]),
        CuratedRecipe(
            id: "hand-torn-cabbage", name: "手撕包菜", aliases: ["炝炒包菜", "手撕卷心菜"],
            tags: ["素菜", "快手", "下饭", "微辣"], servings: 2, minutes: 15,
            ingredients: [item("包菜", 0.5, "个")],
            pantry: ["食用油 2 汤匙", "干辣椒 3 个", "蒜 3 瓣", "生抽 1 汤匙", "陈醋 1 茶匙", "盐 1 克"],
            steps: [
                "包菜用手撕成小片，洗净后彻底沥干；蒜切片。",
                "热油小火煸香蒜片和干辣椒。",
                "转最大火下包菜快速翻炒 1–2 分钟至边缘微焦变软。",
                "沿锅边淋生抽和醋，加盐翻匀出锅。"
            ]),
        CuratedRecipe(
            id: "garlic-broccoli", name: "蒜蓉西兰花", aliases: ["清炒西兰花", "炒西兰花"],
            tags: ["素菜", "清淡", "快手"], servings: 2, minutes: 15,
            ingredients: [item("西兰花", 1, "个")],
            pantry: ["蒜 4 瓣", "食用油 1 汤匙", "盐 2 克", "蚝油 1 茶匙"],
            steps: [
                "西兰花掰成小朵，淡盐水浸泡 10 分钟后冲净；蒜切末。",
                "水开后加几滴油和少许盐，下西兰花焯 1 分钟，捞出沥干。",
                "小火炒香蒜末，倒入西兰花大火翻炒，加盐和蚝油炒匀出锅。"
            ]),
        CuratedRecipe(
            id: "oyster-sauce-lettuce", name: "蚝油生菜",
            tags: ["素菜", "清淡", "快手"], servings: 2, minutes: 10,
            ingredients: [item("生菜", 1, "束")],
            pantry: ["蚝油 1.5 汤匙", "生抽 1 茶匙", "白糖 3 克", "淀粉 1 茶匙", "蒜 3 瓣", "食用油 1 汤匙"],
            steps: [
                "生菜掰开洗净；蚝油、生抽、糖、淀粉加 3 汤匙水调成料汁；蒜切末。",
                "水开后加几滴油，下生菜烫 20 秒，捞出沥干装盘。",
                "小火炒香蒜末，倒入料汁煮至浓稠，浇在生菜上。"
            ]),
        CuratedRecipe(
            id: "garlic-spinach", name: "蒜蓉菠菜", aliases: ["清炒菠菜", "炒菠菜"],
            tags: ["素菜", "清淡", "快手"], servings: 2, minutes: 10,
            ingredients: [item("菠菜", 1, "束")],
            pantry: ["蒜 3 瓣", "食用油 1 汤匙", "盐 1 克"],
            steps: [
                "菠菜洗净切段；水开后焯 30 秒去掉部分草酸，捞出挤干水分；蒜切末。",
                "小火炒香蒜末。",
                "下菠菜大火翻炒 30 秒，加盐出锅。"
            ]),
        CuratedRecipe(
            id: "mushroom-greens", name: "香菇青菜", aliases: ["香菇油菜", "香菇菜心"],
            tags: ["素菜", "清淡"], servings: 2, minutes: 15,
            ingredients: [item("青菜", 1, "束"), item("香菇", 6, "个")],
            pantry: ["蚝油 1 汤匙", "生抽 1 茶匙", "淀粉 1 茶匙", "蒜 2 瓣", "食用油 1 汤匙", "盐 1 克"],
            steps: [
                "青菜洗净对半切开；香菇去蒂切片；蒜切末。",
                "水开后加少许盐和油，青菜焯 30 秒捞出摆盘。",
                "热油炒香蒜末，下香菇炒软出汁，加蚝油、生抽和 3 汤匙水煮开。",
                "用淀粉加少许水勾薄芡，浇在青菜上。"
            ]),
        CuratedRecipe(
            id: "vinegar-napa-cabbage", name: "醋溜白菜", aliases: ["醋熘白菜"],
            tags: ["素菜", "快手", "下饭", "微辣"], servings: 2, minutes: 15,
            ingredients: [item("白菜", 0.5, "个")],
            pantry: ["陈醋 1.5 汤匙", "生抽 1 汤匙", "白糖 5 克", "淀粉 1 茶匙", "干辣椒 2 个", "蒜 2 瓣", "食用油 2 汤匙"],
            steps: [
                "白菜帮斜刀片成薄片，菜叶撕块，分开放；醋、生抽、糖、淀粉加 2 汤匙水调成料汁。",
                "热油煸香蒜末和干辣椒，先下白菜帮大火炒 1 分钟。",
                "再下菜叶炒至变软。",
                "淋入料汁快速翻匀，汤汁变稠即出锅。"
            ]),
        // MARK: 凉菜
        CuratedRecipe(
            id: "smashed-cucumber", name: "拍黄瓜", aliases: ["凉拌黄瓜"],
            tags: ["凉菜", "素菜", "快手", "清淡"], servings: 2, minutes: 10,
            ingredients: [item("黄瓜", 2, "根")],
            pantry: ["蒜 3 瓣", "盐 2 克", "陈醋 1 汤匙", "生抽 1 汤匙", "白糖 3 克", "香油 1 茶匙"],
            steps: [
                "黄瓜洗净，用刀面拍裂后切段，加盐腌 10 分钟，倒掉渗出的水。",
                "蒜拍碎切末，与醋、生抽、糖、香油调成汁。",
                "倒入黄瓜拌匀，现拌现吃。"
            ]),
        CuratedRecipe(
            id: "scallion-tofu", name: "小葱拌豆腐", aliases: ["凉拌豆腐"],
            tags: ["凉菜", "素菜", "快手", "清淡"], servings: 2, minutes: 10,
            ingredients: [item("豆腐", 1, "盒")],
            pantry: ["小葱 2 根", "盐 1 克", "生抽 1 茶匙", "香油 1 茶匙"],
            steps: [
                "豆腐切块，放入开水中烫 1 分钟去豆腥味，捞出放凉。",
                "小葱切细葱花。",
                "豆腐撒葱花，加盐、生抽和香油轻轻拌匀。"
            ]),
        // MARK: 豆腐与汤
        CuratedRecipe(
            id: "mapo-tofu", name: "麻婆豆腐",
            tags: ["荤菜", "下饭", "香辣"], servings: 2, minutes: 20,
            ingredients: [item("豆腐", 1, "盒"), item("猪肉末", 1, "份")],
            pantry: ["郫县豆瓣酱 1 汤匙", "花椒粉 1/2 茶匙", "生抽 1 茶匙", "淀粉 1 茶匙", "蒜 2 瓣", "姜 1 片", "葱 1 根", "食用油 2 汤匙"],
            steps: [
                "豆腐切 2 厘米方块，放入加了盐的开水中煮 1 分钟定型，捞出；姜蒜切末，葱切葱花。",
                "热油下肉末（约 100 克）炒散至变色出油，加豆瓣酱和姜蒜末小火炒出红油。",
                "加约 150 毫升水煮开，放入豆腐和生抽，中火煮 3 分钟。",
                "淀粉加水调匀，分两次勾芡，出锅撒花椒粉和葱花。"
            ]),
        CuratedRecipe(
            id: "mushroom-tofu-soup", name: "菌菇豆腐汤", aliases: ["蘑菇豆腐汤"],
            tags: ["汤羹", "清淡", "素菜"], servings: 2, minutes: 20,
            ingredients: [item("豆腐", 1, "盒"), item("蘑菇", 4, "个")],
            pantry: ["姜 2 片", "盐 2 克", "白胡椒粉 1/4 茶匙", "香油 1/2 茶匙", "葱 1 根", "食用油 1 汤匙"],
            steps: [
                "豆腐切小块，蘑菇切片，葱切葱花。",
                "热油炒香姜片，下蘑菇炒软。",
                "加约 800 毫升水煮开，放入豆腐，小火煮 8 分钟。",
                "加盐和白胡椒粉调味，淋香油、撒葱花。"
            ]),
        CuratedRecipe(
            id: "tomato-egg-soup", name: "番茄蛋汤", aliases: ["西红柿鸡蛋汤", "番茄鸡蛋汤", "西红柿蛋汤"],
            tags: ["汤羹", "快手", "清淡"], servings: 2, minutes: 15,
            ingredients: [item("番茄", 1, "个"), item("鸡蛋", 2, "个")],
            pantry: ["食用油 1 汤匙", "盐 2 克", "淀粉 1 茶匙", "葱 1 根", "香油 1/2 茶匙"],
            steps: [
                "番茄切小块，鸡蛋打散，葱切葱花。",
                "热油下番茄炒出汁，加约 700 毫升水煮开。",
                "淀粉加水调匀倒入汤中，再次煮开后关小火，细流淋入蛋液，稍等定型后轻推。",
                "加盐调味，淋香油、撒葱花。"
            ]),
        CuratedRecipe(
            id: "seaweed-egg-soup", name: "紫菜蛋花汤", aliases: ["紫菜汤"],
            tags: ["汤羹", "快手", "清淡"], servings: 2, minutes: 10,
            ingredients: [item("鸡蛋", 1, "个")],
            pantry: ["紫菜 5 克", "盐 2 克", "白胡椒粉 1/4 茶匙", "香油 1/2 茶匙", "葱 1 根"],
            steps: [
                "紫菜撕小片放入汤碗，加盐、白胡椒粉；鸡蛋打散，葱切葱花。",
                "烧开约 600 毫升水，关小火细流淋入蛋液，蛋花浮起即关火。",
                "把蛋花汤冲入汤碗，淋香油、撒葱花。"
            ]),
        CuratedRecipe(
            id: "corn-pork-rib-soup", name: "玉米排骨汤", aliases: ["排骨玉米汤"],
            tags: ["汤羹", "荤菜", "清淡"], servings: 2, minutes: 90,
            ingredients: [item("排骨", 1, "份"), item("玉米", 1, "根"), item("胡萝卜", 1, "根")],
            pantry: ["姜 3 片", "料酒 1 汤匙", "盐 3 克"],
            steps: [
                "排骨（约 500 克）冷水下锅，加姜片和料酒煮开，撇去浮沫后捞出洗净。",
                "玉米切段，胡萝卜切滚刀块。",
                "排骨和姜片放入锅中，加约 1.5 升热水，大火煮开后转小火炖 50 分钟。",
                "加入玉米和胡萝卜再炖 20 分钟，出锅前加盐。"
            ]),
        // MARK: 猪肉
        CuratedRecipe(
            id: "green-pepper-pork", name: "青椒肉丝", aliases: ["青椒炒肉丝", "青椒炒肉"],
            tags: ["荤菜", "下饭", "快手"], servings: 2, minutes: 20,
            ingredients: [item("猪肉", 1, "份"), item("青椒", 2, "个")],
            pantry: ["生抽 1 汤匙", "料酒 1 茶匙", "淀粉 1 茶匙", "食用油 2 汤匙", "盐 1 克", "蒜 2 瓣"],
            steps: [
                "猪瘦肉（约 200 克）切丝，加生抽、料酒、淀粉抓匀腌 10 分钟；青椒切丝，蒜切片。",
                "热油下肉丝快速滑炒至全部变色，盛出。",
                "原锅炒香蒜片，下青椒丝大火炒 1 分钟，加盐。",
                "倒回肉丝翻匀，肉丝熟透即出锅。"
            ]),
        CuratedRecipe(
            id: "yuxiang-shredded-pork", name: "鱼香肉丝",
            tags: ["荤菜", "下饭", "微辣"], servings: 2, minutes: 25,
            ingredients: [item("猪肉", 1, "份"), item("胡萝卜", 1, "根"), item("青椒", 1, "个")],
            pantry: ["郫县豆瓣酱 1 汤匙", "干木耳 5 克（提前泡发）", "陈醋 1.5 汤匙", "白糖 15 克", "生抽 1 汤匙", "淀粉 2 茶匙", "姜 1 片", "蒜 3 瓣", "葱 1 根", "食用油 3 汤匙"],
            steps: [
                "猪瘦肉（约 200 克）切丝，加 1 茶匙淀粉和少许生抽抓匀；胡萝卜、青椒、泡发的木耳切丝；姜蒜葱切末。",
                "醋、糖、生抽、1 茶匙淀粉加 3 汤匙水调成鱼香汁。",
                "热油滑炒肉丝至变色盛出；原锅下豆瓣酱和姜蒜末炒出红油。",
                "下胡萝卜、木耳、青椒丝大火炒 1 分钟，倒回肉丝，淋鱼香汁翻炒至浓稠，撒葱花出锅。"
            ]),
        CuratedRecipe(
            id: "minced-pork-eggplant", name: "肉末茄子", aliases: ["肉沫茄子"],
            tags: ["荤菜", "下饭", "微辣"], servings: 2, minutes: 25,
            ingredients: [item("茄子", 2, "根"), item("猪肉末", 1, "份")],
            pantry: ["郫县豆瓣酱 1 汤匙", "生抽 1 汤匙", "白糖 5 克", "淀粉 1 茶匙", "蒜 4 瓣", "葱 1 根", "食用油 3 汤匙"],
            steps: [
                "茄子切条，撒少许盐静置 10 分钟后挤干水分；蒜切末，葱切葱花。",
                "热油中火把茄子炒软盛出。",
                "原锅下肉末（约 100 克）炒散变色，加豆瓣酱和蒜末炒出红油。",
                "倒回茄子，加生抽、糖和 3 汤匙水炒匀，淀粉加水勾薄芡，撒葱花出锅。"
            ]),
        CuratedRecipe(
            id: "braised-pork-belly", name: "红烧肉", aliases: ["家常红烧肉"],
            tags: ["荤菜", "下饭"], servings: 2, minutes: 90,
            ingredients: [item("五花肉", 1, "份")],
            pantry: ["冰糖 20 克", "生抽 2 汤匙", "老抽 1 汤匙", "料酒 2 汤匙", "姜 4 片", "葱 2 根", "八角 2 个", "香叶 2 片"],
            steps: [
                "五花肉（约 500 克）切 3 厘米方块，冷水下锅，加姜片和料酒煮开焯水，捞出洗净。",
                "锅中不放油，小火把肉块煸至表面微黄出油，盛出并倒掉多余的油。",
                "留少许油小火炒化冰糖至琥珀色，倒回肉块翻炒上色。",
                "加生抽、老抽、葱姜和香料，倒入热水没过肉块，煮开后转小火炖 60 分钟。",
                "大火收汁至浓稠发亮，期间勤翻防糊。"
            ]),
        CuratedRecipe(
            id: "twice-cooked-pork", name: "回锅肉",
            tags: ["荤菜", "下饭", "香辣"], servings: 2, minutes: 40,
            ingredients: [item("五花肉", 1, "份"), item("青椒", 2, "个")],
            pantry: ["郫县豆瓣酱 1.5 汤匙", "甜面酱 1 茶匙", "生抽 1 茶匙", "白糖 3 克", "姜 3 片", "葱 1 根", "料酒 1 汤匙", "蒜 3 瓣", "食用油 1 汤匙"],
            steps: [
                "五花肉（约 300 克）整块冷水下锅，加姜片、葱段和料酒煮 20 分钟，至筷子能扎透，捞出放凉后切薄片。",
                "青椒切块，蒜切片。",
                "少油中小火把肉片煸至微卷出油。",
                "肉片拨到一边，下豆瓣酱和甜面酱炒出红油，再与肉片炒匀。",
                "加青椒、蒜片、生抽和糖，大火翻炒 1 分钟出锅。"
            ]),
        CuratedRecipe(
            id: "sweet-sour-pork-tenderloin", name: "糖醋里脊",
            tags: ["荤菜", "下饭"], servings: 2, minutes: 30,
            ingredients: [item("里脊", 1, "份")],
            pantry: ["番茄酱 3 汤匙", "白醋 1 汤匙", "白糖 15 克", "淀粉 50 克", "盐 1 克", "料酒 1 茶匙", "食用油 400 毫升（油炸用）"],
            steps: [
                "里脊（约 250 克）切 1 厘米粗条，加盐和料酒腌 10 分钟。",
                "淀粉加约 40 毫升水调成能挂住筷子的浓糊，放入肉条裹匀。",
                "油烧至筷子插入四周冒密集小泡（约 160°C），逐条下锅炸 3 分钟定型捞出；油温升高后复炸 1 分钟至金黄。",
                "锅中留少许油，下番茄酱、白醋、糖和 3 汤匙水，小火熬至浓稠冒大泡。",
                "倒入肉条快速翻匀，立刻出锅。热油操作时远离儿童，锅边不要有水。"
            ]),
        // MARK: 禽肉
        CuratedRecipe(
            id: "kung-pao-chicken", name: "宫保鸡丁", aliases: ["宫爆鸡丁"],
            tags: ["荤菜", "下饭", "微辣"], servings: 2, minutes: 25,
            ingredients: [item("鸡胸肉", 1, "份"), item("黄瓜", 1, "根")],
            pantry: ["花生米 30 克", "干辣椒 6 个", "花椒 1 茶匙", "生抽 1 汤匙", "陈醋 1 汤匙", "白糖 10 克", "料酒 1 茶匙", "淀粉 2 茶匙", "葱 1 根", "姜 1 片", "蒜 2 瓣", "食用油 3 汤匙"],
            steps: [
                "鸡胸肉（约 250 克）切 1.5 厘米丁，加料酒、少许生抽和 1 茶匙淀粉腌 10 分钟；黄瓜切丁，葱姜蒜切末。",
                "生抽、醋、糖、1 茶匙淀粉加 2 汤匙水调成碗汁。",
                "冷油小火炒花生米至微黄盛出；再小火煸香干辣椒和花椒。",
                "转大火下鸡丁炒至完全变白熟透，加葱姜蒜和黄瓜丁翻炒。",
                "倒入碗汁炒至浓稠，最后加入花生米翻匀。"
            ]),
        CuratedRecipe(
            id: "potato-braised-chicken", name: "土豆烧鸡腿", aliases: ["土豆烧鸡", "土豆炖鸡腿", "土豆烧鸡块"],
            tags: ["荤菜", "下饭"], servings: 2, minutes: 45,
            ingredients: [item("鸡腿", 1, "份"), item("土豆", 2, "个"), item("胡萝卜", 1, "根")],
            pantry: ["生抽 2 汤匙", "老抽 1 茶匙", "料酒 1 汤匙", "冰糖 10 克", "姜 3 片", "葱 1 根", "八角 1 个", "食用油 2 汤匙", "盐 2 克"],
            steps: [
                "鸡腿（约 2 只、500 克）剁块，冷水下锅加料酒焯水，捞出洗净；土豆、胡萝卜切滚刀块。",
                "少油小火炒化冰糖，下鸡块翻炒上色，加姜葱、八角、生抽和老抽炒匀。",
                "加热水没过鸡块，煮开后转小火炖 15 分钟。",
                "加入土豆和胡萝卜再炖 15 分钟，至土豆软糯。",
                "大火收汁，加盐调味；切开最厚的鸡块确认没有血水再出锅。"
            ]),
        CuratedRecipe(
            id: "cola-chicken-wings", name: "可乐鸡翅",
            tags: ["荤菜", "下饭"], servings: 2, minutes: 30,
            ingredients: [item("鸡翅", 1, "份")],
            pantry: ["可乐 330 毫升", "生抽 2 汤匙", "老抽 1 茶匙", "料酒 1 汤匙", "姜 3 片", "食用油 1 汤匙"],
            steps: [
                "鸡翅（约 8 个）两面各划两刀，冷水下锅加姜片和料酒焯水，捞出擦干。",
                "少油中火把鸡翅两面煎至金黄。",
                "倒入可乐、生抽和老抽，煮开后转小火炖 15 分钟。",
                "大火收汁至浓稠挂在鸡翅上，最后阶段勤翻防糊。"
            ]),
        CuratedRecipe(
            id: "asparagus-chicken", name: "芦笋炒鸡胸肉", aliases: ["芦笋鸡胸肉", "芦笋炒鸡胸"],
            tags: ["荤菜", "清淡", "快手"], servings: 2, minutes: 20,
            ingredients: [item("鸡胸肉", 1, "份"), item("芦笋", 8, "根")],
            pantry: ["黑胡椒 1/2 茶匙", "生抽 1 汤匙", "淀粉 1 茶匙", "料酒 1 茶匙", "蒜 2 瓣", "食用油 2 汤匙", "盐 1 克"],
            steps: [
                "鸡胸肉（约 250 克）切片，加生抽、料酒、淀粉抓匀腌 10 分钟；芦笋削去老根切段，蒜切片。",
                "芦笋放入加了盐的开水中焯 1 分钟，捞出沥干。",
                "热油下鸡肉片炒至全部变白熟透。",
                "加蒜片和芦笋翻炒，撒盐和黑胡椒炒匀出锅。"
            ]),
        // MARK: 牛肉
        CuratedRecipe(
            id: "tomato-beef-brisket", name: "番茄炖牛腩", aliases: ["番茄牛腩", "西红柿炖牛腩", "西红柿牛腩"],
            tags: ["荤菜", "汤羹", "下饭"], servings: 2, minutes: 120,
            ingredients: [item("牛腩", 1, "份"), item("番茄", 3, "个"), item("洋葱", 1, "个")],
            pantry: ["番茄酱 2 汤匙", "姜 3 片", "料酒 2 汤匙", "冰糖 10 克", "八角 1 个", "盐 3 克", "食用油 2 汤匙"],
            steps: [
                "牛腩（约 500 克）切 3 厘米块，冷水下锅加姜片和料酒焯水，撇去浮沫后捞出洗净。",
                "番茄 2 个切块、1 个切丁；洋葱切块。",
                "热油炒香洋葱，下番茄块和番茄酱炒成浓酱。",
                "放入牛腩、八角和冰糖，加热水没过 3 厘米，煮开后转小火炖 90 分钟至软烂。",
                "加入番茄丁再煮 10 分钟，加盐调味。"
            ]),
        CuratedRecipe(
            id: "onion-beef", name: "洋葱炒牛肉", aliases: ["洋葱牛肉"],
            tags: ["荤菜", "下饭", "快手"], servings: 2, minutes: 20,
            ingredients: [item("牛肉", 1, "份"), item("洋葱", 1, "个")],
            pantry: ["生抽 1 汤匙", "蚝油 1 汤匙", "淀粉 1 茶匙", "黑胡椒 1/2 茶匙", "食用油 2 汤匙"],
            steps: [
                "牛肉（约 250 克）逆着纹理切薄片，加生抽、淀粉和 1 汤匙水抓匀，再拌入 1 茶匙油腌 15 分钟；洋葱切丝。",
                "大火热油，下牛肉片快速滑炒至变色，盛出。",
                "原锅炒洋葱丝至微软透明。",
                "倒回牛肉，加蚝油和黑胡椒大火翻炒 30 秒出锅。"
            ]),
        // MARK: 水产
        CuratedRecipe(
            id: "steamed-sea-bass", name: "清蒸鲈鱼", aliases: ["清蒸鱼"],
            tags: ["海鲜", "清淡", "荤菜"], servings: 2, minutes: 25,
            ingredients: [item("鲈鱼", 1, "份")],
            pantry: ["蒸鱼豉油 2 汤匙", "姜 4 片", "葱 2 根", "料酒 1 汤匙", "食用油 2 汤匙"],
            steps: [
                "鲈鱼（约 1 条、600 克）去鳞去内脏洗净，两面各斜划三刀，抹料酒，鱼肚和刀口塞入姜片和葱段。",
                "水开后放入，大火蒸 8–10 分钟，至鱼眼凸出、鱼肉能轻松离骨，关火焖 2 分钟。",
                "倒掉盘中蒸出的汤水，拣去姜葱，铺上新切的葱丝，淋蒸鱼豉油。",
                "油烧至冒烟，浇在葱丝上激出香味。"
            ]),
        CuratedRecipe(
            id: "poached-shrimp", name: "白灼虾", aliases: ["水煮虾", "白灼大虾"],
            tags: ["海鲜", "清淡", "快手"], servings: 2, minutes: 15,
            ingredients: [item("虾", 1, "份")],
            pantry: ["姜 3 片", "葱 1 根", "料酒 1 汤匙", "生抽 2 汤匙", "蒜 2 瓣", "香油 1 茶匙"],
            steps: [
                "鲜虾（约 400 克）剪去虾须，挑出虾线洗净。",
                "锅中水加姜片、葱段和料酒煮沸，下虾大火煮 1–2 分钟，虾身全部变红弯曲即捞出。",
                "生抽加蒜末和香油调成蘸汁。"
            ]),
        CuratedRecipe(
            id: "shrimp-scrambled-eggs", name: "滑蛋虾仁", aliases: ["虾仁炒蛋", "虾仁炒鸡蛋"],
            tags: ["海鲜", "快手", "清淡"], servings: 2, minutes: 15,
            ingredients: [item("虾仁", 1, "份"), item("鸡蛋", 4, "个")],
            pantry: ["盐 2 克", "淀粉 1 茶匙", "料酒 1 茶匙", "葱 1 根", "食用油 2 汤匙"],
            steps: [
                "虾仁（约 150 克）擦干，加少许盐、料酒、淀粉抓匀腌 10 分钟；鸡蛋加盐打散，葱切葱花。",
                "热油把虾仁炒至全部变色卷曲，盛出放入蛋液中。",
                "锅中再加少许油，中小火倒入虾仁蛋液，用铲子由外向内推，蛋液七八成凝固即关火。",
                "撒葱花，借余温推匀出锅。"
            ]),
        CuratedRecipe(
            id: "broccoli-shrimp", name: "西兰花炒虾仁", aliases: ["虾仁西兰花"],
            tags: ["海鲜", "清淡"], servings: 2, minutes: 20,
            ingredients: [item("虾仁", 1, "份"), item("西兰花", 1, "个")],
            pantry: ["蒜 3 瓣", "盐 2 克", "料酒 1 茶匙", "淀粉 1 茶匙", "蚝油 1 茶匙", "食用油 2 汤匙"],
            steps: [
                "虾仁（约 150 克）加料酒和淀粉抓匀；西兰花掰小朵，淡盐水泡 10 分钟后冲净；蒜切末。",
                "西兰花放入开水焯 1 分钟，捞出沥干。",
                "热油把虾仁炒至变色卷曲。",
                "下蒜末和西兰花大火翻炒，加盐和蚝油炒匀出锅。"
            ]),
        // MARK: 主食与早餐
        CuratedRecipe(
            id: "egg-fried-rice", name: "蛋炒饭", aliases: ["鸡蛋炒饭"],
            tags: ["主食", "快手"], servings: 2, minutes: 15,
            ingredients: [item("鸡蛋", 2, "个")],
            pantry: ["隔夜米饭 2 碗", "葱 2 根", "盐 2 克", "生抽 1 茶匙", "食用油 2 汤匙"],
            steps: [
                "米饭提前打散成粒（隔夜冷饭最好）；鸡蛋打散，葱切葱花。",
                "热油下蛋液快速划散，炒成小块。",
                "下米饭大火翻炒 3 分钟，压散结块，至米粒干爽跳动。",
                "加盐、生抽和葱花炒匀出锅。"
            ]),
        CuratedRecipe(
            id: "tomato-egg-noodles", name: "番茄鸡蛋面", aliases: ["西红柿鸡蛋面", "番茄蛋面"],
            tags: ["主食", "家常"], servings: 2, minutes: 20,
            ingredients: [item("番茄", 2, "个"), item("鸡蛋", 2, "个")],
            pantry: ["面条 200 克", "盐 2 克", "生抽 1 汤匙", "白糖 3 克", "葱 1 根", "食用油 2 汤匙"],
            steps: [
                "番茄去皮切块，鸡蛋打散，葱切葱花。",
                "炒散鸡蛋盛出；下番茄炒出汁，加生抽、糖和约 600 毫升水煮开成汤底。",
                "另起一锅水把面条煮至没有硬芯，捞入碗中。",
                "汤底加入鸡蛋和盐，煮开后浇在面上，撒葱花。"
            ]),
        CuratedRecipe(
            id: "milk-oatmeal", name: "牛奶燕麦粥", aliases: ["燕麦粥", "牛奶燕麦"],
            tags: ["早餐", "快手", "清淡"], servings: 2, minutes: 10,
            ingredients: [item("牛奶", 2, "盒")],
            pantry: ["燕麦片 80 克", "白糖或蜂蜜 10 克（可选）"],
            steps: [
                "牛奶（约 500 毫升）倒入小锅，加入燕麦片。",
                "小火边煮边搅 3–5 分钟至浓稠，注意别溢锅。",
                "按口味加糖或蜂蜜。"
            ]),
        CuratedRecipe(
            id: "french-toast", name: "法式吐司", aliases: ["西多士"],
            tags: ["早餐", "快手"], servings: 2, minutes: 15,
            ingredients: [item("鸡蛋", 2, "个"), item("牛奶", 0.5, "盒")],
            pantry: ["吐司 4 片", "黄油 10 克", "白糖 10 克"],
            steps: [
                "鸡蛋、牛奶和糖搅匀成蛋奶液。",
                "吐司两面各在蛋奶液中浸 5 秒。",
                "平底锅小火化开黄油，放入吐司，每面煎 1–2 分钟至金黄。"
            ])
    ]
}
