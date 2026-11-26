import SwiftUI

// MARK: - Category Filter

struct CategoryFilterBar: View {
    let categories: [String]
    @Binding var selection: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: KitchenTheme.Spacing.sm) {
                ForEach(["全部"] + categories, id: \.self) { category in
                    KitchenChip(title: category, isSelected: selection == category) {
                        selection = category
                    }
                }
            }
        }
        .scrollClipDisabled()
    }
}

struct KitchenChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(KitchenType.detail.weight(.semibold))
                .foregroundStyle(isSelected ? Color.white : KitchenTheme.textPrimary)
                .padding(.horizontal, KitchenTheme.Spacing.md)
                .padding(.vertical, 7)
                .background(isSelected ? KitchenTheme.brandCrimson : KitchenTheme.surface, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(KitchenPressStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Buttons

struct FilledButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(KitchenType.body.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(KitchenTheme.brandCrimson)
        .controlSize(.large)
    }
}

// MARK: - Flow Layout

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(maxWidth: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(maxWidth: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let widthWithItem = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if widthWithItem > maxWidth, !current.indices.isEmpty {
                rows.append(current)
                current = Row(indices: [index], width: size.width, height: size.height)
            } else {
                current.indices.append(index)
                current.width = widthWithItem
                current.height = max(current.height, size.height)
            }
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - Toast

enum ToastKind {
    case info, success, warning, error

    var symbol: String {
        switch self {
        case .info:    return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error:   return "xmark.circle.fill"
        }
    }

    var iconColor: Color {
        switch self {
        case .info:    return KitchenTheme.brandForeground
        case .success: return KitchenTheme.brandGold
        case .warning: return KitchenTheme.warning
        case .error:   return KitchenTheme.danger
        }
    }
}

struct ToastView: View {
    let message: String
    var kind: ToastKind = .info

    var body: some View {
        HStack(spacing: KitchenTheme.Spacing.sm) {
            Image(systemName: kind.symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(kind.iconColor)
            Text(message)
                .font(KitchenType.body.weight(.semibold))
                .foregroundStyle(KitchenTheme.textPrimary)
        }
        .padding(.horizontal, KitchenTheme.Spacing.lg + 2)
        .padding(.vertical, KitchenTheme.Spacing.md)
        .background(.regularMaterial, in: Capsule())
        .kitchenShadow()
    }
}

// MARK: - Meal Slot Row

struct MealSlotRow: View {
    let slot: MealSlot
    let dish: String?
    let isCompleted: Bool
    let canComplete: Bool
    /// The next meal to eat: a larger name and a labelled completion button.
    var isFocused = false
    /// What the meal still needs, such as "缺 鸡蛋、葱".
    var note: String? = nil
    /// Offered on an empty, focused slot.
    var onAsk: (() -> Void)? = nil
    let onEdit: () -> Void
    let onToggleComplete: () -> Void

    private var name: String {
        dish?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var nameColor: Color {
        if name.isEmpty { return isFocused ? KitchenTheme.textSecondary : KitchenTheme.textTertiary }
        return isCompleted ? KitchenTheme.textSecondary : KitchenTheme.textPrimary
    }

    var body: some View {
        HStack(spacing: KitchenTheme.Spacing.md) {
            Button(action: onEdit) {
                HStack(spacing: KitchenTheme.Spacing.md) {
                    Image(systemName: slot.symbolName)
                        .foregroundStyle(KitchenTheme.brandForeground)
                        .frame(width: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name.isEmpty ? slot.title : name)
                            .font(isFocused && !name.isEmpty ? .title3.weight(.semibold) : .body)
                            .foregroundStyle(nameColor)
                            .strikethrough(isCompleted)
                            .fixedSize(horizontal: false, vertical: true)
                        if let note, !isCompleted {
                            Text(note)
                                .font(.subheadline)
                                .foregroundStyle(KitchenTheme.warning)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name.isEmpty ? "安排\(slot.title)" : "\(slot.title)，\(name)")
            .accessibilityValue(isCompleted ? "" : note ?? "")

            if name.isEmpty {
                if let onAsk {
                    Button("问灶王爷", action: onAsk)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .tint(KitchenTheme.brandForeground)
                        .frame(minHeight: 44)
                        .accessibilityLabel("问灶王爷\(slot.title)吃什么")
                }
            } else if canComplete {
                if isFocused && !isCompleted {
                    Button("吃完了", action: onToggleComplete)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .tint(KitchenTheme.brandCrimson)
                        .frame(minHeight: 44)
                } else {
                    Button(action: onToggleComplete) {
                        Image(systemName: isCompleted ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isCompleted ? KitchenTheme.brandGold : KitchenTheme.textTertiary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("吃完了")
                    .accessibilityValue(isCompleted ? "已完成" : "未完成")
                }
            }
        }
    }
}

// MARK: - Plan Selector

struct PlanSelector: View {
    @Binding var planDate: String
    @Binding var planMeal: MealSlot
    let weekDates: [Date]

    var body: some View {
        HStack(spacing: KitchenTheme.Spacing.sm) {
            Picker("日期", selection: $planDate) {
                ForEach(weekDates, id: \.self) { date in
                    let key = DateHelper.key(for: date)
                    Text(DateHelper.shortLabel(forKey: key)).tag(key)
                }
            }
            .pickerStyle(.menu)

            Picker("餐次", selection: $planMeal) {
                ForEach(MealSlot.allCases) { slot in
                    Label(slot.title, systemImage: slot.symbolName).tag(slot)
                }
            }
            .pickerStyle(.menu)
        }
    }
}
