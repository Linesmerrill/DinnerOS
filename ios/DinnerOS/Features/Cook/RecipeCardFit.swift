import CoreGraphics
import Foundation

/// How the cooking screen shows the steps: one after another, or every step at once on one
/// screen like the back of a meal-kit recipe card, so several people can cook from it.
nonisolated enum CookStepsView: String, CaseIterable, Identifiable {
    case steps
    case card
    var id: String { rawValue }

    /// Where the person's last pick is kept, per device.
    static let storageKey = "cook.stepsView"

    /// The view to show: the person's last pick on this device, else the recipe card on an iPad
    /// on its side and step by step everywhere else. A phone never gets the card unless the
    /// person picked it.
    static func resolve(saved: String, isPad: Bool, size: CGSize) -> CookStepsView {
        if let picked = CookStepsView(rawValue: saved) { return picked }
        return isPad && size.width > size.height ? .card : .steps
    }

    /// For the UI tests (`QA_COOK_VIEW`): "steps" or "card" saves that pick as the app starts,
    /// "reset" forgets it, and "keep" leaves it. A QA run that says nothing gets step by step, so
    /// the existing cooking checks see the screen they were written for.
    /// Returns the value to save, `""` to forget it, or `nil` to leave it.
    static func launchOverride(environment: [String: String]) -> String? {
        switch environment["QA_COOK_VIEW"] {
        case "steps": "steps"
        case "card": "card"
        case "reset": ""
        case "keep": nil
        default: environment["QA_MARKERS"] == "1" ? "steps" : nil
        }
    }
}

/// The recipe card's text size, picked from its settings menu.
nonisolated enum RecipeCardTextSize: String, CaseIterable, Identifiable {
    case smaller, standard, larger
    var id: String { rawValue }

    static let storageKey = "cook.cardTextSize"

    /// How much bigger or smaller than a card that just fits the screen. Larger runs past the
    /// screen's bottom, so the card scrolls; smaller leaves room under it.
    var factor: CGFloat {
        switch self {
        case .smaller: 0.85
        case .standard: 1
        case .larger: 1.2
        }
    }
}

