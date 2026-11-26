import SwiftUI

enum AIChefEngine {
    
    // MARK: - API Response Models
    private struct IngredientPayload: Codable {
        let name: String
        let quantity: Double
        let unit: String
    }

    private struct APIRecipeResponse: Codable {
        let dish: String
        let tips: String
        let ingredients: [IngredientPayload]
    }
    
    private struct APISuggestionsResponse: Codable {
        let suggestions: [SuggestionPayload]
        
        struct SuggestionPayload: Codable {
            let dish: String
            let reason: String
            let ingredients: [IngredientPayload]
        }
    }
    
    // MARK: - Core Networking
    
    private static func callOpenAI(
        systemPrompt: String,
        userPrompt: String,
        apiKey: String,
        baseURL: String,
        model: String
    ) async throws -> Data {
        try await ModelClient().send([
            "model": model,
            "messages": [["role": "system", "content": systemPrompt], ["role": "user", "content": userPrompt]],
            "response_format": ["type": "json_object"], "temperature": 0.7
        ], apiKey, baseURL)
    }

    private static func assistantContent(from data: Data) throws -> String {
        do {
            return try AgentResponseParser.assistantContent(from: data)
        } catch let error as AgentError {
            throw error
        } catch {
            throw NSError(domain: "AIChefEngine", code: 500, userInfo: [NSLocalizedDescriptionKey: "AI 返回的数据格式无法解析。"])
        }
    }

    // MARK: - Public API

    static func recipe(for dish: String, inventory: [InventoryItem], store: KitchenStore) async throws -> AIRecipeResult {
        if let recipe = RecipeLibrary.match(dishName: dish) {
            return AIRecipeResult(
                dish: recipe.name,
                ingredients: curatedIngredients(recipe, inventory: inventory),
                tips: "约 \(recipe.minutes) 分钟 · 常备：" + recipe.pantry.prefix(4).joined(separator: "、"),
                source: RecipeLibrary.source(for: recipe)
            )
        }
        guard store.agentState.allowsModelDrafts != false else {
            throw AgentError.invalid("内置菜谱库里没有「\(dish)」。当前只使用内置菜谱，可以换个菜名，或在设置里允许模型草案。")
        }
        let systemPrompt = AgentHarness.default.modulePrompt(task: """
        为用户提供的菜名写一份家常做法。内置菜谱库里没有这道菜，这份做法会标为模型草案，不得声称来自书籍、作者、网站或权威机构。
        做法必须围绕用户现有库存和可解释的食材数量，不能使用“适量”替代数量；单位不明确时选择常见家庭单位并保持一致。
        你必须以严格的 JSON 格式输出，且根节点必须是一个 Object。
        不要输出 Markdown，不要使用“适量”，数量必须是数字。
        JSON 格式要求如下：
        {
          "dish": "标准化的菜品名称",
          "tips": "一句话烹饪核心技巧（少于30字），用你的口吻，但要具体可做",
          "ingredients": [
            { "name": "食材1名称", "quantity": 1.5, "unit": "个/克/勺等" }
          ]
        }
        """)
        
        let data = try await callOpenAI(
            systemPrompt: systemPrompt,
            userPrompt: "请提供【\(dish)】的食谱。",
            apiKey: store.aiApiKey,
            baseURL: store.aiBaseURL,
            model: store.aiModel
        )
        
        let content = try assistantContent(from: data)
        guard let contentData = content.data(using: .utf8) else {
            throw NSError(domain: "AIChefEngine", code: 500, userInfo: [NSLocalizedDescriptionKey: "AI 返回的数据格式无法解析。"])
        }
        
        let apiResponse = try JSONDecoder().decode(APIRecipeResponse.self, from: contentData)
        
        let mappedIngredients = apiResponse.ingredients.map { payload in
            ingredientStatus(name: payload.name, quantity: payload.quantity, unit: payload.unit, inventory: inventory)
        }
        
        return AIRecipeResult(dish: apiResponse.dish, ingredients: mappedIngredients, tips: apiResponse.tips, source: .modelDraft)
    }

