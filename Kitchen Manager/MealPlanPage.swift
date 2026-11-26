import SwiftUI

struct MealPlanPage: View {
    @Environment(KitchenStore.self) private var store

    @State private var weekStart = DateHelper.weekStart(for: Date())
    @State private var focusedDateKey = DateHelper.todayKey
    @State private var editingCell: MealCellEditingState?
    @State private var viewingMeal: KitchenBrief.MealTarget?
    @State private var showingAssistant = false

    private var weekDates: [Date] { DateHelper.weekDates(from: weekStart) }

    private var weekLabel: String {
        guard let last = weekDates.last else { return "" }
        return "\(DateHelper.monthDayString(weekStart)) – \(DateHelper.monthDayString(last))"
    }

    private var focusedMeals: [MealSlot: String] { store.mealPlans[focusedDateKey] ?? [:] }

    var body: some View {
        ScrollView {
            VStack(spacing: KitchenTheme.Spacing.lg) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        Text(weekLabel)
                            .font(.headline)
                        Spacer()
                        if focusedDateKey != DateHelper.todayKey {
                            Button("今天") { showCurrentWeek() }
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, KitchenTheme.Spacing.sm)
                                .frame(minHeight: 44)
                        }
                        weekButton(symbol: "chevron.left", label: "上一周") { moveWeek(by: -7) }
                        weekButton(symbol: "chevron.right", label: "下一周") { moveWeek(by: 7) }
                    }
                    .padding(.leading, KitchenTheme.Spacing.lg)
                    .padding(.trailing, KitchenTheme.Spacing.xs)
                    .padding(.top, KitchenTheme.Spacing.xs)

                    HStack(spacing: KitchenTheme.Spacing.xs) {
                        ForEach(weekDates, id: \.self) { date in
                            let dateKey = DateHelper.key(for: date)
                            WeekDayPill(
                                date: date,
                                hasMeals: !(store.mealPlans[dateKey] ?? [:]).values.allSatisfy(\.isEmpty),
                                isSelected: focusedDateKey == dateKey,
                                isToday: dateKey == DateHelper.todayKey
                            ) {
                                withAnimation(.spring(duration: 0.22)) {
                                    focusedDateKey = dateKey
                                }
                            }
                        }
                    }
                    .padding(.horizontal, KitchenTheme.Spacing.md)

                    Divider()
                        .padding(.vertical, KitchenTheme.Spacing.md)

                    VStack(spacing: KitchenTheme.Spacing.xs) {
                        ForEach(MealSlot.allCases) { slot in
                            let target = KitchenBrief.MealTarget(dateKey: focusedDateKey, slot: slot)
                            MealSlotRow(
                                slot: slot,
                                dish: focusedMeals[slot],
                                isCompleted: store.isMealCompleted(dateKey: focusedDateKey, slot: slot),
                                // A meal can be ticked off on its day or afterwards, never ahead of time.
                                canComplete: focusedDateKey <= DateHelper.todayKey,
                                note: KitchenBrief.missingNote(for: target, store: store),
                                onEdit: { open(target) },
                                onToggleComplete: { store.toggleMealCompletion(dateKey: focusedDateKey, slot: slot) }
                            )
                        }
                    }
                    .padding(.horizontal, KitchenTheme.Spacing.lg)
                    .padding(.bottom, KitchenTheme.Spacing.md)
                }
                .cardStyle(padding: 0)

                AssistantEntryButton(title: "选菜") { showingAssistant = true }
            }
            .padding(.horizontal)
            .padding(.vertical, KitchenTheme.Spacing.sm)
        }
        .background(KitchenTheme.background)
        .navigationTitle(KitchenRoute.mealPlan.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { syncFocusedDateIfNeeded() }
        .sheet(item: $editingCell) { cell in PlannedMealEditor(state: cell) }
        .sheet(item: $viewingMeal) { target in MealDetailSheet(target: target) }
        .sheet(isPresented: $showingAssistant) { ChefSheet(dateKey: focusedDateKey) }
    }

    /// A meal with a recipe opens the recipe; a bare name opens the name editor.
    private func open(_ target: KitchenBrief.MealTarget) {
        if KitchenBrief.hasRecipe(target, store: store) {
            viewingMeal = target
        } else {
            editingCell = MealCellEditingState(
                dateKey: target.dateKey,
                mealSlot: target.slot,
                value: KitchenBrief.plannedDish(target, store: store) ?? ""
            )
        }
    }

    private func weekButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KitchenTheme.textSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func showCurrentWeek() {
        weekStart = DateHelper.weekStart(for: Date())
        focusedDateKey = DateHelper.todayKey
    }

    private func moveWeek(by days: Int) {
        weekStart = Calendar.current.date(byAdding: .day, value: days, to: weekStart) ?? weekStart
        syncFocusedDateIfNeeded()
    }

    private func syncFocusedDateIfNeeded() {
        let availableKeys = Set(weekDates.map(DateHelper.key(for:)))
        if !availableKeys.contains(focusedDateKey) {
            focusedDateKey = DateHelper.key(for: weekDates.first ?? weekStart)
        }
    }
}

