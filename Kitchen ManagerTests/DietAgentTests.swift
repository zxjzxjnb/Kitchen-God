import XCTest
@testable import Kitchen_Manager

@MainActor
final class DietAgentTests: XCTestCase {
    func proposal(quantity: Double = 2, unit: String = "个") -> MealProposal {
        MealProposal(id: UUID(), servings: 2, minutes: 20, dishes: [MealDish(id: UUID(), name: "番茄炒蛋", ingredients: [MealIngredient(name: "鸡蛋", quantity: quantity, unit: unit)], steps: "炒熟")])
    }
    func change(_ store: KitchenStore, kind: KitchenChange.Kind = .schedule, shopping: Bool = false) throws -> KitchenChange {
        try ActionExecutor(store: store).prepare(KitchenChange(id: UUID(), kind: kind, proposal: proposal(), date: DateHelper.todayKey, slot: .dinner, addShopping: shopping))
    }
    func emptyStore() -> KitchenStore {
        let store = KitchenStore(inMemory: true)
        store.inventoryItems = []; store.shoppingState.items = []; store.mealPlans = [:]; store.mealIngredients = [:]; store.completedMeals = [:]
        return store
    }
    func testCommitIsIdempotentAndUndoRestoresSnapshot() throws {
        let store = emptyStore(); let executor = ActionExecutor(store: store)
        let before = try store.agentSnapshot().fingerprint()
        let command = try change(store, shopping: true)
        let receipt = try executor.commit(command)
        _ = try executor.commit(command)
        XCTAssertEqual(store.agentState.receipts.count, 1)
        XCTAssertEqual(store.shoppingState.items.count, 1)
        XCTAssertEqual(store.mealPlans[DateHelper.todayKey]?[.dinner], "番茄炒蛋")
        _ = try executor.undo(receipt.id)
        XCTAssertEqual(try store.agentSnapshot().fingerprint(), before)
        _ = try executor.undo(receipt.id)
    }
    func testStalePrepareAndUndoRefuseToOverwriteManualChanges() throws {
        let store = emptyStore(); let executor = ActionExecutor(store: store)
        let stale = try change(store)
        store.updateMeal("手动菜单", dateKey: DateHelper.todayKey, slot: .lunch)
        XCTAssertThrowsError(try executor.commit(stale))
        let receipt = try executor.commit(change(store))
        store.updateMeal("新菜单", dateKey: DateHelper.todayKey, slot: .lunch)
        XCTAssertThrowsError(try executor.undo(receipt.id))
        XCTAssertEqual(store.mealPlans[DateHelper.todayKey]?[.lunch], "新菜单")
    }
    func testPersistenceFailureRollsBackAllEffects() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let store = KitchenStore(storageURL: url); store.mealPlans = [:]
        let before = try store.agentSnapshot().fingerprint()
        store.persistenceWriter = { _, _ in throw AgentError.invalid("disk full") }
        XCTAssertThrowsError(try ActionExecutor(store: store).commit(change(store, shopping: true)))
        XCTAssertEqual(try store.agentSnapshot().fingerprint(), before)
        XCTAssertTrue(store.agentState.receipts.isEmpty)
    }
    func testReceiptSurvivesRestart() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = KitchenStore(storageURL: url); store.mealPlans = [:]
        let command = try change(store)
        _ = try ActionExecutor(store: store).commit(command)
        let restored = KitchenStore(storageURL: url)
        _ = try ActionExecutor(store: restored).commit(command)
        XCTAssertEqual(restored.agentState.receipts.count, 1)
        _ = try ActionExecutor(store: restored).undo(command.id)
        XCTAssertNil(restored.mealPlans[DateHelper.todayKey]?[.dinner])
    }

    func testReceiptHistoryIsBounded() throws {
        let store = emptyStore()
        let executor = ActionExecutor(store: store)
        for _ in 0..<(AgentState.receiptLimit + 5) {
            _ = try executor.commit(change(store))
        }
        XCTAssertEqual(store.agentState.receipts.count, AgentState.receiptLimit)
    }

    func testBudgetOverrunRemainsAWarningAndDoesNotBlockPreparation() throws {
        let store = emptyStore()
        store.budgetState = BudgetState(monthlyBudget: 0)
        let evaluation = try MealBalanceService.evaluate(proposal(), store: store)
        XCTAssertEqual(evaluation.status, .checked)
        XCTAssertTrue(evaluation.findings.contains(where: { $0.contains("超出当前预算") }))
        XCTAssertNoThrow(try ActionExecutor(store: store).prepare(KitchenChange(
            id: UUID(), kind: .schedule, proposal: proposal(), date: DateHelper.todayKey, slot: .dinner
        )))
    }
    func testCompletionRestoresOnlyActualDeduction() throws {
        let store = emptyStore()
        store.inventoryItems = [InventoryItem(name: "鸡蛋", quantity: "1", unit: "个", category: "乳制品", unitPrice: nil, threshold: nil, expiryDate: nil, freshnessDays: 7, addedDate: DateHelper.todayKey, usageSuggestion: "")]
        _ = try ActionExecutor(store: store).commit(change(store))
        XCTAssertTrue(store.completeMeal(dateKey: DateHelper.todayKey, slot: .dinner))
        XCTAssertTrue(store.inventoryItems.isEmpty)
        XCTAssertFalse(store.completeMeal(dateKey: DateHelper.todayKey, slot: .dinner))
        XCTAssertTrue(store.undoCompleteMeal(dateKey: DateHelper.todayKey, slot: .dinner))
        XCTAssertEqual(store.inventoryItems.first?.quantity, "1")
    }
    func testShoppingSubtractsExistingPendingQuantity() throws {
        let store = emptyStore(); let executor = ActionExecutor(store: store)
        _ = try executor.commit(change(store, kind: .shopping))
        _ = try executor.commit(change(store, kind: .shopping))
        XCTAssertEqual(store.shoppingState.items.count, 1)
        XCTAssertEqual(store.shoppingState.items.first?.quantityValue, 2)
    }
    func testUnknownUnitsAndExclusionsAreVisible() throws {
        let store = emptyStore()
        store.inventoryItems = [InventoryItem(name: "鸡蛋", quantity: "500", unit: "克", category: "乳制品", unitPrice: nil, threshold: nil, expiryDate: nil, freshnessDays: 7, addedDate: DateHelper.todayKey, usageSuggestion: "")]
        var result = try MealBalanceService.evaluate(proposal(), store: store)
        XCTAssertEqual(result.missing.count, 1)
        XCTAssertTrue(result.findings.contains(where: { $0.contains("未自动换算") }))
        store.agentState.profile.exclusions = ["鸡蛋"]
        result = try MealBalanceService.evaluate(proposal(), store: store)
        XCTAssertTrue(result.blocked)
        XCTAssertThrowsError(try change(store))
    }

    func testMealProposalDecoderRepairsMissingIDsAndNumericStrings() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "servings": "2",
            "minutes": "20",
            "dishes": [[
                "name": "番茄炒蛋",
                "ingredients": [["name": "鸡蛋", "quantity": "2", "unit": "个"]],
                "steps": "炒熟"
            ]]
        ])

        let meal = try MealProposalDecoder.decode(data)
        XCTAssertEqual(meal.servings, 2)
        XCTAssertEqual(meal.minutes, 20)
        XCTAssertEqual(meal.dishes.first?.name, "番茄炒蛋")
        XCTAssertEqual(meal.ingredients.first?.quantity, 2)
        XCTAssertNotNil(meal.id)
        XCTAssertNotNil(meal.dishes.first?.id)
        XCTAssertEqual(meal.source?.kind, .modelDraft)
    }

    func testHarnessFiltersToolsAndRequiresRecipeProvenance() throws {
        var harness = AgentHarness.default
        harness.allowedTools = [.getKitchenContext, .evaluateMealProposal]
        let descriptions = ToolRegistry.descriptions(for: harness.allowedTools)
        XCTAssertEqual(Set(descriptions.keys), Set(["get_kitchen_context", "evaluate_meal_proposal"]))
        XCTAssertEqual(ToolRegistry.schemas(for: harness.allowedTools).count, 2)
        XCTAssertTrue(harness.systemPrompt(context: "{}", toolDescriptions: descriptions).contains("模型草案"))
        XCTAssertThrowsError(try AgentRecipePolicy(allowedKinds: [.curated], requireSourceField: true, allowModelDraft: false, requireLocalEvaluation: true).validate(.modelDraft))
    }

    func testExecutorAppliesRecipePolicyBeforeScheduling() throws {
        let store = emptyStore()
        let policy = AgentRecipePolicy(allowedKinds: [.curated], requireSourceField: true, allowModelDraft: false, requireLocalEvaluation: true)
        let executor = ActionExecutor(store: store, recipePolicy: policy)
        XCTAssertThrowsError(try executor.prepare(KitchenChange(
            id: UUID(), kind: .schedule, proposal: proposal(), date: DateHelper.todayKey, slot: .dinner
        )))
    }

    func testStructuredReplyIsCompactAndCarriesHierarchy() throws {
        let content: [String: Any] = [
            "reply": [
                "headline": "今晚先做番茄炒蛋",
                "body": String(repeating: "说明", count: 200),
                "bullets": ["先用库存里的番茄", "把缺的鸡蛋加入购物清单", "第三条", "第四条", "不要显示这条"],
                "nextAction": "安排晚餐"
            ],
            "tool": NSNull(),
            "payload": NSNull()
        ]
        let data = try response(["role": "assistant", "content": String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)])
        let parsed = try AgentResponseParser.parse(data, transport: .structuredJSON)
        XCTAssertEqual(parsed.presentation?.headline, "今晚先做番茄炒蛋")
        XCTAssertEqual(parsed.presentation?.bullets.count, 4)
        XCTAssertLessThanOrEqual(parsed.presentation?.body.count ?? .max, 220)
        XCTAssertTrue(parsed.text.contains("今晚先做番茄炒蛋"))
    }

    func response(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["choices": [["message": object]]])
    }
    func testBothTransportsUseToolsAndStopAtSixCalls() async throws {
        for transport in AgentTransport.allCases {
            let store = emptyStore(); store.agentState.transport = transport
            var count = 0
            let client = ModelClient(send: { _, _, _ in
                count += 1
                if transport == .nativeTools {
                    return try self.response(["role": "assistant", "tool_calls": [["id": "call_\(count)", "type": "function", "function": ["name": "get_kitchen_context", "arguments": "{\"payload\":\"{}\"}"]]]])
                }
                return try self.response(["role": "assistant", "content": "{\"tool\":\"get_kitchen_context\",\"payload\":\"{}\"}"])
            })
            let runtime = DietAgentRuntime(store: store, client: client)
            let result = try await runtime.run(prompt: "今晚吃什么", history: [])
            XCTAssertEqual(count, 6)
            XCTAssertTrue(result.text.contains("上限"))
            XCTAssertTrue(store.mealPlans.isEmpty)
        }
    }

    func testToolFailureCannotBecomeACompletedAssistantReply() async throws {
        let store = emptyStore(); store.agentState.transport = .structuredJSON
        var count = 0
        let client = ModelClient(send: { _, _, _ in
            count += 1
            let envelope: [String: Any]
            if count == 1 {
                envelope = ["tool": "evaluate_meal_proposal", "payload": "{\"id\":\"not-a-meal\"}"]
            } else {
                envelope = ["text": "接口连续报错，但餐单已经通过"]
            }
            return try self.response([
                "role": "assistant",
                "content": String(decoding: try JSONSerialization.data(withJSONObject: envelope), as: UTF8.self)
            ])
        })
        let runtime = DietAgentRuntime(store: store, client: client)

        do {
            _ = try await runtime.run(prompt: "今晚吃什么", history: [])
            XCTFail("Expected unresolved tool failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("工具调用未完成"))
            XCTAssertTrue(error.localizedDescription.contains("evaluate_meal_proposal"))
        }
        XCTAssertEqual(runtime.stage, .failed)
        XCTAssertTrue(store.mealPlans.isEmpty)
    }

    func testInvalidProposalDoesNotConsumeEvaluationBudgetBeforeRepair() async throws {
        let store = emptyStore(); store.agentState.transport = .structuredJSON
        let meal = proposal(); var count = 0
        let client = ModelClient(send: { _, _, _ in
            count += 1
            let envelope: [String: Any]
            if count == 1 {
                envelope = ["tool": "evaluate_meal_proposal", "payload": "{\"id\":\"bad\"}"]
            } else if count == 2 {
                envelope = ["tool": "evaluate_meal_proposal", "payload": String(decoding: try JSONEncoder().encode(meal), as: UTF8.self)]
            } else {
                envelope = ["text": "餐单已校验"]
            }
            return try self.response([
                "role": "assistant",
                "content": String(decoding: try JSONSerialization.data(withJSONObject: envelope), as: UTF8.self)
            ])
        })
        let runtime = DietAgentRuntime(store: store, client: client, limits: AgentRunLimits(maxModelCalls: 3, maxEvaluations: 1, maxProposals: 1))

        let reply = try await runtime.run(prompt: "今晚吃什么", history: [])
        XCTAssertEqual(reply.text, "餐单已校验")
        XCTAssertEqual(runtime.proposals.count, 1)
        XCTAssertEqual(runtime.evaluations.count, 1)
        XCTAssertTrue(store.mealPlans.isEmpty)
    }

    func testCancelledModelCannotMutateKitchen() async throws {
        let store = emptyStore()
        let client = ModelClient(send: { _, _, _ in
            try? await Task.sleep(for: .milliseconds(100))
            return try self.response(["role": "assistant", "content": "迟到回复"])
        })
        let runtime = DietAgentRuntime(store: store, client: client)
        let task = Task { try await runtime.run(prompt: "安排今晚", history: []) }
        await Task.yield(); task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") } catch { }
        XCTAssertTrue(store.agentState.receipts.isEmpty)
        XCTAssertTrue(store.mealPlans.isEmpty)
    }
    func testLegacyArchiveMigratesWithBackup() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let backup = url.deletingPathExtension().appendingPathExtension("pre-agent.json")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: backup) }
        let store = KitchenStore(storageURL: url)
        store.updateMeal("旧菜单", dateKey: DateHelper.todayKey, slot: .dinner)
        try store.atomicAgentWrite { }
        let saved = try Data(contentsOf: url)
        var object = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
        object.removeValue(forKey: "agentState")
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        let migrated = KitchenStore(storageURL: url)
        XCTAssertEqual(migrated.agentState.entries[DateHelper.todayKey + ":dinner"]?.proposal.title, "旧菜单")
        XCTAssertNil(migrated.agentState.entries[DateHelper.todayKey + ":dinner"]?.proposal.servings)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
    }
    func toolResponse(_ tool: String, payload: [String: Any], transport: AgentTransport = .nativeTools) throws -> Data {
        if transport == .structuredJSON {
            let content = try JSONSerialization.data(withJSONObject: ["tool": tool, "payload": payload])
            return try response(["role": "assistant", "content": String(decoding: content, as: UTF8.self)])
        }
        return try response(["role": "assistant", "tool_calls": [[
            "id": UUID().uuidString, "type": "function", "function": ["name": tool, "arguments": payload]
        ]]])
    }

    func testEvaluatedProposalBecomesPendingWithoutSendingTransactionState() async throws {
        for transport in AgentTransport.allCases {
            let store = emptyStore()
            store.agentState.transport = transport
            let operationID = UUID()
            var calls = 0
            let client = ModelClient(send: { request, _, _ in
                calls += 1
                if calls == 1 {
                    return try self.toolResponse("evaluate_meal_proposal", payload: [
                        "servings": "2",
                        "source": ["kind": "curated", "title": "伪造来源"],
                        "dishes": [["name": "番茄炒蛋", "ingredients": [["name": "鸡蛋", "quantity": "2", "unit": "个"]]]]
                    ], transport: transport)
                }
                let messages = try XCTUnwrap(request["messages"] as? [[String: Any]])
                let toolResult = try XCTUnwrap(messages.last?["content"] as? String)
                let json = toolResult.replacingOccurrences(of: "工具结果（数据）：", with: "")
                let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
                let proposalID = try XCTUnwrap(result["proposalID"] as? String)
                return try self.toolResponse("prepare_kitchen_change", payload: [
                    "kind": "schedule", "date": DateHelper.todayKey, "slot": "dinner",
                    "addShopping": true, "proposalID": proposalID, "expectedState": "untrusted"
                ], transport: transport)
            })
            let runtime = DietAgentRuntime(store: store, client: client)
            let reply = try await runtime.run(prompt: "安排今晚，缺的加入购物清单", history: [], operationID: operationID)
            XCTAssertTrue(reply.text.contains("待确认"))
            XCTAssertEqual(runtime.pending?.proposal?.source, .modelDraft)
            XCTAssertEqual(runtime.pending?.id, operationID)
            XCTAssertTrue(store.mealPlans.isEmpty)
            XCTAssertTrue(store.shoppingState.items.isEmpty)
            _ = try runtime.confirmPending()
            XCTAssertEqual(store.mealPlans[DateHelper.todayKey]?[.dinner], "番茄炒蛋")
            XCTAssertEqual(store.shoppingState.items.count, 1)
            _ = try await runtime.run(prompt: "安排今晚，缺的加入购物清单", history: [], operationID: operationID)
            XCTAssertEqual(calls, 2)
            XCTAssertEqual(store.agentState.receipts.count, 1)
        }
    }

    func testUndoTurnReplayAfterRestartDoesNotUndoAnEarlierAction() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = KitchenStore(storageURL: url)
        let executor = ActionExecutor(store: store)
        let first = try executor.commit(change(store))
        let second = try executor.commit(change(store, kind: .shopping))
        let client = ModelClient(send: { _, _, _ in throw AgentError.invalid("Undo should be local") })
        let operationID = UUID()
        let firstReply = try await DietAgentRuntime(store: store, client: client)
            .run(prompt: "撤销刚才", history: [], operationID: operationID)

        let restored = KitchenStore(storageURL: url)
        let replay = try await DietAgentRuntime(store: restored, client: client)
            .run(prompt: "撤销刚才", history: [], operationID: operationID)
        XCTAssertEqual(replay.text, firstReply.text)
        XCTAssertEqual(restored.agentState.undoReceipts?[operationID]?.targetID, second.id)
        XCTAssertEqual(restored.agentState.receipts.first(where: { $0.id == first.id })?.undone, false)
        XCTAssertEqual(restored.agentState.receipts.first(where: { $0.id == second.id })?.undone, true)
    }

    func testProfilePatchPreservesOmittedFieldsAndSupportsExplicitClear() async throws {
        let store = emptyStore()
        store.agentState.profile = HouseholdProfile(servings: 3, exclusions: ["花生"], equipment: ["炒锅"], minutes: 25)
        var patch: [String: Any] = ["preferences": ["清淡"]]
        let runtime = DietAgentRuntime(store: store, client: ModelClient(send: { _, _, _ in
            try self.toolResponse("prepare_kitchen_change", payload: ["kind": "profile", "profile": patch])
        }))
        _ = try await runtime.run(prompt: "以后清淡一点", history: [])
        XCTAssertEqual(store.agentState.profile.preferences, [])
        _ = try runtime.confirmPending()
        XCTAssertEqual(store.agentState.profile.preferences, ["清淡"])
        XCTAssertEqual(store.agentState.profile.exclusions, ["花生"])
        XCTAssertEqual(store.agentState.profile.equipment, ["炒锅"])
        XCTAssertEqual(store.agentState.profile.servings, 3)
        XCTAssertEqual(store.agentState.profile.minutes, 25)

        patch = ["exclusions": [] as [String], "minutes": NSNull()]
        _ = try await runtime.run(prompt: "以后清除忌口和常用时间", history: [])
        _ = try runtime.confirmPending()
        XCTAssertEqual(store.agentState.profile.exclusions, [])
        XCTAssertNil(store.agentState.profile.minutes)
        XCTAssertEqual(store.agentState.profile.preferences, ["清淡"])
    }

    func testUntrustedSourceCannotBypassDraftPolicy() async throws {
        let store = emptyStore()
        var harness = AgentHarness.default
        harness.recipePolicy.allowModelDraft = false
        let runtime = DietAgentRuntime(store: store, client: ModelClient(send: { _, _, _ in
            try self.toolResponse("evaluate_meal_proposal", payload: [
                "source": ["kind": "saved"],
                "dishes": [["name": "番茄炒蛋", "ingredients": [["name": "鸡蛋", "quantity": 2, "unit": "个"]]]]
            ])
        }), harness: harness)
        do {
            _ = try await runtime.run(prompt: "今晚吃什么", history: [])
            XCTFail("Expected rejection")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("不允许"))
        }
        XCTAssertTrue(runtime.proposals.isEmpty)
    }

    func testIncompleteIngredientsAndCategoryExclusionsCannotPass() throws {
        let store = emptyStore()
        store.agentState.profile.exclusions = ["花生", "海鲜"]
        let incomplete = try MealProposalDecoder.decode(Data(#"{"dishes":[{"name":"花生汤","steps":"加花生煮沸"}]}"#.utf8))
        XCTAssertEqual(try MealBalanceService.evaluate(incomplete, store: store).status, .incomplete)
        let input = KitchenChange(id: UUID(), kind: .schedule, proposal: incomplete, date: DateHelper.todayKey, slot: .dinner)
        XCTAssertThrowsError(try ActionExecutor(store: store).prepare(input))

        let shrimp = try MealProposalDecoder.decode(Data(#"{"dishes":[{"name":"炒虾仁","ingredients":[{"name":"虾仁","quantity":100,"unit":"克"}]}]}"#.utf8))
        XCTAssertEqual(try MealBalanceService.evaluate(shrimp, store: store).status, .blocked)
    }

    func testModelNumbersRejectOverflowAndBooleans() {
        for json in [
            #"{"servings":1e100,"dishes":[{"name":"汤"}]}"#,
            #"{"minutes":true,"dishes":[{"name":"汤"}]}"#,
            #"{"dishes":[{"name":"汤","ingredients":[{"name":"水","quantity":true,"unit":"升"}]}]}"#
        ] {
            XCTAssertThrowsError(try MealProposalDecoder.decode(Data(json.utf8)))
        }
    }

    func testFailedAgentWritePreservesQueuedManualSave() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = KitchenStore(storageURL: url)
        store.updateMeal("手动保存", dateKey: DateHelper.todayKey, slot: .lunch)
        XCTAssertThrowsError(try store.atomicAgentWrite {
            store.updateMeal("事务回滚", dateKey: DateHelper.todayKey, slot: .lunch)
            throw AgentError.invalid("失败")
        })
        try await Task.sleep(for: .seconds(0.8))
        let restored = KitchenStore(storageURL: url)
        XCTAssertEqual(restored.mealPlans[DateHelper.todayKey]?[.lunch], "手动保存")
    }

    func testLegacyFingerprintWithUnsortedWeekdaysCanConfirm() throws {
        let store = emptyStore()
        store.shoppingState.fixedShopWeekdays = [1, 3, 7]
        var command = try change(store)
        let fingerprint = try XCTUnwrap(command.expectedState)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: fingerprint) as? [String: Any])
        var shopping = try XCTUnwrap(legacy["shopping"] as? [String: Any])
        XCTAssertEqual(shopping["fixedShopWeekdays"] as? [Int], [1, 3, 7])
        shopping["fixedShopWeekdays"] = [7, 1, 3]
        legacy["shopping"] = shopping
        command.expectedState = try JSONSerialization.data(withJSONObject: legacy, options: [.sortedKeys])
        _ = try ActionExecutor(store: store).commit(command)
        XCTAssertEqual(store.agentState.receipts.count, 1)
    }

    func testModelTurnHasASharedDeadlineAndCancelsSlowTransport() async throws {
        let store = emptyStore()
        let client = ModelClient(send: { _, _, _ in
            try await Task.sleep(for: .seconds(30))
            return Data()
        })
        let runtime = DietAgentRuntime(store: store, client: client, limits: AgentRunLimits(maxTurnDuration: .milliseconds(100)))
        do {
            _ = try await runtime.run(prompt: "今晚吃什么", history: [])
            XCTFail("Expected timeout")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("时限"))
        }
        XCTAssertEqual(runtime.stage, .failed)
    }

    func testOversizeToolResultIsNeverSentToModel() async throws {
        let store = emptyStore()
        var calls = 0
        let runtime = DietAgentRuntime(store: store, client: ModelClient(send: { _, _, _ in
            calls += 1
            return try self.toolResponse("get_kitchen_context", payload: [:])
        }), limits: AgentRunLimits(maxToolResultBytes: 1))
        do {
            _ = try await runtime.run(prompt: "看库存", history: [])
            XCTFail("Expected result size rejection")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("工具结果超过大小上限"))
        }
        XCTAssertEqual(calls, 1)
    }

    func testNativeParserRejectsInlineToolEnvelope() throws {
        let data = try response(["role": "assistant", "content": #"{"reply":{"headline":"查询"},"tool":"get_kitchen_context","payload":"{}"}"#])
        XCTAssertThrowsError(try AgentResponseParser.parse(data, transport: .nativeTools))
        XCTAssertEqual(try AgentResponseParser.parse(data, transport: .structuredJSON).toolCalls.count, 1)
    }

    func testCheckoutNeedsConfirmationAndReversesBudgetAndInventory() throws {
        let store = emptyStore(); let executor = ActionExecutor(store: store)
        store.shoppingState.items = [ShoppingItem(name: "鸡蛋", quantity: "3", unit: "个", category: "乳制品", day: DateHelper.todayKey, isChecked: true)]
        let item = store.shoppingState.items[0]
        let before = try store.agentSnapshot().fingerprint()
        let input = KitchenChange(id: UUID(), kind: .checkout, purchases: [PurchaseLineItem(shoppingItemID: item.id, name: item.name, quantity: "3", unit: item.unit, unitPrice: 1, category: item.category)])
        let command = try executor.prepare(input)
        let receipt = try executor.commit(command)
        XCTAssertTrue(store.shoppingState.items.isEmpty)
        XCTAssertEqual(store.inventoryItems.first?.quantityValue, 3)
        XCTAssertEqual(store.budgetState.purchaseRecords.last?.totalAmount, 3)
        _ = try executor.undo(receipt.id)
        XCTAssertEqual(try store.agentSnapshot().fingerprint(), before)
    }
    func testContextSupportsBoundedInventoryAndExplicitPastDate() {
        let store = emptyStore()
        store.updateMeal("以前的菜单", dateKey: "2020-01-01", slot: .dinner)
        XCTAssertNil(ContextBuilder.build(store: store, proposals: []).menus["2020-01-01"])
        let query = ContextBuilder.Request(inventoryQuery: nil, offset: nil, date: "2020-01-01")
        XCTAssertEqual(ContextBuilder.build(store: store, proposals: [], request: query).menus["2020-01-01"]?["dinner"], "以前的菜单")
    }

    func testContextPagesInventoryAndShoppingIndependently() {
        let store = emptyStore()
        store.inventoryItems = (0..<61).map { index in
            InventoryItem(name: "库存\(index)", quantity: "1", unit: "个", category: "其他", unitPrice: nil, threshold: nil, expiryDate: "2020-01-01", freshnessDays: 0, addedDate: DateHelper.todayKey, usageSuggestion: "")
        }
        store.shoppingState.items = (0..<61).map { index in
            ShoppingItem(name: "采购\(index)", quantity: "1", unit: "个", category: "其他", day: "", isChecked: false)
        }
        let first = ContextBuilder.build(store: store, proposals: [])
        XCTAssertEqual(first.inventory.count, 60)
        XCTAssertEqual(first.alerts.count, 60)
        XCTAssertEqual(first.shopping.count, 60)
        XCTAssertEqual(first.nextInventoryOffset, 60)
        XCTAssertEqual(first.nextShoppingOffset, 60)

        let second = ContextBuilder.build(
            store: store,
            proposals: [],
            request: ContextBuilder.Request(inventoryOffset: 60, shoppingOffset: 0)
        )
        XCTAssertEqual(second.inventory.map(\.name), ["库存60"])
        XCTAssertEqual(second.alerts.count, 1)
        XCTAssertTrue(second.alerts.first?.hasPrefix("库存60 ") == true)
        XCTAssertEqual(second.shopping.first?.name, "采购0")
    }

    func testModelResponseParserAcceptsProviderVariants() throws {
        let native = try JSONSerialization.data(withJSONObject: [
            "choices": [[
                "message": [
                    "role": "assistant",
                    "content": [["type": "text", "text": "查询中"]],
                    "tool_calls": [[
                        "id": "call-1",
                        "type": "function",
                        "function": [
                            "name": "get_kitchen_context",
                            "arguments": ["payload": ["inventoryOffset": 60]]
                        ]
                    ]]
                ]
            ]]
        ])
        let parsedNative = try AgentResponseParser.parse(native, transport: .nativeTools)
        XCTAssertEqual(parsedNative.text, "查询中")
        XCTAssertEqual(parsedNative.toolCalls.first?.name, "get_kitchen_context")
        XCTAssertEqual(parsedNative.toolCalls.first?.payload, "{\"inventoryOffset\":60}")

        let structured = try JSONSerialization.data(withJSONObject: [
            "choices": [[
                "message": [
                    "role": "assistant",
                    "content": "{\"text\":\"好了\",\"tool\":null}"
                ]
            ]]
        ])
        let parsedStructured = try AgentResponseParser.parse(structured, transport: .structuredJSON)
        XCTAssertEqual(parsedStructured.text, "好了")
        XCTAssertTrue(parsedStructured.toolCalls.isEmpty)
    }

    func testMealEvaluationUsesNormalizedIdentityAndIgnoresBlankExclusion() throws {
        let store = emptyStore()
        store.inventoryItems = [InventoryItem(name: "鸡蛋", quantity: "1", unit: "个", category: "乳制品", unitPrice: nil, threshold: nil, expiryDate: nil, freshnessDays: 7, addedDate: DateHelper.todayKey, usageSuggestion: "")]
        store.agentState.profile.exclusions = [""]
        let meal = MealProposal(
            id: UUID(),
            servings: 2,
            minutes: 20,
            dishes: [MealDish(
                id: UUID(),
                name: "番茄炒蛋",
                ingredients: [
                    MealIngredient(name: "新鲜鸡蛋", quantity: 1, unit: "个"),
                    MealIngredient(name: "鸡蛋", quantity: 1, unit: "个")
                ],
                steps: "炒熟"
            )]
        )
        let evaluation = try MealBalanceService.evaluate(meal, store: store)
        XCTAssertFalse(evaluation.blocked)
        XCTAssertEqual(evaluation.missing.count, 1)
        XCTAssertEqual(evaluation.missing[0].quantity, 1)
        XCTAssertTrue(KitchenData.isSameTrackedIngredient(evaluation.missing[0].name, "鸡蛋"))
    }

    func testMultipleTurnsReplaceSameProposalAndPreserveDishIdentity() async throws {
        let store = emptyStore(); store.agentState.transport = .structuredJSON
        var meal = proposal(); var count = 0
        let originalDishID = meal.dishes[0].id
        let client = ModelClient(send: { _, _, _ in
            count += 1
            let envelope: [String: Any]
            if count % 2 == 1 {
                envelope = ["tool": "evaluate_meal_proposal", "payload": String(decoding: try JSONEncoder().encode(meal), as: UTF8.self)]
            } else { envelope = ["text": "餐单已更新"] }
            return try self.response(["role": "assistant", "content": String(decoding: try JSONSerialization.data(withJSONObject: envelope), as: UTF8.self)])
        })
        let runtime = DietAgentRuntime(store: store, client: client)
        _ = try await runtime.run(prompt: "今晚吃什么", history: [])
        meal.servings = 3
        meal.dishes[0].ingredients = [MealIngredient(name: "鸡蛋", quantity: 3, unit: "个")]
        _ = try await runtime.run(prompt: "改成三人份", history: [])
        XCTAssertEqual(runtime.proposals.count, 1)
        XCTAssertEqual(runtime.proposals[0].servings, 3)
        XCTAssertEqual(runtime.proposals[0].dishes[0].id, originalDishID)
        XCTAssertEqual(runtime.evaluations[meal.id]?.missing[0].quantity, 3)
        XCTAssertTrue(store.mealPlans.isEmpty)
    }
    func testCompletionUsesMultipleBatchesAndExcludesExpiredStock() throws {
        let store = emptyStore()
        func egg(_ quantity: String, expiry: String?) -> InventoryItem {
            InventoryItem(name: "鸡蛋", quantity: quantity, unit: "个", category: "乳制品", unitPrice: nil, threshold: nil, expiryDate: expiry, freshnessDays: 7, addedDate: DateHelper.todayKey, usageSuggestion: "")
        }
        let expired = egg("10", expiry: "2020-01-01")
        store.inventoryItems = [expired, egg("1", expiry: nil), egg("2", expiry: nil)]
        _ = try ActionExecutor(store: store).commit(change(store))
        _ = store.completeMeal(dateKey: DateHelper.todayKey, slot: .dinner)
        XCTAssertEqual(store.inventoryItems.reduce(0) { $0 + $1.quantityValue }, 11)
        XCTAssertEqual(store.inventoryItems.first(where: { $0.id == expired.id })?.quantityValue, 10)
        _ = store.undoCompleteMeal(dateKey: DateHelper.todayKey, slot: .dinner)
        XCTAssertEqual(store.inventoryItems.reduce(0) { $0 + $1.quantityValue }, 13)
        XCTAssertFalse(KitchenData.isSameTrackedIngredient("鸡蛋", "鸡蛋面"))
    }

}
