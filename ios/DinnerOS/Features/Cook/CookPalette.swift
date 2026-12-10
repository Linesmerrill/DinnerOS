import SwiftUI

/// The colors the cooking screen's shared pieces draw with (the checklist, the step text, its
/// timers and spices, Cook To, My Notes): the app's own in Step by Step, and the Recipe Card's
/// warm paper (`DS.Colors.card…`) on the card (issue 3). In dark the two are the same colors,
/// so the card looks as it did.
struct CookPalette: Equatable {
    /// Whether this is the Recipe Card's paper.
    var isCard: Bool

    var text: Color { isCard ? DS.Colors.cardText : Color.primary }
    var secondaryText: Color { isCard ? DS.Colors.cardSecondaryText : DS.Colors.secondaryText }
    /// Headings, step numbers, the current step's edge and a ticked box.
    var accent: Color { isCard ? DS.Colors.cardStepNumber : DS.Colors.accent }
    var timer: Color { isCard ? DS.Colors.cardTimer : Color.accentColor }
    var spice: Color { isCard ? DS.Colors.cardSpice : Color.spicyIngredient }
    var leftovers: Color { isCard ? DS.Colors.cardLeftovers : DS.Colors.warningText }
    /// A chip's or a box's thin edge.
    var hairline: Color { isCard ? DS.Colors.cardHairline : DS.Colors.cardStroke.opacity(0.5) }

    /// Cook To and a step's swap note. On the card in light, a deeper cream than the paper;
    /// otherwise the gray fill they always had.
    func panel(_ scheme: ColorScheme) -> AnyShapeStyle {
        isCard && scheme == .light ? AnyShapeStyle(DS.Colors.cardPanel) : AnyShapeStyle(.quaternary.opacity(0.4))
    }

    /// My Notes: like `panel`, but on the system's quiet fill in Step by Step and in dark.
    func notes(_ scheme: ColorScheme) -> AnyShapeStyle {
        isCard && scheme == .light ? AnyShapeStyle(DS.Colors.cardPanel) : AnyShapeStyle(DS.Colors.subtleFill)
    }

    static let app = CookPalette(isCard: false)
    static let card = CookPalette(isCard: true)
}

extension EnvironmentValues {
    @Entry var cookPalette: CookPalette = .app
}
