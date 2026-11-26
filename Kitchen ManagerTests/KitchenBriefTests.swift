import XCTest
@testable import Kitchen_Manager

@MainActor
final class KitchenBriefTests: XCTestCase {
    private func today(at hour: Int) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date())!
    }

    private func key(daysFromToday days: Int) -> String {
        DateHelper.key(for: Calendar.current.date(byAdding: .day, value: days, to: Date())!)
    }

    private func item(
        _ name: String, _ quantity: String, _ unit: String, category: String = "其他",
        threshold: Double? = nil, expiresIn: Int? = nil, freshnessDays: Int = 0, addedDaysAgo: Int = 0
    ) -> InventoryItem {
        InventoryItem(
            name: name, quantity: quantity, unit: unit, category: category, unitPrice: 1, threshold: threshold,
            expiryDate: expiresIn.map(key(daysFromToday:)), freshnessDays: freshnessDays,
            addedDate: key(daysFromToday: -addedDaysAgo), usageSuggestion: ""
        )
    }

    private func libraryProposal(_ name: String, servings: Int = 2) throws -> MealProposal {
        let recipe = try XCTUnwrap(RecipeLibrary.match(dishName: name))
        let dish = RecipeLibrary.dish(for: recipe, servings: servings)
        return MealProposal(id: UUID(), servings: servings, minutes: recipe.minutes, dishes: [dish],
                            source: RecipeLibrary.proposalSource(for: [dish]))
    }

    // MARK: - Shopping entry

    func testShoppingEntryReadsNameQuantityAndUnit() {
        XCTAssertEqual(KitchenData.parseShoppingEntry("鸡蛋 12个"), .init(name: "鸡蛋", quantity: "12", unit: "个"))
        XCTAssertEqual(KitchenData.parseShoppingEntry("面粉1.5斤"), .init(name: "面粉", quantity: "1.5", unit: "斤"))
        // A number without a unit, and a bare name, fall back to the ingredient's usual unit.
        XCTAssertEqual(KitchenData.parseShoppingEntry("牛奶 2"), .init(name: "牛奶", quantity: "2", unit: "盒"))
        XCTAssertEqual(KitchenData.parseShoppingEntry("  番茄 "), .init(name: "番茄", quantity: "1", unit: "个"))
        XCTAssertNil(KitchenData.parseShoppingEntry("   "))
    }

    func testShoppingEntryKeepsDigitsThatBelongToTheName() {
        let entry = KitchenData.parseShoppingEntry("7喜")
        XCTAssertEqual(entry?.name, "7喜")
        XCTAssertEqual(entry?.quantity, "1")
    }

    func testTypedEntryTopsUpAnUncheckedRowButNotACheckedOne() {
        let store = KitchenStore(inMemory: true)
        store.addShoppingEntry("鸡蛋 6个")
        store.addShoppingEntry("鸡蛋 6个")
        XCTAssertEqual(store.shoppingState.items.map(\.quantity), ["12"])
        XCTAssertEqual(store.shoppingState.items.first?.category, KitchenData.categoryGuess(for: "鸡蛋"))

        store.shoppingState.items[0].isChecked = true
        store.addShoppingEntry("鸡蛋 6个")
        XCTAssertEqual(store.shoppingState.items.map(\.quantity), ["12", "6"])
        XCTAssertNil(store.addShoppingEntry(" "))
        XCTAssertEqual(store.shoppingState.items.count, 2)
    }

    // MARK: - Inventory

    func testQuantityStepFollowsTheUnit() {
        XCTAssertEqual(KitchenData.quantityStep(for: "克"), 50)
        XCTAssertEqual(KitchenData.quantityStep(for: "斤"), 0.5)
        XCTAssertEqual(KitchenData.quantityStep(for: "个"), 1)
        XCTAssertEqual(KitchenData.restockQuantity(for: "克"), 500)
        XCTAssertEqual(KitchenData.restockQuantity(for: "瓶"), 1)
    }

    func testUnitOptionsKeepAUnitOutsideTheStandardList() {
        XCTAssertEqual(KitchenData.unitOptions(including: "个"), KitchenData.units)
        XCTAssertEqual(KitchenData.unitOptions(including: "块").last, "块")
    }

    func testRestockCandidatesLeaveOutWhatIsAlreadyOnTheList() {
        let store = KitchenStore(inMemory: true)
        let oil = item("食用油", "0.3", "瓶", category: "调料", threshold: 0.5)
        store.inventoryItems = [oil, item("大米", "2", "袋", threshold: 1)]
        XCTAssertEqual(KitchenBrief.restockCandidates(store: store).map(\.name), ["食用油"])

        XCTAssertTrue(store.addToShoppingList(restocking: oil))
        XCTAssertFalse(store.addToShoppingList(restocking: oil))
        XCTAssertEqual(store.shoppingState.items.map(\.name), ["食用油"])
        XCTAssertEqual(store.shoppingState.items.first?.quantity, "1")
        XCTAssertTrue(KitchenBrief.restockCandidates(store: store).isEmpty)
    }

    func testAttentionListsSpoilingFoodMostUrgentFirstAndSkipsLowStock() {
        let store = KitchenStore(inMemory: true)
        store.inventoryItems = [
            item("食用油", "0.3", "瓶", threshold: 0.5),
            item("豆腐", "1", "盒", expiresIn: 2),
            item("酸奶", "1", "盒", expiresIn: -1),
            item("鸡胸肉", "1", "份", freshnessDays: 2, addedDaysAgo: 2),
            item("大米", "2", "袋"),
        ]
        let attention = KitchenBrief.attentionItems(store: store)
        XCTAssertEqual(attention.map(\.item.name), ["酸奶", "鸡胸肉", "豆腐"])
        XCTAssertEqual(attention.map(\.isUsable), [false, false, true])
        // Expired or stale food is shown, but the cook is not nudged to eat it.
        XCTAssertEqual(KitchenBrief.useSoonQuestion(store: store), "豆腐得尽快吃，怎么用掉")
    }

    // MARK: - Meals

    func testFocusIsTheNextUneatenMealFromTheCurrentSlot() {
        let store = KitchenStore(inMemory: true)
        XCTAssertEqual(KitchenBrief.focusSlot(store: store, now: today(at: 8)), .breakfast)
        XCTAssertEqual(KitchenBrief.focusSlot(store: store, now: today(at: 12)), .lunch)
        XCTAssertEqual(KitchenBrief.focusSlot(store: store, now: today(at: 19)), .dinner)

        store.completedMeals[DateHelper.todayKey] = [.lunch]
        XCTAssertEqual(KitchenBrief.focusSlot(store: store, now: today(at: 12)), .dinner)
        store.completedMeals[DateHelper.todayKey] = [.dinner]
        XCTAssertNil(KitchenBrief.focusSlot(store: store, now: today(at: 19)))
    }

    func testUpcomingTargetsStartAtTheCurrentMealAndRollIntoTomorrow() {
        let todayKey = DateHelper.todayKey
        let tomorrow = key(daysFromToday: 1)
        XCTAssertEqual(
            KitchenBrief.upcomingTargets(now: today(at: 12)).map(\.id),
            ["\(todayKey):lunch", "\(todayKey):dinner", "\(tomorrow):breakfast", "\(tomorrow):lunch"]
        )
        // Late in the evening nobody plans tonight's dinner any more.
        XCTAssertEqual(
            KitchenBrief.upcomingTargets(now: today(at: 22), count: 2).map(\.id),
            ["\(tomorrow):breakfast", "\(tomorrow):lunch"]
        )
        let dinner = KitchenBrief.MealTarget(dateKey: todayKey, slot: .dinner)
        XCTAssertEqual(KitchenBrief.label(for: dinner, now: today(at: 12)), "今天" + MealSlot.dinner.title)
    }

    func testRelativeLabelNamesTheDaysAroundToday() {
        XCTAssertEqual(DateHelper.relativeLabel(forKey: DateHelper.todayKey), "今天")
        XCTAssertEqual(DateHelper.relativeLabel(forKey: key(daysFromToday: 1)), "明天")
        XCTAssertEqual(DateHelper.relativeLabel(forKey: key(daysFromToday: -1)), "昨天")
        let later = key(daysFromToday: 3)
        XCTAssertEqual(DateHelper.relativeLabel(forKey: later), DateHelper.shortLabel(forKey: later))
    }

    func testPickedDishDefaultsToAFreeSlotInsteadOfReplacingAPlannedMeal() {
        let store = KitchenStore(inMemory: true)
        let todayKey = DateHelper.todayKey
        let tomorrow = key(daysFromToday: 1)
        store.updateMeal("番茄炒蛋", dateKey: todayKey, slot: .lunch)
        XCTAssertEqual(KitchenBrief.defaultPlanSlot(dateKey: todayKey, store: store, now: today(at: 12)), .dinner)
        // Earlier meals of today are over; tomorrow starts from breakfast.
        XCTAssertEqual(KitchenBrief.defaultPlanSlot(dateKey: todayKey, store: store, now: today(at: 19)), .dinner)
        XCTAssertEqual(KitchenBrief.defaultPlanSlot(dateKey: tomorrow, store: store, now: today(at: 19)), .breakfast)

        for slot in KitchenBrief.mainSlots { store.updateMeal("粥", dateKey: tomorrow, slot: slot) }
        XCTAssertEqual(KitchenBrief.defaultPlanSlot(dateKey: tomorrow, store: store, now: today(at: 19)), .dinner)
    }

    func testStartersFollowTheClockAndTheKitchen() {
        let store = KitchenStore(inMemory: true)
        XCTAssertEqual(
            KitchenBrief.starters(store: store, now: today(at: 17)),
            ["今晚吃什么", "现有食材能做什么", "排一下接下来三天的晚餐"]
        )

        store.inventoryItems = [item("豆腐", "1", "盒", expiresIn: 1)]
        store.updateMeal("番茄炒蛋", dateKey: DateHelper.todayKey, slot: .dinner)
        store.updateMeal("蒜蓉西兰花", dateKey: key(daysFromToday: 1), slot: .dinner)
        XCTAssertEqual(
            KitchenBrief.starters(store: store, now: today(at: 17)),
            ["番茄炒蛋怎么做", "豆腐得尽快吃，怎么用掉"]
        )
        XCTAssertEqual(KitchenBrief.starters(store: store, now: today(at: 8)).first, "早饭吃什么")
    }

    // MARK: - Scheduled meals

    func testScheduledMealReportsWhatTheInventoryCannotCover() throws {
        let store = KitchenStore(inMemory: true)
        store.inventoryItems = [item("番茄", "2", "个", category: "蔬菜")]
        let proposal = try libraryProposal("番茄炒蛋")
        let target = KitchenBrief.MealTarget(dateKey: DateHelper.todayKey, slot: .dinner)
        let executor = ActionExecutor(store: store)
        _ = try executor.commit(try executor.prepare(KitchenChange(
            id: UUID(), kind: .schedule, proposal: proposal, date: target.dateKey, slot: target.slot
        )))

        XCTAssertTrue(KitchenBrief.hasRecipe(target, store: store))
        XCTAssertEqual(KitchenBrief.missingIngredients(target, store: store).map(\.name), ["鸡蛋"])
        XCTAssertEqual(KitchenBrief.missingNote(for: target, store: store), "还缺 鸡蛋")

        // A typed-over name drops the recipe, so the row opens the name editor again.
        store.updateMeal("外卖", dateKey: target.dateKey, slot: target.slot)
        XCTAssertFalse(KitchenBrief.hasRecipe(target, store: store))
    }

    func testProposalCardSchedulesThroughTheConfirmationCard() throws {
        let store = KitchenStore(inMemory: true)
        let archive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: archive) }
        let session = ChatSession()
        session.connect(store: store, archiveURL: archive)
        let runtime = try XCTUnwrap(session.runtime)
        let proposal = try libraryProposal("番茄炒蛋")
        let target = KitchenBrief.MealTarget(dateKey: key(daysFromToday: 1), slot: .dinner)

        // An unverified proposal cannot be scheduled from its card.
        runtime.proposals = [proposal]
        session.schedule(proposal.id, date: target.dateKey, slot: target.slot, addShopping: true)
        XCTAssertNil(runtime.pending)
        XCTAssertNotNil(session.errorMessage)

        runtime.evaluations[proposal.id] = try MealBalanceService.evaluate(proposal, store: store)
        session.schedule(proposal.id, date: target.dateKey, slot: target.slot, addShopping: true)
        let change = try XCTUnwrap(runtime.pending)
        XCTAssertNil(session.errorMessage)
        XCTAssertEqual(runtime.stage, .awaitingConfirmation)
        XCTAssertNil(KitchenBrief.plannedDish(target, store: store), "Nothing changes before the user confirms")

        session.confirmPending(change.id)
        XCTAssertEqual(KitchenBrief.plannedDish(target, store: store), "番茄炒蛋")
        XCTAssertTrue(store.shoppingState.items.contains { $0.name == "鸡蛋" && !$0.isChecked })
        XCTAssertEqual(session.messages.last?.text.hasPrefix("已完成："), true)
    }

    func testEvaluationSeparatesRoutineNotesFromFindingsWorthReading() throws {
        let store = KitchenStore(inMemory: true)
        store.inventoryItems = [item("番茄", "500", "克", category: "蔬菜")]
        let evaluation = try MealBalanceService.evaluate(try libraryProposal("番茄炒蛋"), store: store)

        XCTAssertTrue(evaluation.routineFindings.contains("菜谱来源：内置菜谱库"))
        XCTAssertTrue(evaluation.notableFindings.contains { $0.contains("未自动换算") })
        XCTAssertFalse(evaluation.notableFindings.contains { $0.hasPrefix("菜谱来源：") || $0.hasPrefix("食材类别：") })
        XCTAssertEqual(Set(evaluation.routineFindings + evaluation.notableFindings), Set(evaluation.findings))
    }

    func testAskSendsAtOnceButNeverOverwritesADraft() async {
        var prompts: [String] = []
        let session = ChatSession { prompt in
            prompts.append(prompt)
            return ChatMessage(role: .assistant, text: "好")
        }
        session.ask("今晚吃什么")
        XCTAssertEqual(session.messages.map(\.text), ["今晚吃什么"])
        XCTAssertTrue(session.draft.isEmpty)

        for _ in 0..<200 where session.phase != .idle { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(session.phase, .idle)
        session.draft = "我正在打字"
        session.ask("现有食材能做什么")
        XCTAssertEqual(session.draft, "我正在打字")
        XCTAssertEqual(prompts, ["今晚吃什么"])
    }
}
