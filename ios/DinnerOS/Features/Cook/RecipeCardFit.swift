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
    case smaller, standard, larger, largest
    var id: String { rawValue }

    static let storageKey = "cook.cardTextSize"

    /// How much bigger or smaller the card's text is than its normal size. The text is always
    /// this size, never shrunk to fit: a step too long for its box scrolls inside it instead
    /// (issue 25). Largest reads comfortably from a counter-mounted iPad.
    var factor: CGFloat {
        switch self {
        case .smaller: 0.85
        case .standard: 1
        case .larger: 1.35
        case .largest: 1.8
        }
    }
}

/// Where each step's box on the recipe card is scrolled to, for as long as the app is open: a
/// step's box keeps its place when another step is picked, the timers open, the cook switches to
/// Step by Step and back, or leaves the cooking screen and returns. A new launch starts at the top.
@MainActor
final class CardScrollMemory {
    static let shared = CardScrollMemory()

    private var offsets: [String: CGFloat] = [:]

    private func key(_ recipe: String, _ step: Int) -> String { "\(recipe)|\(step)" }

    func offset(recipe: String, step: Int) -> CGFloat { offsets[key(recipe, step)] ?? 0 }

    func set(_ offset: CGFloat, recipe: String, step: Int) {
        offsets[key(recipe, step)] = max(0, offset)
    }
}

/// The math that lays out the recipe card for a screen.
nonisolated enum RecipeCardFit {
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

    /// A step's box is never narrower than this on the screen at a text scale of 1, so a line
    /// holds roughly 45 to 70 characters. It grows with the text: bigger letters need wider boxes.
    static let boxMinWidth: CGFloat = 260

    /// How many columns of steps fit `gridWidth` (screen points) at `scale`, so the boxes stay wide
    /// enough to read. At most `most` (3 on its side, 2 upright), never more than there are steps,
    /// never none.
    static func adaptiveColumns(
        steps: Int, gridWidth: CGFloat, scale: CGFloat, spacing: CGFloat, most: Int
    ) -> Int {
        let wanted = boxMinWidth * max(scale, 0.5)
        let fit = Int(((gridWidth + spacing) / (wanted + spacing)).rounded(.down))
        return max(1, min(most, steps, fit))
    }

    /// The most columns for a screen: 3 on its side, 2 on an upright iPad, 1 on an upright phone.
    static func mostColumns(width: CGFloat, height: CGFloat) -> Int {
        width > height ? 3 : (width >= 600 ? 2 : 1)
    }

    /// Whether a step needs its own inner scroll: only when it's taller than the room on the screen.
    static func needsInnerScroll(contentHeight: CGFloat, room: CGFloat) -> Bool {
        room > 0 && contentHeight > room + 1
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
}
