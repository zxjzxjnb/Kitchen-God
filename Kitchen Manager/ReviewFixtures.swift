#if DEBUG
import SwiftUI

/// Opens one sheet at launch for simulator layout review:
/// `KITCHEN_REVIEW_SHEET=mealDetail` or `settings`.
/// The meal-detail fixture runs on an in-memory kitchen, so the app's own data is not touched.
struct ReviewSheetModifier: ViewModifier {
    private enum Sheet: String, Identifiable {
        case mealDetail, settings
        var id: String { rawValue }
    }

    @State private var sheet = ProcessInfo.processInfo.environment["KITCHEN_REVIEW_SHEET"].flatMap(Sheet.init(rawValue:))
    @State private var fixture = ReviewSheetModifier.scheduledMeal()

    func body(content: Content) -> some View {
        content.sheet(item: $sheet) { sheet in
            switch sheet {
            case .settings:
                SettingsSheet()
            case .mealDetail:
                if let fixture {
                    MealDetailSheet(target: fixture.target).environment(fixture.store)
                }
            }
        }
    }

    /// Tonight's dinner scheduled from the recipe library through the same executor the agent uses.
    private static func scheduledMeal() -> (store: KitchenStore, target: KitchenBrief.MealTarget)? {
        guard ProcessInfo.processInfo.environment["KITCHEN_REVIEW_SHEET"] == Sheet.mealDetail.rawValue,
              let recipe = RecipeLibrary.match(dishName: "番茄炒蛋") else { return nil }
        let store = KitchenStore(inMemory: true)
        store.inventoryItems = InventoryItem.samples
        let dish = RecipeLibrary.dish(for: recipe, servings: 2)
        let proposal = MealProposal(id: UUID(), servings: 2, minutes: recipe.minutes, dishes: [dish],
                                    source: RecipeLibrary.proposalSource(for: [dish]))
        let target = KitchenBrief.MealTarget(dateKey: DateHelper.todayKey, slot: .dinner)
        let executor = ActionExecutor(store: store)
        guard let change = try? executor.prepare(KitchenChange(
            id: UUID(), kind: .schedule, proposal: proposal, date: target.dateKey, slot: target.slot
        )), (try? executor.commit(change)) != nil else { return nil }
        return (store, target)
    }
}
#endif