struct PlannedMealEditor: View {
    @Environment(KitchenStore.self) private var store
    let state: MealCellEditingState

    var body: some View {
        MealEditSheet(state: state, onSave: { value in
            store.updateMeal(value, dateKey: state.dateKey, slot: state.mealSlot)
        }, onDelete: {
            store.updateMeal("", dateKey: state.dateKey, slot: state.mealSlot)
        })
    }
}

/// The cream bar with 灶王爷's portrait marks every hand-off to the assistant.
struct AssistantEntryButton: View {
    let title: String
    /// Sits inside a card: smaller portrait and a radius that nests in the card's corner.
    var isInline = false
    let action: () -> Void

    var body: some View {
        let portrait: CGFloat = isInline ? 28 : 40
        Button(action: action) {
            HStack(spacing: isInline ? KitchenTheme.Spacing.sm : KitchenTheme.Spacing.md) {
                Image("HearthPrint")
                    .resizable().scaledToFill()
                    .frame(width: portrait, height: portrait).clipShape(Circle())
                    .accessibilityHidden(true)
                Text(title).font(isInline ? .subheadline.weight(.semibold) : .headline)
                Spacer()
            }
            .foregroundStyle(KitchenTheme.brandForeground)
            .padding(isInline ? KitchenTheme.Spacing.sm : KitchenTheme.Spacing.md)
            .frame(minHeight: 44)
            .background(
                KitchenTheme.brandCream,
                in: RoundedRectangle(cornerRadius: isInline ? 14 : KitchenTheme.cardRadius, style: .continuous)
            )
        }
        .buttonStyle(KitchenPressStyle())
    }
}

struct ChefSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var dateKey: String
    @State private var showingSettings = false

    init(dateKey: String) { _dateKey = State(initialValue: dateKey) }

    var body: some View {
        NavigationStack {
            ScrollView {
                AIChefPanel(planDate: $dateKey,
                            weekDates: DateHelper.weekDates(from: DateHelper.weekStart(for: DateHelper.date(from: dateKey) ?? Date())))
                    .padding()
            }
            .background(KitchenTheme.background)
            .navigationTitle("选菜")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("助手设置")
                }
            }
            .sheet(isPresented: $showingSettings) { SettingsSheet() }
        }
    }
}

// MARK: - Week Day Pill

private struct WeekDayPill: View {
    let date: Date
    let hasMeals: Bool
    let isSelected: Bool
    let isToday: Bool
    let action: () -> Void

    private var weekdayName: String { DateHelper.weekdayName(for: date) }

    private var numberColor: Color {
        if isSelected { return .white }
        return isToday ? KitchenTheme.brandForeground : KitchenTheme.textPrimary
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Text(String(weekdayName.suffix(1)))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : KitchenTheme.textSecondary)

