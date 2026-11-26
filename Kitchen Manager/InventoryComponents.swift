import SwiftUI

struct InventoryItemRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let item: InventoryItem
    let status: InventoryStatusInfo?
    let onAdjust: (Double) -> Void
    let onEdit: () -> Void

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    editButton
                    quantityControls.frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                HStack(spacing: 8) {
                    editButton
                    quantityControls
                }
            }
        }
    }

    private var editButton: some View {
        Button(action: onEdit) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .foregroundStyle(KitchenTheme.textPrimary)
                if let status {
                    Text(status.text)
                        .font(.subheadline)
                        .foregroundStyle(status.color)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("编辑\(item.name)")
        .accessibilityValue(status?.text ?? "")
    }

    /// One tap moves a useful amount: 50 for grams, half for 斤 and litres, one for counted things.
    private var step: Double { KitchenData.quantityStep(for: item.unit) }

    private var quantityControls: some View {
        HStack(spacing: 0) {
            // Stepping down past zero asks how the item left the kitchen instead of leaving a "0" row.
            InventoryAdjustButton(symbol: "minus", label: "减少\(item.name) \(step.cleanString)\(item.unit)") { onAdjust(-step) }
            Text("\(item.quantity)\(item.unit)")
                .font(.subheadline.monospacedDigit())
                .fixedSize()
            InventoryAdjustButton(symbol: "plus", label: "增加\(item.name) \(step.cleanString)\(item.unit)") { onAdjust(step) }
        }
    }
}

struct InventoryAdjustButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(KitchenTheme.textSecondary)
                .frame(width: 28, height: 28)
                .background(Color(.tertiarySystemFill), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }
}

#Preview("单条库存行") {
    List {
        InventoryItemRow(
            item: InventoryItem.samples[0],
            status: InventoryStatusInfo(text: "1 天后到期", color: KitchenTheme.warning, level: .warning),
            onAdjust: { _ in },
            onEdit: {}
        )
    }
}
