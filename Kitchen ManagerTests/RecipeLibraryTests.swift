import XCTest
@testable import Kitchen_Manager

@MainActor
final class RecipeLibraryTests: XCTestCase {
    func emptyStore() -> KitchenStore {
        let store = KitchenStore(inMemory: true)
        store.inventoryItems = []; store.shoppingState.items = []; store.mealPlans = [:]; store.mealIngredients = [:]; store.completedMeals = [:]
        store.agentState.profile = HouseholdProfile()
        return store
    }

    func stock(_ name: String, _ quantity: String, _ unit: String, expiry: String? = nil) -> InventoryItem {
        InventoryItem(name: name, quantity: quantity, unit: unit, category: KitchenData.categoryGuess(for: name), unitPrice: nil, threshold: nil, expiryDate: expiry, freshnessDays: 3, addedDate: DateHelper.todayKey, usageSuggestion: "")
    }

    func toolResponse(_ tool: String, payload: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["choices": [["message": [
            "role": "assistant",
            "tool_calls": [["id": UUID().uuidString, "type": "function", "function": ["name": tool, "arguments": payload]]]
        ]]]])
    }

    func testLibraryDataMatchesInventoryRules() {
        let recipes = RecipeLibrary.recipes
        XCTAssertGreaterThanOrEqual(recipes.count, 40)
        XCTAssertEqual(Set(recipes.map(\.id)).count, recipes.count)
        var names: [String: String] = [:]
        for recipe in recipes {
            for name in [recipe.name] + recipe.aliases {
                let key = KitchenData.normalizedIngredientName(name)
                XCTAssertNil(names[key], "\(name) 同时属于 \(names[key] ?? "") 和 \(recipe.id)")
                names[key] = recipe.id
            }
            XCTAssertFalse(recipe.ingredients.isEmpty, recipe.id)
            XCTAssertFalse(recipe.steps.isEmpty, recipe.id)
            XCTAssertGreaterThan(recipe.minutes, 0, recipe.id)
            XCTAssertTrue(RecipeLibrary.servingsRange.contains(recipe.servings), recipe.id)
            for item in recipe.ingredients {
                XCTAssertGreaterThan(item.quantity, 0, recipe.id)
                XCTAssertEqual(item.unit, KitchenData.unitGuess(for: item.name), "\(recipe.id) 的 \(item.name) 单位应与库存默认单位一致")
                XCTAssertNotEqual(KitchenData.categoryGuess(for: item.name), "其他", "\(recipe.id) 的 \(item.name) 没有已知分类")
            }
            let text = (recipe.pantry + recipe.steps).joined()
            XCTAssertFalse(text.contains("适量"), recipe.id)
            XCTAssertEqual(RecipeLibrary.match(dishName: recipe.name)?.id, recipe.id)
        }
    }

    func testEveryCuratedDishPassesLocalEvaluation() throws {
        let store = emptyStore()
        for recipe in RecipeLibrary.recipes {
            let dish = RecipeLibrary.dish(for: recipe, servings: recipe.servings)
            let proposal = RecipeLibrary.verified(MealProposal(id: UUID(), servings: nil, minutes: nil, dishes: [dish]))
            XCTAssertEqual(proposal.source?.kind, .curated, recipe.id)
            let evaluation = try MealBalanceService.evaluate(proposal, store: store)
            XCTAssertEqual(evaluation.status, .checked, recipe.id)
            XCTAssertFalse(evaluation.findings.contains { $0.contains("分类未知") }, recipe.id)
            XCTAssertTrue(evaluation.findings.contains("菜谱来源：内置菜谱库"), recipe.id)
        }
    }

    func testScalingKeepsWholeItemsWholeAndNotesPantryScaling() throws {
        let eggs = try XCTUnwrap(RecipeLibrary.recipe(id: "tomato-scrambled-eggs"))
        XCTAssertEqual(RecipeLibrary.scaledIngredients(eggs, servings: 1).map(\.quantity), [1, 2])
        XCTAssertEqual(RecipeLibrary.scaledIngredients(eggs, servings: 3).map(\.quantity), [3, 5])
        let cabbage = try XCTUnwrap(RecipeLibrary.recipe(id: "hand-torn-cabbage"))
        XCTAssertEqual(RecipeLibrary.scaledIngredients(cabbage, servings: 1).first?.quantity, 0.5)
        XCTAssertEqual(RecipeLibrary.scaledIngredients(cabbage, servings: 6).first?.quantity, 1.5)
        XCTAssertFalse(RecipeLibrary.formattedSteps(eggs, servings: 2).contains("按比例"))
        XCTAssertTrue(RecipeLibrary.formattedSteps(eggs, servings: 4).contains("按比例"))
    }

    func testSearchPrefersStockAndExpiringItemsAndHidesExclusions() {
        let store = emptyStore()
        let tomorrow = DateHelper.key(for: Calendar.current.date(byAdding: .day, value: 1, to: Date())!)
        store.inventoryItems = [stock("番茄", "2", "个", expiry: tomorrow), stock("鸡蛋", "3", "个")]

        let result = RecipeLibrary.search(RecipeLibrary.SearchRequest(limit: 3), store: store)
        XCTAssertEqual(result.results.count, 3)
        XCTAssertTrue(result.results.contains { $0.recipeID == "tomato-scrambled-eggs" })
        XCTAssertTrue(result.results.allSatisfy { $0.missing.isEmpty && $0.usesExpiring == ["番茄"] })

        let byName = RecipeLibrary.search(RecipeLibrary.SearchRequest(query: "西红柿炒鸡蛋"), store: store)
        XCTAssertEqual(byName.results.first?.recipeID, "tomato-scrambled-eggs")

        func visibleIDs(excluding exclusions: [String]) -> Set<String> {
            store.agentState.profile.exclusions = exclusions
            return Set(RecipeLibrary.rankedMatches(RecipeLibrary.SearchRequest(), store: store).matches.map(\.recipe.id))
        }
        XCTAssertFalse(visibleIDs(excluding: ["鸡蛋"]).contains("tomato-scrambled-eggs"))
        XCTAssertFalse(visibleIDs(excluding: ["花生"]).contains("kung-pao-chicken"))
        let noSeafood = visibleIDs(excluding: ["海鲜"])
        XCTAssertFalse(noSeafood.contains("steamed-sea-bass"))
        XCTAssertFalse(noSeafood.contains("poached-shrimp"))
        XCTAssertTrue(noSeafood.contains("yuxiang-shredded-pork"))
        let noSpice = visibleIDs(excluding: ["辣"])
        XCTAssertFalse(noSpice.contains("mapo-tofu"))
        XCTAssertTrue(noSpice.contains("garlic-broccoli"))
        XCTAssertGreaterThan(RecipeLibrary.search(RecipeLibrary.SearchRequest(), store: store).hiddenByExclusions, 0)
    }

    func testSearchRequestToleratesStringEncodedFields() throws {
        let request = try JSONDecoder().decode(RecipeLibrary.SearchRequest.self, from: Data(#"{"ingredients":"番茄,鸡蛋","maxMinutes":"15","limit":"2"}"#.utf8))
        XCTAssertEqual(request.ingredients, ["番茄", "鸡蛋"])
        XCTAssertEqual(request.maxMinutes, 15)
        let result = RecipeLibrary.search(request, store: emptyStore())
        XCTAssertLessThanOrEqual(result.results.count, 2)
        XCTAssertTrue(result.results.allSatisfy { $0.minutes <= 15 })
    }

    func testDecoderFillsLibraryContentAndIgnoresModelEdits() throws {
        let payload = #"{"servings":3,"source":{"kind":"curated"},"dishes":[{"recipeID":"tomato-scrambled-eggs","name":"假菜名","ingredients":[{"name":"鸡蛋","quantity":99,"unit":"个"}],"steps":"随便炒"}]}"#
        let proposal = try MealProposalDecoder.decode(Data(payload.utf8))
        let recipe = try XCTUnwrap(RecipeLibrary.recipe(id: "tomato-scrambled-eggs"))
        XCTAssertEqual(proposal.dishes[0].name, "番茄炒蛋")
        XCTAssertEqual(proposal.dishes[0].ingredients, RecipeLibrary.scaledIngredients(recipe, servings: 3))
        XCTAssertEqual(proposal.dishes[0].steps, RecipeLibrary.formattedSteps(recipe, servings: 3))
        XCTAssertEqual(proposal.dishes[0].source?.identifier, "tomato-scrambled-eggs")
        XCTAssertEqual(proposal.source?.kind, .curated)
        XCTAssertEqual(proposal.minutes, recipe.minutes)

        XCTAssertThrowsError(try MealProposalDecoder.decode(Data(#"{"dishes":[{"recipeID":"made-up-dish"}]}"#.utf8)))
    }

    func testMixedOrTamperedProposalsAreDrafts() throws {
        let mixed = try MealProposalDecoder.decode(Data(#"{"dishes":[{"recipeID":"garlic-broccoli"},{"name":"自创汤","ingredients":[{"name":"豆腐","quantity":1,"unit":"盒"}],"steps":"煮"}]}"#.utf8))
        XCTAssertEqual(mixed.source?.kind, .modelDraft)
        XCTAssertEqual(mixed.dishes.map { $0.source?.kind }, [.curated, .modelDraft])
        XCTAssertEqual(RecipeLibrary.verified(mixed).source?.kind, .modelDraft)

        var tampered = try MealProposalDecoder.decode(Data(#"{"dishes":[{"recipeID":"garlic-broccoli"}]}"#.utf8))
        XCTAssertEqual(RecipeLibrary.verified(tampered).source?.kind, .curated)
        tampered.dishes[0].steps = "改过的做法"
        XCTAssertEqual(RecipeLibrary.verified(tampered).source?.kind, .modelDraft)
        XCTAssertEqual(RecipeLibrary.verified(tampered).dishes[0].source, .modelDraft)
    }

    func testDraftsOffStillSchedulesLibraryDishEndToEnd() async throws {
        let store = emptyStore()
        store.agentState.transport = .nativeTools
        store.agentState.allowsModelDrafts = false
        var calls = 0
        let client = ModelClient(send: { request, _, _ in
            calls += 1
            let messages = try XCTUnwrap(request["messages"] as? [[String: Any]])
            if calls == 1 {
                let system = try XCTUnwrap(messages.first?["content"] as? String)
                XCTAssertTrue(system.contains("当前设置不允许模型草案"))
                let tools = try XCTUnwrap(request["tools"] as? [[String: Any]])
                let names = tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
                XCTAssertTrue(names.contains("search_recipes") && names.contains("get_recipe"))
                return try self.toolResponse("search_recipes", payload: ["query": "西红柿炒蛋"])
            }
            let last = try XCTUnwrap(messages.last?["content"] as? String)
            let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any])
            switch calls {
            case 2:
                let id = try XCTUnwrap((result["results"] as? [[String: Any]])?.first?["recipeID"] as? String)
                return try self.toolResponse("get_recipe", payload: ["recipeID": id])
            case 3:
                let id = try XCTUnwrap(result["recipeID"] as? String)
                return try self.toolResponse("evaluate_meal_proposal", payload: ["servings": 2, "dishes": [["recipeID": id]]])
            default:
                let proposalID = try XCTUnwrap(result["proposalID"] as? String)
                return try self.toolResponse("prepare_kitchen_change", payload: [
                    "kind": "schedule", "date": DateHelper.todayKey, "slot": "dinner", "proposalID": proposalID
                ])
            }
        })
        let runtime = DietAgentRuntime(store: store, client: client)
        let reply = try await runtime.run(prompt: "今晚做番茄炒蛋", history: [])
        XCTAssertTrue(reply.text.contains("待确认"))
        XCTAssertEqual(calls, 4)
        XCTAssertEqual(runtime.pending?.proposal?.source?.kind, .curated)
        _ = try runtime.confirmPending()
        let entry = try XCTUnwrap(store.agentState.entries[DateHelper.todayKey + ":dinner"])
        XCTAssertEqual(entry.proposal.source?.kind, .curated)
        XCTAssertEqual(entry.proposal.dishes.first?.pantry?.isEmpty, false)

        let draft = MealProposal(id: UUID(), servings: 2, minutes: 10, dishes: [MealDish(id: UUID(), name: "自创炒蛋", ingredients: [MealIngredient(name: "鸡蛋", quantity: 2, unit: "个")], steps: "炒")])
        XCTAssertThrowsError(try ActionExecutor(store: store).prepare(KitchenChange(id: UUID(), kind: .schedule, proposal: draft, date: DateHelper.todayKey, slot: .lunch)))
        store.agentState.allowsModelDrafts = nil
        XCTAssertNoThrow(try ActionExecutor(store: store).prepare(KitchenChange(id: UUID(), kind: .schedule, proposal: draft, date: DateHelper.todayKey, slot: .lunch)))
    }

    func testLegacyAssistantUsesLibraryBeforeTheModel() async throws {
        let store = emptyStore()
        store.inventoryItems = [stock("番茄", "2", "个"), stock("鸡蛋", "6", "个")]
        let recipe = try await AIChefEngine.recipe(for: "西红柿炒鸡蛋", inventory: store.inventoryItems, store: store)
        XCTAssertEqual(recipe.dish, "番茄炒蛋")
        XCTAssertEqual(recipe.source.kind, .curated)
        XCTAssertTrue(recipe.canCookNow)

        let suggestions = try await AIChefEngine.suggestions(from: store.inventoryItems, store: store)
        XCTAssertEqual(suggestions.count, 3)
        XCTAssertTrue(suggestions.allSatisfy { $0.source.kind == .curated })

        store.agentState.allowsModelDrafts = false
        do {
            _ = try await AIChefEngine.recipe(for: "佛跳墙", inventory: store.inventoryItems, store: store)
            XCTFail("Expected library-only rejection")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("内置菜谱库里没有"))
        }
    }

    func testLegacyAssignmentStoresVerifiedLibraryDish() throws {
        let store = emptyStore()
        let recipe = try XCTUnwrap(RecipeLibrary.recipe(id: "garlic-spinach"))
        store.assignMeal(recipe.name, dateKey: DateHelper.todayKey, slot: .lunch, source: RecipeLibrary.source(for: recipe))
        let entry = try XCTUnwrap(store.agentState.entries[DateHelper.todayKey + ":lunch"])
        XCTAssertEqual(entry.proposal.source?.kind, .curated)
        XCTAssertFalse(entry.proposal.dishes[0].steps.isEmpty)

        store.assignMeal("手写菜", dateKey: DateHelper.todayKey, slot: .dinner)
        XCTAssertNil(store.agentState.entries[DateHelper.todayKey + ":dinner"]?.proposal.source)
    }
}