                Text("\(Calendar.current.component(.day, from: date))")
                    .font(.system(.title3, design: .rounded).weight(isSelected || isToday ? .bold : .regular))
                    .foregroundStyle(numberColor)

                Circle()
                    .fill(hasMeals ? (isSelected ? Color.white : KitchenTheme.textTertiary) : .clear)
                    .frame(width: 4, height: 4)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(
                isSelected ? KitchenTheme.brandCrimson : .clear,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
        .buttonStyle(KitchenPressStyle())
        .accessibilityLabel("\(DateHelper.monthDayString(date)) \(weekdayName)\(isToday ? "，今天" : "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - AI Chef Panel

struct AIChefPanel: View {
    @Environment(KitchenStore.self) private var store

    @Binding var planDate: String
    let weekDates: [Date]

    @State private var mode: AIChefMode = .suggest
    @State private var dishName = ""
    @State private var recipeResult: AIRecipeResult?
    @State private var suggestions: [AISuggestion] = []
    @State private var selectedSuggestionID: UUID?
    @State private var planMeal = MealSlot.dinner
    @State private var isLoading = false
    @State private var errorMessage = ""
    @State private var hasLoadedInitialSuggestions = false
    @State private var pendingChange: KitchenChange?
    @State private var pendingEvaluation: MealEvaluation?

    var body: some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.md) {
            HStack(spacing: KitchenTheme.Spacing.sm) {
                Picker("方式", selection: $mode) {
                    Text("推荐").tag(AIChefMode.suggest)
                    Text("点菜").tag(AIChefMode.input)
                }
                .pickerStyle(.segmented)

                if mode == .suggest {
                    Button { fetchSuggestions() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(KitchenTheme.brandForeground)
                    .disabled(isLoading)
                    .accessibilityLabel("换一批")
                }
            }

            if let pendingChange {
                legacyConfirmationCard(pendingChange)
            } else if mode == .input {
                inputModeContent
            } else {
                suggestModeContent
            }
        }
        .onAppear { loadInitialSuggestionsIfNeeded() }
        .onChange(of: mode) { _, newMode in handleModeChange(newMode) }
    }

    @ViewBuilder
    private var errorText: some View {
        if !errorMessage.isEmpty {
            Text(errorMessage)
                .font(.subheadline)
                .foregroundStyle(KitchenTheme.danger)
        }
    }

    @ViewBuilder
    private var inputModeContent: some View {
        TextField("菜名", text: $dishName)
            .submitLabel(.search)
            .onSubmit(fetchRecipe)
            .padding(KitchenTheme.Spacing.md)
            .background(KitchenTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

        FilledButton(title: isLoading ? "查询中…" : "查菜谱") {
            fetchRecipe()
        }
        .disabled(isLoading || dishName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        errorText

        if let recipeResult {
            RecipeResultCard(
                result: recipeResult,
                planDate: $planDate,
                planMeal: $planMeal,
                weekDates: weekDates,
                onArrange: { arrange(recipeResult.dish, ingredients: recipeResult.ingredients, toBuy: $0, source: recipeResult.source) }
            )
        }
    }

    @ViewBuilder
    private var suggestModeContent: some View {
        if isLoading {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, KitchenTheme.Spacing.xl)
        }

        errorText

        ForEach(suggestions.prefix(3)) { suggestion in
            SuggestionCard(
                suggestion: suggestion,
                isSelected: selectedSuggestionID == suggestion.id,
                planDate: $planDate,
                planMeal: $planMeal,
                weekDates: weekDates,
                onTap: {
                    withAnimation(.spring(duration: 0.28, bounce: 0.08)) {
                        selectedSuggestionID = selectedSuggestionID == suggestion.id ? nil : suggestion.id
                    }
                },
                onArrange: { arrange(suggestion.dish, ingredients: suggestion.ingredients, toBuy: $0, source: suggestion.source) }
            )
        }
    }

    // MARK: - Actions

    private func handleModeChange(_ newMode: AIChefMode) {
        recipeResult = nil
        suggestions = []
        selectedSuggestionID = nil
        errorMessage = ""
        if newMode == .suggest { fetchSuggestions() }
    }

    private func fetchRecipe() {
        let trimmed = dishName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isLoading else { return }
        isLoading = true
        errorMessage = ""
        recipeResult = nil
        Task {
            do {
                recipeResult = try await AIChefEngine.recipe(for: trimmed, inventory: store.inventoryItems, store: store)
            } catch { errorMessage = error.localizedDescription }
            isLoading = false
        }
    }

    private func fetchSuggestions() {
        isLoading = true
        errorMessage = ""
        suggestions = []
        selectedSuggestionID = nil
        Task {
            do {
                let result = try await AIChefEngine.suggestions(from: store.inventoryItems, store: store)
                suggestions = result
                selectedSuggestionID = result.first?.id
                if suggestions.isEmpty { errorMessage = "库存太少，先补几样再来。" }
            } catch { errorMessage = error.localizedDescription }
            isLoading = false
        }
    }

    private func arrange(_ dish: String, ingredients: [RecipeIngredient], toBuy: [RecipeIngredient], source: AgentRecipeSource? = nil) {
        let title = dish.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        do {
            let proposal = try makeProposal(title: title, ingredients: ingredients, source: source)
            let prepared = try ActionExecutor(store: store).prepare(KitchenChange(
                id: UUID(),
                kind: .schedule,
                proposal: proposal,
                date: planDate,
                slot: planMeal,
                addShopping: !toBuy.isEmpty,
                shoppingIngredients: toBuy.map { MealIngredient(name: $0.name, quantity: $0.purchaseQuantity, unit: $0.unit) }
            ))
            pendingEvaluation = try MealBalanceService.evaluate(proposal, store: store)
            pendingChange = prepared
            errorMessage = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Converts the legacy assistant's result into the same verified proposal
    /// shape used by the conversational agent before it can touch the kitchen.
    private func makeProposal(title: String, ingredients: [RecipeIngredient], source: AgentRecipeSource?) throws -> MealProposal {
        let dish: MealDish
        let proposalSource: AgentRecipeSource
        if source?.kind == .curated,
           let recipeID = source?.identifier,
           let recipe = RecipeLibrary.recipe(id: recipeID) {
            dish = RecipeLibrary.dish(for: recipe, servings: recipe.servings)
            proposalSource = RecipeLibrary.source(for: recipe)
        } else {
            dish = MealDish(
                id: UUID(),
                name: title,
                ingredients: ingredients.map { MealIngredient(name: $0.name, quantity: $0.quantity, unit: $0.unit) },
                steps: "",
                source: .modelDraft
            )
            proposalSource = .modelDraft
        }
        return RecipeLibrary.verified(MealProposal(
            id: UUID(), servings: nil, minutes: nil, dishes: [dish], source: proposalSource
        ))
    }

    @ViewBuilder
    private func legacyConfirmationCard(_ change: KitchenChange) -> some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.md) {
            Text("核对后再安排")
                .font(.headline)
            Text(change.summary)
                .fixedSize(horizontal: false, vertical: true)
            if let proposal = change.proposal {
                ForEach(proposal.dishes) { dish in
                    Text(dish.name + "：" + dish.ingredients.map {
                        "\($0.name) \($0.quantity.cleanString)\($0.unit)"
                    }.joined(separator: "、"))
                        .font(.subheadline)
                }
            }
            if let selected = change.shoppingIngredients, !selected.isEmpty {
                Text("将加入购物清单：" + selected.map {
                    "\($0.name) \($0.quantity.cleanString)\($0.unit)"
                }.joined(separator: "、"))
                    .font(.footnote)
                    .foregroundStyle(KitchenTheme.textSecondary)
            }
            if let evaluation = pendingEvaluation {
                if evaluation.missing.isEmpty {
                    Label("当前库存够做", systemImage: "checkmark.circle.fill")
                        .font(.footnote.weight(.semibold))
                } else {
                    Text("仍缺：" + evaluation.missing.map {
                        "\($0.name) \($0.quantity.cleanString)\($0.unit)"
                    }.joined(separator: "、"))
                        .font(.footnote)
                        .foregroundStyle(KitchenTheme.warning)
                }
                ForEach(evaluation.notableFindings, id: \.self) { finding in
                    Text(finding)
                        .font(.footnote)
                        .foregroundStyle(KitchenTheme.textSecondary)
                }
            }
            HStack(spacing: KitchenTheme.Spacing.sm) {
                Button("确认安排") { commitLegacyChange(change) }
                    .buttonStyle(.borderedProminent)
                    .tint(KitchenTheme.brandCrimson)
                Button("取消") {
                    pendingChange = nil
                    pendingEvaluation = nil
                }
                    .buttonStyle(.bordered)
            }
            .buttonBorderShape(.capsule)
        }
        .cardStyle()
    }

    private func commitLegacyChange(_ change: KitchenChange) {
        do {
            let receipt = try ActionExecutor(store: store).commit(change)
            pendingChange = nil
            pendingEvaluation = nil
            let destination = "\(DateHelper.shortLabel(forKey: planDate)) \(planMeal.title)"
            store.showToast(
                receipt.summary.contains("购物清单") ? "已安排到\(destination)，并更新购物清单" : "已安排到\(destination)",
                kind: .success
            )
        } catch {
            pendingChange = nil
            pendingEvaluation = nil
            errorMessage = error.localizedDescription
        }
    }

    private func loadInitialSuggestionsIfNeeded() {
        guard !hasLoadedInitialSuggestions else { return }
        hasLoadedInitialSuggestions = true
        // Aim at a free slot so picking a dish does not replace a planned meal by default.
        planMeal = KitchenBrief.defaultPlanSlot(dateKey: planDate, store: store)
        fetchSuggestions()
    }
}

// MARK: - Dish Plan Actions

/// Ingredient chips + plan target + one arrange button.
/// Missing ingredients start selected for purchase; tapping a chip skips it.
private struct DishPlanActions: View {
    @Environment(KitchenStore.self) private var store
    let ingredients: [RecipeIngredient]
    @Binding var planDate: String
    @Binding var planMeal: MealSlot
    let weekDates: [Date]
    let onArrange: ([RecipeIngredient]) -> Void

    @State private var skippedIDs: Set<UUID> = []

    private var toBuy: [RecipeIngredient] {
        ingredients.filter { $0.needToBuy && !skippedIDs.contains($0.id) }
    }

    /// The button names the meal it would replace, so an overwrite is never silent.
    private var arrangeTitle: String {
        let replaced = KitchenBrief.plannedDish(KitchenBrief.MealTarget(dateKey: planDate, slot: planMeal), store: store)
        let action = replaced.map { "替换「\($0)」" } ?? "安排"
        return toBuy.isEmpty ? action : "\(action)并购入 \(toBuy.count) 样"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.md) {
            if !ingredients.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(ingredients) { ingredient in
                        if ingredient.needToBuy {
                            missingChip(ingredient)
                        } else {
                            Text("\(ingredient.name) \(ingredient.quantity.cleanString)\(ingredient.unit)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(KitchenTheme.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                        }
                    }
                }
            }

            PlanSelector(planDate: $planDate, planMeal: $planMeal, weekDates: weekDates)

            FilledButton(title: arrangeTitle) {
                onArrange(toBuy)
            }
        }
    }

    private func missingChip(_ ingredient: RecipeIngredient) -> some View {
        let isSkipped = skippedIDs.contains(ingredient.id)
        return Button {
            if isSkipped { skippedIDs.remove(ingredient.id) } else { skippedIDs.insert(ingredient.id) }
        } label: {
            Label("\(ingredient.name) \(ingredient.purchaseQuantityText)\(ingredient.unit)",
                  systemImage: isSkipped ? "cart" : "cart.fill")
                .font(.caption.weight(.semibold))
                .strikethrough(isSkipped)
                .foregroundStyle(isSkipped ? KitchenTheme.textTertiary : KitchenTheme.brandForeground)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    isSkipped ? Color(.tertiarySystemFill) : KitchenTheme.brandCrimson.opacity(0.10),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("购入\(ingredient.name)")
        .accessibilityAddTraits(isSkipped ? [] : .isSelected)
    }
}

// MARK: - Recipe Result Card

private struct RecipeResultCard: View {
    let result: AIRecipeResult
    @Binding var planDate: String
    @Binding var planMeal: MealSlot
    let weekDates: [Date]
    let onArrange: ([RecipeIngredient]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: KitchenTheme.Spacing.xs) {
                Text(result.dish)
                    .font(.headline)
                Text("来源：\(result.source.label)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(result.source.kind == .modelDraft ? .orange : KitchenTheme.textSecondary)
                if !result.tips.isEmpty {
                    Text(result.tips)
                        .font(.subheadline)
                        .foregroundStyle(KitchenTheme.textSecondary)
                }
            }

            DishPlanActions(
                ingredients: result.ingredients,
                planDate: $planDate,
                planMeal: $planMeal,
                weekDates: weekDates,
                onArrange: onArrange
            )
        }
        .cardStyle()
    }
}

// MARK: - Suggestion Card

private struct SuggestionCard: View {
    let suggestion: AISuggestion
    let isSelected: Bool
    @Binding var planDate: String
    @Binding var planMeal: MealSlot
    let weekDates: [Date]
    let onTap: () -> Void
    let onArrange: ([RecipeIngredient]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onTap) {
                HStack(spacing: KitchenTheme.Spacing.md) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(suggestion.dish)
                            .font(.headline)
                            .foregroundStyle(KitchenTheme.textPrimary)
                        Text(suggestion.reason)
                            .font(.subheadline)
                            .foregroundStyle(KitchenTheme.textSecondary)
                            .lineLimit(isSelected ? nil : 1)
                        Text("来源：\(suggestion.source.label)")
                            .font(.caption2)
                            .foregroundStyle(suggestion.source.kind == .modelDraft ? .orange : KitchenTheme.textTertiary)
                    }

                    Spacer(minLength: 6)

                    if !isSelected && !suggestion.canCookNow {
                        Text("缺 \(suggestion.missingIngredients.count) 样")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(KitchenTheme.brandForeground)
                    }

                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(KitchenTheme.textTertiary)
                        .rotationEffect(.degrees(isSelected ? -180 : 0))
                }
                .padding(KitchenTheme.Spacing.lg)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if isSelected {
                DishPlanActions(
                    ingredients: suggestion.ingredients,
                    planDate: $planDate,
                    planMeal: $planMeal,
                    weekDates: weekDates,
                    onArrange: onArrange
                )
                .padding([.horizontal, .bottom], KitchenTheme.Spacing.lg)
            }
        }
        .cardStyle(padding: 0)
    }
}

// MARK: - Meal Edit Sheet

struct MealEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let state: MealCellEditingState
    let onSave: (String) -> Void
    let onDelete: () -> Void

    @State private var value: String
    @FocusState private var isFieldFocused: Bool

    init(state: MealCellEditingState, onSave: @escaping (String) -> Void, onDelete: @escaping () -> Void) {
        self.state = state
        self.onSave = onSave
        self.onDelete = onDelete
        _value = State(initialValue: state.value)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("菜名", text: $value, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($isFieldFocused)
                    .submitLabel(.done)

                if !state.value.isEmpty {
                    Section {
                        Button("清除", role: .destructive) {
                            onDelete()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("\(DateHelper.shortLabel(forKey: state.dateKey)) \(state.mealSlot.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(value)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { isFieldFocused = true }
    }
}