/// The math that sizes the recipe card to the screen.
nonisolated enum RecipeCardFit {
    /// Under this the text is too small to read from the counter, so the card scrolls instead.
    /// The text size picked moves it too (`factor`): a card too tall for the screen sits at this
    /// floor, so a floor the size didn't move left Smaller and Larger the same as Default on a
    /// phone and on a long recipe (Merrill, build 140).
    static let minScale: CGFloat = 0.55
    /// A short recipe isn't blown up past its normal text size.
    static let maxScale: CGFloat = 1
    /// The ingredients' share of the width when they sit beside the steps.
    static let ingredientsShare: CGFloat = 0.27
    /// The side column's share when each step holds its own ingredients: it keeps only the dish,
    /// what no step uses, and the notes, so the steps get more of the width.
    static let sideShareByStep: CGFloat = 0.2
    /// The ingredient column is never narrower than this, in the card's own points.
    static let ingredientsMinWidth: CGFloat = 270
    /// A step's photo's share of its box when it sits beside the step's own ingredients.
    static let besideListPhotoShare: CGFloat = 0.38
    /// Whether a step's photo sits beside its ingredients, in a box `screenWidth` points wide on
    /// the screen: an iPad's boxes, where the list keeps room for its names beside it, and not a
    /// phone's ("Penne…" was cut short). Judged on the screen, not in the card's points, so it
    /// doesn't flip as the card's scale is fitted and keep the fit from settling.
    static func photoBesideList(screenWidth: CGFloat) -> Bool {
        screenWidth >= 290
    }

    /// The most columns of steps, however many steps.
    static let maxColumns = 5
    /// The narrowest a step's column may be on the screen, so a phone gets one or two.
    static let minColumnWidth: CGFloat = 170

    /// Whether the card has a slim top bar for the dish and what's listed with it, so the steps
    /// get the whole screen: a phone on its side, where the height is short (build 142).
    static func slimTopBar(isPhone: Bool, width: CGFloat, height: CGFloat) -> Bool {
        isPhone && width > height
    }

    /// The narrowest a step's column may be on a phone on its side, at the default text size.
    static let phoneLandscapeMinColumnWidth: CGFloat = 190

    /// How many columns of steps a phone on its side shows, `width` points wide on the screen:
    /// 3 or 4 (fewer only for a recipe with fewer steps). Four where they fit at the text size
    /// picked (`factor`) and leave fewer rows, since the height is what's short; the rows being
    /// equal, the one with fewer empty boxes in the last row.
    static func phoneLandscapeColumns(steps: Int, width: CGFloat, factor: CGFloat = 1) -> Int {
        guard steps > 1 else { return 1 }
        guard steps > 3 else { return steps }
        let fit = Int(width / (phoneLandscapeMinColumnWidth * max(factor, 0.1)))
        guard fit >= 4 else { return 3 }
        func rows(_ columns: Int) -> Int { (steps + columns - 1) / columns }
        func empty(_ columns: Int) -> Int { rows(columns) * columns - steps }
        if rows(4) != rows(3) { return rows(4) < rows(3) ? 4 : 3 }
        return empty(4) < empty(3) ? 4 : 3
    }

    /// Whether the ingredients sit beside the steps (a wide screen) or above them.
    static func ingredientsBeside(width: CGFloat, height: CGFloat) -> Bool {
        width > height
    }

    /// The side column's share of the width: the whole list, or less when each step's box holds
    /// its own ingredients.
    static func sideShare(stepsHoldIngredients: Bool) -> CGFloat {
        stepsHoldIngredients ? sideShareByStep : ingredientsShare
    }

    /// The area on the screen the steps' columns are picked for: beside the side column on a wide
    /// screen, under the dish's name and what's listed with it otherwise.
    static func gridArea(screen: CGSize, stepsHoldIngredients: Bool) -> CGSize {
        if ingredientsBeside(width: screen.width, height: screen.height) {
            return CGSize(
                width: screen.width * (1 - sideShare(stepsHoldIngredients: stepsHoldIngredients)),
                height: screen.height)
        }
        // The one list stacks above the steps and takes much of the screen; a step's own
        // ingredients leave only the dish's name there.
        return CGSize(width: screen.width, height: screen.height * (stepsHoldIngredients ? 0.85 : 0.6))
    }

    /// How many columns of steps suit `steps` steps in an area `width` by `height` on the screen.
    /// Each step's box should be about as tall as it is wide (a little taller with a photo),
    /// with few empty boxes in the last row, and no column narrower than `minColumnWidth`.
    /// A step that lists its own ingredients is taller for its width, since its rows don't get
    /// shorter as the box gets wider: its boxes aim a little taller, so more columns and fewer
    /// rows of steps.
    static func columns(
        steps: Int, width: CGFloat, height: CGFloat, photos: Bool, ingredients: Bool = false
    ) -> Int {
        guard steps > 1, width > 0, height > 0 else { return 1 }
        let target: CGFloat = (photos ? 0.75 : 1.1) * (ingredients ? 0.8 : 1)
        var best = 1
        var bestScore = CGFloat.infinity
        let fit = max(1, Int(width / minColumnWidth))
        for columns in 1...min(steps, maxColumns, fit) {
            let rows = (steps + columns - 1) / columns
            let aspect = (width / CGFloat(columns)) / (height / CGFloat(rows))
            let empty = CGFloat(rows * columns - steps)
            let score = abs(log(aspect / target)) + 0.8 * empty / CGFloat(columns)
            if score < bestScore - 0.0001 {
                best = columns
                bestScore = score
            }
        }
        return best
    }

    /// One measurement of the card: laid out `1 / scale` times the screen's width, it was
    /// `contentHeight` of its own points tall.
    struct Measure: Equatable {
        var scale: CGFloat
        var contentHeight: CGFloat
        var shown: CGFloat { scale * contentHeight }
    }

    /// Room kept under the card's last line, so it never sits on the screen's edge.
    static let bottomMargin: CGFloat = 12

    /// How tall the card should show on a screen `available` points tall: `bottomMargin` under
    /// it. A text size other than the
    /// default runs past it or leaves room under it (`factor` squared, since the card's area
    /// goes with the square of its scale).
    static func target(available: CGFloat, factor: CGFloat = 1) -> CGFloat {
        available * factor * factor - bottomMargin
    }

    /// The next guess at the card's scale, from this measurement and the one before. With two,
    /// a straight line through them (how tall it showed against its scale) says where it just
    /// fits; with one, the square root of the gap, since text keeps about the same area as it
    /// rewraps. Each step moves at most 40%, and never past `minScale` or `maxScale`, each times `factor`.
    static func nextScale(
        _ now: Measure, previous: Measure? = nil, available: CGFloat, factor: CGFloat = 1
    ) -> CGFloat {
        guard now.scale > 0, now.contentHeight > 0, available > 0 else { return now.scale }
        let target = target(available: available, factor: factor)
        var next = (now.scale * target / now.contentHeight).squareRoot()
        if let previous, abs(previous.scale - now.scale) > 0.0005, abs(previous.shown - now.shown) > 0.01 {
            let slope = (now.shown - previous.shown) / (now.scale - previous.scale)
            if slope > 0 { next = now.scale + (target - now.shown) / slope }
        }
        next = min(max(next, now.scale * 0.6), now.scale * 1.4)
        return min(max(next, minScale * factor), maxScale * factor)
    }

    /// Whether the card is done fitting: it shows within a few points under its target, or it's
    /// at its smallest and still too tall (it scrolls), or at its largest and still short.
    static func isSettled(_ now: Measure, available: CGFloat, factor: CGFloat = 1) -> Bool {
        let target = target(available: available, factor: factor)
        if now.shown <= target + 0.5 && now.shown >= target - 6 { return true }
        // At a bound, not past it: a card at Default's scale is past Smaller's largest or
        // Larger's smallest, and counting that as settled kept every size the same (build 140).
        if abs(now.scale - minScale * factor) < 0.0001 && now.shown > target { return true }
        if abs(now.scale - maxScale * factor) < 0.0001 && now.shown < target { return true }
        return false
    }
}
