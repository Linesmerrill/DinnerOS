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

    /// How much bigger or smaller than a card that just fits the screen. Larger lets a step's
    /// ingredients run past its box, so they scroll; smaller leaves room under them. A step's
    /// own text always fits its box.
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
    /// Under this the text is too small to read from the counter, so the boxes grow and the card
    /// scrolls instead.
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

    /// Whether the card has a slim top bar for the dish and what's listed with it, so the steps
    /// get the whole screen: a phone on its side, where the height is short (build 142).
    static func slimTopBar(isPhone: Bool, width: CGFloat, height: CGFloat) -> Bool {
        isPhone && width > height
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

    // MARK: The grid (build 143)

    /// A step's photo's share of its box's width, beside its text.
    static let photoShare: CGFloat = 0.3
    /// The least room a step's ingredients keep under its text, in the card's points: about one
    /// row, so there's always one to tick and the rest scroll.
    static let listReserve: CGFloat = 40

    /// Whether the steps are a fixed grid that fills the screen, like a sheet of paper: anything
    /// on its side, and an upright screen wide enough for two columns. An upright phone gets one
    /// column of steps at their own heights that scrolls.
    static func gridFillsScreen(width: CGFloat, height: CGFloat) -> Bool {
        width > height || width >= 600
    }

    /// How many columns of steps: 3 on its side (iPad or phone), 2 on an upright iPad, 1 on an
    /// upright phone. Never more than there are steps, and never none.
    static func gridColumns(steps: Int, width: CGFloat, height: CGFloat) -> Int {
        let most = width > height ? 3 : (width >= 600 ? 2 : 1)
        return max(1, min(most, steps))
    }

    /// Rows of steps, read across: enough for every step.
    static func gridRows(steps: Int, columns: Int) -> Int {
        let columns = max(1, columns)
        return max(1, (steps + columns - 1) / columns)
    }

    /// Every step's box is this size: the area split evenly into `columns` by `rows`, with
    /// `spacing` between boxes.
    static func cellSize(area: CGSize, columns: Int, rows: Int, spacing: CGFloat) -> CGSize {
        let columns = max(1, columns), rows = max(1, rows)
        return CGSize(
            width: max(1, (area.width - spacing * CGFloat(columns - 1)) / CGFloat(columns)),
            height: max(1, (area.height - spacing * CGFloat(rows - 1)) / CGFloat(rows)))
    }

    /// Whether a step's text already gives every amount its ingredients list, so the list can
    /// show their names only. An ingredient with no amount has nothing to repeat.
    static func textGivesEveryAmount(_ text: String, amounts: [String?]) -> Bool {
        let flat = { (s: String) in
            s.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
                .lowercased()
        }
        let said = flat(text)
        return amounts.allSatisfy { amount in
            guard let amount, !amount.trimmingCharacters(in: .whitespaces).isEmpty else { return true }
            return said.contains(flat(amount))
        }
    }

    /// One measurement of the grid at `scale`: the tallest step's own part (its number, text and
    /// photo, with room for a row of its ingredients), and the tallest step whole with all its
    /// ingredients, both in the card's points.
    struct GridMeasure: Equatable {
        var scale: CGFloat
        var text: CGFloat
        var whole: CGFloat
    }

    /// The next guess at the grid's scale, for boxes `cell` points tall on the screen. The whole
    /// box aims to fit as the card did (`nextScale`), with the text size picked; the step's text
    /// is a ceiling it never passes, so it's never cut. Larger text can leave a step's
    /// ingredients longer than its box, and they scroll. The guess stays within `least...most`,
    /// where a text size must be against Default's (`sizeRange`).
    static func nextGridScale(
        _ now: GridMeasure, previous: GridMeasure? = nil, cell: CGFloat, factor: CGFloat = 1,
        floor: CGFloat = minScale, least: CGFloat = 0, most: CGFloat = .infinity
    ) -> CGFloat {
        let whole = nextScale(
            Measure(scale: now.scale, contentHeight: now.whole),
            previous: previous.map { Measure(scale: $0.scale, contentHeight: $0.whole) }, available: cell,
            factor: factor)
        guard now.scale > 0, now.text > 0, cell > 0 else { return min(max(whole, least), most) }
        // Where the text just fits its box, at any text size: Larger may take a short step's
        // text past the default's largest.
        let text = nextScale(
            Measure(scale: now.scale, contentHeight: now.text),
            previous: previous.map { Measure(scale: $0.scale, contentHeight: $0.text) },
            target: target(available: cell), lower: textLow(floor: floor, least: least, most: most),
            upper: maxScale * max(factor, 1))
        return min(max(min(whole, text), least), most)
    }

    /// Whether the grid is done fitting: the text fits (or it's at the smallest readable size,
    /// where the boxes grow and the card scrolls), and either the whole box is settled as the card
    /// was, or the text is what holds it back, just fitting. At `least` or `most`, it's done when
    /// it would only go past them.
    static func isGridSettled(
        _ now: GridMeasure, cell: CGFloat, factor: CGFloat = 1, floor: CGFloat = minScale, least: CGFloat = 0,
        most: CGFloat = .infinity
    ) -> Bool {
        let textTarget = target(available: cell)
        let textShown = now.scale * now.text
        let textFits = textShown <= textTarget + 0.5
        let wholeFits = now.scale * now.whole <= target(available: cell, factor: factor) + 0.5
        let atFloor = now.scale <= textLow(floor: floor, least: least, most: most) + 0.0001
        // Outside its size's range, as when the size was just picked: never done.
        if now.scale < least - 0.0001 || now.scale > most + 0.0001 { return false }
        if now.scale <= least + 0.0001, !textFits || !wholeFits { return true }
        if now.scale >= most - 0.0001, textFits, wholeFits { return true }
        if !textFits { return atFloor }
        // A narrow band, so the card settles at the same size however it got there: Larger kept
        // after the app opened again came out a few points off (build 143's QA, 13-inch iPad).
        if isSettled(
            Measure(scale: now.scale, contentHeight: now.whole), available: cell, factor: factor, band: gridBand)
        {
            return true
        }
        return textShown >= textTarget - gridBand && now.scale * now.whole < target(available: cell, factor: factor)
    }

    /// The smallest the steps' text may go to fit: the floor, or less where the size must stay
    /// below it (Smaller, against a Default already at the floor), never under `least`.
    static func textLow(floor: CGFloat, least: CGFloat, most: CGFloat) -> CGFloat {
        max(min(floor, most), least)
    }

    /// How much bigger Larger's text is than Default's at least, and how much smaller Smaller's
    /// is (a tenth, and a little for the screen's rounding): a long recipe whose text set the size
    /// came out the same at every size, and only the checkmark moved (Merrill, build 143).
    static let largerStep: CGFloat = 1.12
    static let smallerStep: CGFloat = 0.88

    /// The scales a text size may take, given the scale Default fitted at on the same screen.
    /// Default and Larger never go under the smallest readable size (`floor`); Smaller may, to
    /// stay a step under a Default already there.
    static func sizeRange(
        _ size: RecipeCardTextSize, defaultScale: CGFloat?, floor: CGFloat = 0
    ) -> (least: CGFloat, most: CGFloat) {
        guard let defaultScale, defaultScale > 0 else { return (size == .smaller ? 0 : floor, .infinity) }
        switch size {
        case .standard: return (floor, .infinity)
        case .larger:
            return (
                max(floor, min(defaultScale * largerStep, maxScale * RecipeCardTextSize.larger.factor)), .infinity
            )
        case .smaller: return (0, defaultScale * smallerStep)
        }
    }

    /// Whether the tallest step's text, with a row of its ingredients, is taller than its box.
    static func textOverflows(_ now: GridMeasure, cell: CGFloat) -> Bool {
        now.scale * now.text > target(available: cell) + 0.5
    }

    /// The smallest a step's text may go to fit its box: lower on a phone on its side, whose
    /// boxes are short, so a long step still fits whole there and the card doesn't scroll.
    static let phoneSideMinScale: CGFloat = 0.4

    static func textFloor(slim: Bool) -> CGFloat {
        slim ? phoneSideMinScale : minScale
    }

    /// How far under its target the grid may settle, in points on the screen.
    static let gridBand: CGFloat = 2

    /// How tall every box is in the card's points: the screen's share, or taller when even the
    /// smallest readable text doesn't fit (the card scrolls then, but no step is cut).
    static func cellHeight(fitted: CGFloat, tallestText: CGFloat) -> CGFloat {
        max(fitted, tallestText)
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
        return nextScale(
            now, previous: previous, target: target(available: available, factor: factor),
            lower: minScale * factor, upper: maxScale * factor)
    }

    /// The guess itself: toward `target` on the screen, between `lower` and `upper`.
    private static func nextScale(
        _ now: Measure, previous: Measure?, target: CGFloat, lower: CGFloat, upper: CGFloat
    ) -> CGFloat {
        var next = (now.scale * target / now.contentHeight).squareRoot()
        if let previous, abs(previous.scale - now.scale) > 0.0005, abs(previous.shown - now.shown) > 0.01 {
            let slope = (now.shown - previous.shown) / (now.scale - previous.scale)
            if slope > 0 { next = now.scale + (target - now.shown) / slope }
        }
        next = min(max(next, now.scale * 0.6), now.scale * 1.4)
        return min(max(next, lower), upper)
    }

    /// Whether the card is done fitting: it shows within a few points under its target, or it's
    /// at its smallest and still too tall (it scrolls), or at its largest and still short.
    static func isSettled(_ now: Measure, available: CGFloat, factor: CGFloat = 1, band: CGFloat = 6) -> Bool {
        let target = target(available: available, factor: factor)
        if now.shown <= target + 0.5 && now.shown >= target - band { return true }
        // At a bound, not past it: a card at Default's scale is past Smaller's largest or
        // Larger's smallest, and counting that as settled kept every size the same (build 140).
        if abs(now.scale - minScale * factor) < 0.0001 && now.shown > target { return true }
        if abs(now.scale - maxScale * factor) < 0.0001 && now.shown < target { return true }
        return false
    }
}
