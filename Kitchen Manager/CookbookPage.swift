import SwiftUI

/// A browsable, offline entry point to the same recipes used by the assistant.
struct CookbookPage: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var recipes: [CuratedRecipe] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return RecipeLibrary.recipes }
        return RecipeLibrary.recipes.filter { recipe in
            ([recipe.name] + recipe.aliases + recipe.tags + recipe.ingredients.map(\.name))
                .contains { $0.localizedStandardContains(term) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(recipes) { recipe in
                    NavigationLink(value: recipe.id) {
                        HStack {
                            Text(recipe.name).foregroundStyle(KitchenTheme.textPrimary)
                            Spacer()
                            Text("\(recipe.minutes) 分钟")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(KitchenTheme.textSecondary)
                        }
                        .padding(.vertical, 5)
                    }
                }
                .listRowBackground(KitchenTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(KitchenTheme.background)
            .overlay {
                if recipes.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .searchable(text: $query, prompt: "搜菜名、食材或做法")
            .navigationTitle("家常菜谱")
            .navigationDestination(for: String.self) { id in
                if let recipe = RecipeLibrary.recipe(id: id) {
                    ScrollView {
                        RecipeSpread(dish: RecipeLibrary.dish(for: recipe, servings: recipe.servings),
                                     servings: recipe.servings, minutes: recipe.minutes, isCompleted: false)
                            .padding(20)
                            .frame(maxWidth: 600)
                            .frame(maxWidth: .infinity)
                    }
                    .background(KitchenTheme.background)
                    .navigationTitle("家常菜谱")
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

/// Shared by the offline cookbook and scheduled meals. Quantities, shortages
/// and instructions all come from the dish stored for this number of servings.
struct RecipeSpread: View {
    @Environment(KitchenStore.self) private var store
    let dish: MealDish
    let servings: Int?
    let minutes: Int?
    let isCompleted: Bool
    var fallbackSource: AgentRecipeSource? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                if let source = dish.source ?? fallbackSource {
                    Label(source.kind.title, systemImage: "book.pages")
                }
                Spacer()
                if let servings { Label("\(servings) 人份", systemImage: "person.2") }
                if let minutes { Label("\(minutes) 分钟", systemImage: "clock") }
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(KitchenTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

            Text(dish.name)
                .font(KitchenType.title(36, relativeTo: .largeTitle))
                .foregroundStyle(KitchenTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)

            if let art = dish.printAsset {
                KitchenPrint(asset: art)
                    .aspectRatio(1.92, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
            }

            if !dish.ingredients.isEmpty {
                sectionTitle("备料")
                VStack(spacing: 0) {
                    ForEach(Array(dish.ingredients.enumerated()), id: \.offset) { _, ingredient in
                        ingredientRow(ingredient)
                        Divider()
                    }
                }
            }
            if let pantry = dish.pantry, !pantry.isEmpty {
                Text("常备  " + pantry.joined(separator: "、"))
                    .font(.footnote)
                    .foregroundStyle(KitchenTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !dish.steps.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sectionTitle("做法")
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(dish.steps.split(separator: "\n").enumerated()), id: \.offset) { _, line in
                        Text(String(line))
                            .font(.body)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .textSelection(.enabled)
            }
        }
        .foregroundStyle(KitchenTheme.textPrimary)
    }

    private func sectionTitle(_ title: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(KitchenType.title(22, relativeTo: .title2))
                .accessibilityAddTraits(.isHeader)
            Rectangle().fill(KitchenTheme.rule).frame(height: 1)
        }
    }

    private func ingredientRow(_ ingredient: MealIngredient) -> some View {
        let shortage = isCompleted ? 0 : KitchenBrief.shortage(of: ingredient, store: store)
        return HStack {
            Text(ingredient.name)
            Spacer()
            if shortage > 0 {
                Text("缺 \(shortage.cleanString)\(ingredient.unit)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(KitchenTheme.brandForeground)
            }
            Text("\(ingredient.quantity.cleanString) \(ingredient.unit)")
                .monospacedDigit()
        }
        .font(.subheadline)
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }
}
