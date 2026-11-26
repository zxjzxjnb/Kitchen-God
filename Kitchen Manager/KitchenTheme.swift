import SwiftUI

// MARK: - KitchenTheme
//
// Design tokens for the Kitchen Manager app.
//
// Brand model: 灶王爷 ("Kitchen God") shows up as a low-key persistent presence —
// crimson is the single accent; gold is reserved for completion moments
// (a finished meal, a successful toast). Everything else follows iOS HIG
// (adaptive surfaces, semantic colors, Dynamic Type).

enum KitchenTheme {

    // MARK: Brand

    static let brandCrimson    = Color("BrandCrimson")
    static let brandForeground = Color("BrandForeground")
    static let brandGold       = Color("BrandGold")
    static let brandCream      = Color("BrandCream")

    // MARK: Surfaces (system)

    static let background      = Color("AlmanacPaper")
    static let surface         = Color("AlmanacSurface")

    // MARK: Semantic (system)

    static let warning = Color("AlmanacWarning")
    static let danger  = Color.red

    // MARK: Text (system)

    static let textPrimary   = Color("AlmanacInk")
    static let textSecondary = Color("AlmanacMuted")
    static let textTertiary  = Color.secondary
    static let rule = textPrimary.opacity(0.19)

    // MARK: Layout

    static let cardRadius: CGFloat = 18

    enum Spacing {
        static let xs:  CGFloat = 4
        static let sm:  CGFloat = 8
        static let md:  CGFloat = 12
        static let lg:  CGFloat = 16
        static let xl:  CGFloat = 24
    }
}

// MARK: - Typography

enum KitchenType {
    static func title(_ size: CGFloat, relativeTo style: Font.TextStyle = .title) -> Font {
        .custom("HearthDisplay", size: size, relativeTo: style)
    }

    static let display = title(34, relativeTo: .largeTitle)
    static let body    = Font.subheadline
    static let detail  = Font.caption
}

// MARK: - Shadow

extension View {
    /// Soft shadow for floating overlays (toast) only; cards stay flat.
    func kitchenShadow() -> some View {
        shadow(color: Color.black.opacity(0.08), radius: 16, y: 8)
    }
}

// MARK: - Button style

struct KitchenPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Card

struct CardStyle: ViewModifier {
    var padding: CGFloat = KitchenTheme.Spacing.lg

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                KitchenTheme.surface,
                in: RoundedRectangle(cornerRadius: KitchenTheme.cardRadius, style: .continuous)
            )
    }
}

extension View {
    func cardStyle(padding: CGFloat = KitchenTheme.Spacing.lg) -> some View {
        modifier(CardStyle(padding: padding))
    }
}
