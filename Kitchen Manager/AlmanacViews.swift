import SwiftUI

/// One print block per visual subject. The layout sets the crop, so artwork
/// never determines the width of its parent (including on split-screen iPad).
struct KitchenPrint: View {
    let asset: String
    var alignment: Alignment = .center

    var body: some View {
        Color.clear
            .overlay(alignment: alignment) {
                GeometryReader { box in
                    Image(asset)
                        .resizable()
                        .scaledToFill()
                        .frame(width: box.size.width, height: box.size.height, alignment: alignment)
                        .clipped()
                }
            }
            .accessibilityHidden(true)
    }
}

struct AlmanacHeading<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(title)
                .font(KitchenType.title(43, relativeTo: .largeTitle))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            trailing()
        }
        .foregroundStyle(KitchenTheme.textPrimary)
    }
}

struct AlmanacControl: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.medium))
            .frame(width: 44, height: 44)
            .background(KitchenTheme.surface, in: Circle())
            .overlay { Circle().strokeBorder(KitchenTheme.rule, lineWidth: 0.7) }
    }
}

struct HearthAlmanac: View {
    let season: FolkCalendar.Snapshot
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 0) {
            KitchenPrint(asset: "HearthPrint", alignment: .top)
                .aspectRatio(1.04, contentMode: .fit)
            VStack(spacing: 8) {
                Text("节气")
                    .font(.caption.weight(.medium))
                Rectangle().frame(width: 23, height: 1).opacity(0.6)
                Text(season.currentTerm.name.map(String.init).joined(separator: "\n"))
                    .font(KitchenType.title(31))
                    .multilineTextAlignment(.center)
                    .fixedSize()
            }
            .padding(.horizontal, typeSize.isAccessibilitySize ? 7 : 12)
            .frame(minWidth: 63, maxHeight: .infinity)
            .foregroundStyle(Color(red: 1, green: 0.91, blue: 0.76))
        }
        .background(Color(red: 0.41, green: 0.13, blue: 0.09))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("节气，" + season.currentTerm.name)
    }
}

extension MealDish {
    var printAsset: String? {
        source?.kind == .curated && source?.identifier == "tomato-scrambled-eggs" ? "TomatoEggPrint" : nil
    }
}