    /// Library dishes that use current stock come first; the model only fills
    /// remaining slots, and only when drafts are allowed.
    static func suggestions(from inventory: [InventoryItem], store: KitchenStore) async throws -> [AISuggestion] {
        let curated = RecipeLibrary.rankedMatches(RecipeLibrary.SearchRequest(), store: store).matches
            .filter { !$0.availableNames.isEmpty }
            .prefix(3)
            .map { match in
                AISuggestion(
                    dish: match.recipe.name,
                    ingredients: curatedIngredients(match.recipe, inventory: inventory),
                    reason: curatedReason(match),
                    source: RecipeLibrary.source(for: match.recipe)
                )
            }
        if curated.count >= 3 || store.agentState.allowsModelDrafts == false { return Array(curated) }
        if !curated.isEmpty && store.aiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return Array(curated) }
        let drafts: [AISuggestion]
        do {
            drafts = try await modelSuggestions(from: inventory, store: store)
        } catch {
            if curated.isEmpty { throw error }
            drafts = []
        }
        let extra = drafts.filter { draft in !curated.contains { $0.dish == draft.dish } }.prefix(3 - curated.count)
        return Array(curated) + extra
    }

    private static func curatedIngredients(_ recipe: CuratedRecipe, inventory: [InventoryItem]) -> [RecipeIngredient] {
        recipe.ingredients.map { ingredientStatus(name: $0.name, quantity: $0.quantity, unit: $0.unit, inventory: inventory) }
    }

    private static func curatedReason(_ match: RecipeLibrary.Match) -> String {
        if !match.expiring.isEmpty { return "先用掉临期的" + match.expiring.joined(separator: "、") }
        if match.missing.isEmpty { return "库存就够做" }
        return "用上" + match.availableNames.joined(separator: "、") + "，缺 \(match.missing.count) 样"
    }

    private static func modelSuggestions(from inventory: [InventoryItem], store: KitchenStore) async throws -> [AISuggestion] {
        let inventoryContext = inventory.map { "\($0.name)(\($0.quantity)\($0.unit))" }.joined(separator: ", ")
        
        let systemPrompt = AgentHarness.default.modulePrompt(task: """
        根据用户提供的现有食材库存，推荐合适的家常菜。推荐结果由应用标注为模型草案，不要声称来自外部来源。
        可以优先使用易过期的食材。推荐的菜品可以需要少量额外购买的食材，但主要应基于现有食材。
        对每道菜都要列出做这道菜的核心食材，数量必须是数字，不要写“适量”，不要输出 Markdown。
        必须以严格的 JSON 格式输出，且根节点必须是一个 Object。
        JSON 格式要求：
        {
          "suggestions": [
            {
              "dish": "菜品名称",
              "reason": "推荐理由（结合库存或时令，少于20字），用你的口吻",
              "ingredients": [
                { "name": "食材1名称", "quantity": 1.5, "unit": "个/克/勺等" }
              ]
            }
          ]
        }
        """)
        
        let data = try await callOpenAI(
            systemPrompt: systemPrompt,
            userPrompt: "当前库存：\(inventoryContext.isEmpty ? "空" : inventoryContext)。请推荐今天的菜单。",
            apiKey: store.aiApiKey,
            baseURL: store.aiBaseURL,
            model: store.aiModel
        )
        
        let content = try assistantContent(from: data)
        guard let contentData = content.data(using: .utf8) else {
            throw NSError(domain: "AIChefEngine", code: 500, userInfo: [NSLocalizedDescriptionKey: "AI 返回的数据格式无法解析。"])
        }
        
        let apiResponse = try JSONDecoder().decode(APISuggestionsResponse.self, from: contentData)

        return apiResponse.suggestions
            .map { suggestion in
                AISuggestion(
                    dish: suggestion.dish,
                    ingredients: suggestion.ingredients.map { payload in
                        ingredientStatus(
                            name: payload.name,
                            quantity: payload.quantity,
                            unit: payload.unit,
                            inventory: inventory
                        )
                    },
                    reason: suggestion.reason,
                    source: .modelDraft
                )
            }
            .sorted { lhs, rhs in
                if lhs.canCookNow != rhs.canCookNow {
                    return lhs.canCookNow && !rhs.canCookNow
                }
                if lhs.missingIngredients.count != rhs.missingIngredients.count {
                    return lhs.missingIngredients.count < rhs.missingIngredients.count
                }
                return lhs.dish < rhs.dish
            }
    }

    private static func ingredientStatus(name: String, quantity: Double, unit: String, inventory: [InventoryItem]) -> RecipeIngredient {
        if let item = inventory.first(where: { KitchenData.isSameTrackedIngredient($0.name, name) }) {
            let currentValue = Double(item.quantity) ?? 0
            let unitsMatch = item.unit == unit
            let shortageQuantity = unitsMatch ? max(quantity - currentValue, 0) : quantity
            return RecipeIngredient(
                name: name,
                quantity: quantity,
                unit: unit,
                currentQuantity: "\(item.quantity)\(item.unit)",
                shortageQuantity: shortageQuantity,
                needToBuy: shortageQuantity > 0
            )
        }

        return RecipeIngredient(
            name: name,
            quantity: quantity,
            unit: unit,
            currentQuantity: "无",
            shortageQuantity: quantity,
            needToBuy: true
        )
    }
}
