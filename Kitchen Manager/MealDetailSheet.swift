import SwiftUI

/// The recipe of a planned meal, laid out for cooking: what each dish needs,
/// what the kitchen is short of, the steps, and marking the meal eaten.
struct MealDetailSheet: View {
    @Environment(KitchenStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let target: KitchenBrief.MealTarget

    @State private var editingCell: MealCellEditingState?

    private var proposal: MealProposal? { store.agentState.entries[target.id]?.proposal }
    private var isCompleted: Bool { store.isMealCompleted(dateKey: target.dateKey, slot: target.slot) }
    private var canComplete: Bool { target.dateKey <= DateHelper.todayKey }

    private var mealDuration: String {
        guard let proposal, proposal.dishes.count > 1, let minutes = proposal.minutes else { return "" }
        return "整餐约 \(minutes) 分钟"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    ForEach(proposal?.dishes ?? []) { dish in
                        RecipeSpread(dish: dish, servings: proposal?.servings,
                                     minutes: proposal?.dishes.count == 1 ? proposal?.minutes : nil,
                                     isCompleted: isCompleted, fallbackSource: proposal?.source)
                    }
                    if canComplete {
                        FilledButton(title: isCompleted ? "还没吃，恢复库存" : "吃完了") {
                            store.toggleMealCompletion(dateKey: target.dateKey, slot: target.slot)
                            dismiss()
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
            }
            .background(KitchenTheme.background)
            .navigationTitle(KitchenBrief.label(for: target))
            .navigationSubtitle(mealDuration)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("编辑") {
                        editingCell = MealCellEditingState(
                            dateKey: target.dateKey,
                            mealSlot: target.slot,
                            value: KitchenBrief.plannedDish(target, store: store) ?? ""
                        )
                    }
                }
            }
            .sheet(item: $editingCell) { cell in PlannedMealEditor(state: cell) }
            // Renaming or clearing the meal drops its recipe; there is nothing left to show.
            .onChange(of: KitchenBrief.hasRecipe(target, store: store)) { _, hasRecipe in
                if !hasRecipe { dismiss() }
            }
        }
    }
}
