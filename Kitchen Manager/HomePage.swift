import SwiftUI

/// The kitchen overview lives inside ContentView's kitchen navigation stack.
/// It reads top-down as the daily loop: the next meal, food that needs using,
/// then the four working pages with their current state.
struct HomePage: View {
    @Environment(KitchenStore.self) private var store
    @Environment(\.askAgent) private var askAgent
    @State private var showingSettings = false
    @State private var editingCell: MealCellEditingState?
    @State private var viewingMeal: KitchenBrief.MealTarget?

    private var todayKey: String { DateHelper.todayKey }
    private var todayMeals: [MealSlot: String] { store.mealPlans[todayKey] ?? [:] }
    private var attention: [KitchenBrief.AttentionItem] { KitchenBrief.attentionItems(store: store) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: KitchenTheme.Spacing.lg) {
                kitchenHeader
                todayCard

                if !attention.isEmpty {
                    attentionCard
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: KitchenTheme.Spacing.md) {
                    ForEach(KitchenRoute.allCases) { route in
                        NavigationLink(value: route) {
                            destinationTile(route)
                        }
                        .buttonStyle(KitchenPressStyle())
                    }
                }
            }
            .frame(maxWidth: 640)
            .padding(KitchenTheme.Spacing.lg)
            .frame(maxWidth: .infinity)
        }
        .background(KitchenTheme.background)
        .navigationTitle("厨房")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showingSettings) { SettingsSheet() }
        .sheet(item: $editingCell) { cell in PlannedMealEditor(state: cell) }
        .sheet(item: $viewingMeal) { target in MealDetailSheet(target: target) }
    }

    private var kitchenHeader: some View {
        let count = KitchenBrief.mainSlots.filter { !(todayMeals[$0] ?? "").isEmpty }.count
        return VStack(alignment: .leading, spacing: 12) {
            AlmanacHeading(title: "我的厨房") {
                Button { showingSettings = true } label: { AlmanacControl(symbol: "gearshape") }
                    .accessibilityLabel("设置")
            }
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(DateHelper.shortLabel(forKey: todayKey))
                        .font(.caption.weight(.medium))
                    Text("今日已安排")
                        .font(.subheadline.weight(.semibold))
                    HStack(alignment: .lastTextBaseline, spacing: 4) {
                        Text("\(count)").font(.system(size: 52, weight: .medium, design: .serif))
                        Text("/ 3 餐").font(.headline)
                    }
                    .accessibilityElement(children: .combine)
                }
                .foregroundStyle(Color(red: 1, green: 0.95, blue: 0.79))
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                KitchenPrint(asset: "MarketPrint")
                    .aspectRatio(1.28, contentMode: .fit)
                    .frame(maxWidth: 206)
            }
            .background(Color(red: 0.09, green: 0.23, blue: 0.16))
            .clipShape(RoundedRectangle(cornerRadius: 7))
        }
    }

    // MARK: - Today

    private var todayCard: some View {
        let focus = KitchenBrief.focusSlot(store: store)
        return VStack(alignment: .leading, spacing: KitchenTheme.Spacing.md) {
            Text("今日餐桌")
                .font(KitchenType.title(22, relativeTo: .title2))
                .padding(.horizontal, KitchenTheme.Spacing.xs)

            VStack(spacing: KitchenTheme.Spacing.xs) {
                ForEach(KitchenBrief.mainSlots) { slot in
                    let target = KitchenBrief.MealTarget(dateKey: todayKey, slot: slot)
                    let isFocused = slot == focus
                    MealSlotRow(
                        slot: slot,
                        dish: todayMeals[slot],
                        isCompleted: store.isMealCompleted(dateKey: todayKey, slot: slot),
                        canComplete: true,
                        isFocused: isFocused,
                        note: isFocused ? KitchenBrief.missingNote(for: target, store: store) : nil,
                        onAsk: isFocused ? { askAgent(KitchenBrief.mealQuestion(for: target)) } : nil,
                        onEdit: { open(target) },
                        onToggleComplete: { store.toggleMealCompletion(dateKey: todayKey, slot: slot) }
                    )
                }
                Divider()
                    .padding(.vertical, KitchenTheme.Spacing.sm)
                HydrationRow(
                    amountML: store.todayHydrationAmountML,
                    goalML: store.dailyWaterGoalML,
                    onAddWater: { store.addHydration(amountML: 250, drinkName: "水") }
                )
            }
            .cardStyle()
        }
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

    // MARK: - Attention

    private var attentionCard: some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.md) {
            Text("食材提醒")
                .font(KitchenType.title(20, relativeTo: .headline))
            NavigationLink(value: KitchenRoute.inventory) {
                HStack(alignment: .center, spacing: KitchenTheme.Spacing.sm) {
                    FlowLayout(spacing: KitchenTheme.Spacing.sm) {
                        ForEach(attention.prefix(4)) { entry in
                            HStack(spacing: KitchenTheme.Spacing.xs) {
                                Text(entry.item.name)
                                    .foregroundStyle(KitchenTheme.textPrimary)
                                Text(entry.status.text)
                                    .foregroundStyle(entry.status.color)
                            }
                            .attentionChip()
                        }
                        if attention.count > 4 {
                            Text("+\(attention.count - 4)")
                                .foregroundStyle(KitchenTheme.textSecondary)
                                .attentionChip()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KitchenTheme.textTertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(KitchenPressStyle())
            .accessibilityElement(children: .combine)
            .accessibilityHint("打开库存")

            if let question = KitchenBrief.useSoonQuestion(store: store) {
                AssistantEntryButton(title: "问灶王爷怎么用掉", isInline: true) { askAgent(question) }
            }
        }
        .cardStyle()
    }

    // MARK: - Destinations

    private func destinationTile(_ route: KitchenRoute) -> some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.sm) {
            HStack(spacing: KitchenTheme.Spacing.sm) {
                Image(systemName: route.symbolName)
                    .foregroundStyle(KitchenTheme.brandForeground)
                    .frame(width: 24, alignment: .leading)
                    .accessibilityHidden(true)
                Text(route.title)
                    .font(.headline)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(KitchenTheme.textTertiary)
                    .accessibilityHidden(true)
            }

            tileContent(route)
            Spacer(minLength: 0)
        }
        .foregroundStyle(KitchenTheme.textPrimary)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
        .cardStyle()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func tileContent(_ route: KitchenRoute) -> some View {
        switch route {
        case .mealPlan:
            let tomorrow = tomorrowDishes
            tileLine(tomorrow.isEmpty ? "明天还没安排" : "明天 · " + tomorrow.joined(separator: "、"),
                     style: tomorrow.isEmpty ? KitchenTheme.textTertiary : KitchenTheme.textSecondary, lines: 2)
        case .shopping:
            let pending = store.shoppingState.items.filter { !$0.isChecked }
            if pending.isEmpty {
                tileLine("没有要买的", style: KitchenTheme.textTertiary)
            } else {
                tileFigure("\(pending.count) 项 · \(pending.reduce(0) { $0 + $1.estimatedTotalCost }.currencyText)")
                tileLine(pending.map(\.name).joined(separator: "、"))
            }
        case .inventory:
            let restock = KitchenBrief.restockCandidates(store: store).map(\.name)
            tileFigure("\(store.inventoryItems.count) 样")
            if !restock.isEmpty {
                tileLine(restock.prefix(2).joined(separator: "、") + "该补了", style: KitchenTheme.warning)
            }
        case .budget:
            let remaining = store.projectedBudgetRemaining
            let budget = max(store.budgetState.monthlyBudget, 1)
            tileFigure("\(remaining >= 0 ? "可用" : "超支") \(abs(remaining).currencyText)",
                       style: remaining >= 0 ? KitchenTheme.textPrimary : KitchenTheme.danger)
            ProgressView(value: min(max((budget - remaining) / budget, 0), 1))
                .tint(remaining >= 0 ? KitchenTheme.brandForeground : KitchenTheme.danger)
                .accessibilityHidden(true)
        }
    }

    private var tomorrowDishes: [String] {
        let key = DateHelper.key(for: Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date())
        return KitchenBrief.mainSlots.compactMap {
            KitchenBrief.plannedDish(KitchenBrief.MealTarget(dateKey: key, slot: $0), store: store)
        }
    }

    private func tileFigure(_ text: String, style: Color = KitchenTheme.textPrimary) -> some View {
        Text(text)
            .font(.subheadline.weight(.medium).monospacedDigit())
            .foregroundStyle(style)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }

    private func tileLine(_ text: String, style: Color = KitchenTheme.textSecondary, lines: Int = 1) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(style)
            .lineLimit(lines)
            .multilineTextAlignment(.leading)
    }
}

private extension View {
    func attentionChip() -> some View {
        font(.subheadline.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.tertiarySystemFill), in: Capsule())
    }
}

private struct HydrationRow: View {
    let amountML: Int
    let goalML: Int
    let onAddWater: () -> Void

    private var progress: Double { min(Double(amountML) / Double(max(goalML, 1)), 1) }

    var body: some View {
        HStack(spacing: KitchenTheme.Spacing.md) {
            Image(systemName: "drop.fill")
                .foregroundStyle(KitchenTheme.brandForeground)
                .frame(width: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text("\(amountML) / \(goalML) ml")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(KitchenTheme.textSecondary)
                ProgressView(value: progress)
                    .tint(KitchenTheme.brandForeground)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("饮水 \(amountML) 毫升，目标 \(goalML) 毫升")

            Button("+250ml", action: onAddWater)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(KitchenTheme.brandForeground)
                .accessibilityLabel("记录饮水 250 毫升")
        }
        .frame(minHeight: 44)
    }
}
