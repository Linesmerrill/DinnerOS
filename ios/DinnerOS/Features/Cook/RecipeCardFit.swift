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

    /// The biggest the steps' text gets, against its normal size. The card shrinks it from here
    /// until every step fits its box (issue 33), but never below `RecipeCardFit.floor`.
    var factor: CGFloat {
        switch self {
        case .smaller: 0.85
        case .standard: 1
        case .larger: 1.35
        case .largest: 1.8
        }
    }
}

/// Where the recipe card was left, for as long as the app is open: which side shows, how far each
/// side and each step's box is scrolled. It keeps its place when another step is picked, the timers
/// open, the cook switches to Step by Step and back, or leaves the cooking screen and returns. A
/// new launch starts on the front, at the top.
@MainActor @Observable
final class CardScrollMemory {
    static let shared = CardScrollMemory()

    /// The recipes whose card is turned to its back, the ingredients.
    private var turned: Set<String> = []
    // Not observed: a place is only read when a side is drawn anew, and saving one as the cook
    // scrolls mustn't redraw the card.
    @ObservationIgnored private var offsets: [String: CGFloat] = [:]
    @ObservationIgnored private var pages: [String: CGFloat] = [:]

    private func key(_ recipe: String, _ step: Int) -> String { "\(recipe)|\(step)" }

    func showsBack(recipe: String) -> Bool { turned.contains(recipe) }

    func flip(recipe: String) {
        if turned.remove(recipe) == nil { turned.insert(recipe) }
    }

    func offset(recipe: String, step: Int) -> CGFloat { offsets[key(recipe, step)] ?? 0 }

    func set(_ offset: CGFloat, recipe: String, step: Int) {
        offsets[key(recipe, step)] = max(0, offset)
    }

    /// How far down a side of the card was, at a zoom of 1.
    func pageOffset(_ page: String) -> CGFloat { pages[page] ?? 0 }

    func setPage(_ offset: CGFloat, _ page: String) { pages[page] = max(0, offset) }
}

/// The math that lays out the recipe card for a screen.
nonisolated enum RecipeCardFit {
    /// Whether the card has a slim top bar for the dish, so the steps get the height: a phone on
    /// its side (build 142).
    static func slimTopBar(isPhone: Bool, width: CGFloat, height: CGFloat) -> Bool {
        isPhone && width > height
    }

    /// Whether every step shows at once in a fixed grid that fills the screen: anything on its
    /// side, and an upright screen wide enough for two columns. An upright phone gets one column
    /// of steps at their own heights that scrolls.
    static func gridFillsScreen(width: CGFloat, height: CGFloat) -> Bool {
        width > height || width >= 600
    }

    // MARK: The front (issue 33)

    /// The side panel's share of the width, as on a printed card.
    static let panelShare: CGFloat = 0.22

    /// How many columns the steps get, by how many there are: 4 steps are 2 by 2 and 6 are 3 by 2
    /// on a screen on its side. Upright they're two across, so 6 are 2 by 3.
    static func columns(steps: Int, wide: Bool) -> Int {
        guard wide else { return steps <= 1 ? 1 : (steps <= 8 ? 2 : 3) }
        switch steps {
        case ...1: return 1
        case 2, 4: return 2
        case ...9: return 3
        default: return 4
        }
    }

    /// How the front is laid out on a screen on its side (issue 33, the printed card). With 5, 7 or
    /// 8 steps the side panel is one box of the grid, the first, the same size as a step's, and
    /// the steps follow in reading order: 7 steps are 4 by 2. With 8 it is that (5 by 2) or the
    /// panel down the whole side with 4 by 2 beside it, whichever gives bigger boxes. Anything
    /// else keeps the panel down the side.
    struct Plan: Equatable {
        var panelInGrid: Bool
        var columns: Int
    }

    static func plan(steps: Int, wide: Bool, hasPanel: Bool, area: CGSize, panelWidth: CGFloat, gap: CGFloat) -> Plan {
        let alone = Plan(panelInGrid: false, columns: columns(steps: steps, wide: wide))
        guard wide, hasPanel else { return alone }
        switch steps {
        case 5, 7:
            return Plan(panelInGrid: true, columns: (steps + 2) / 2)
        case 8:
            let inGrid = (area.width - gap * 4) / 5
            let beside = (area.width - panelWidth - gap - gap * 3) / 4
            return inGrid >= beside ? Plan(panelInGrid: true, columns: 5) : Plan(panelInGrid: false, columns: 4)
        default:
            return alone
        }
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

    /// The card's body text at a scale of 1.
    static let bodySize: CGFloat = 17

    /// The smallest scale the steps' text shrinks to: 13 points on an iPad, 11 on a phone, which is
    /// held closer.
    static func floor(isPhone: Bool) -> CGFloat { (isPhone ? 11 : 13) / bodySize }

    /// A step's photo's share of its box's height, over its title: what a printed card gives it, and
    /// then a little less when the steps don't fit at the smallest text. With four rows or more
    /// there's no room for photos. Bigger picks can go shorter than Default ever does, and Largest
    /// can do without photos.
    static func photoShares(rows: Int, size: RecipeCardTextSize = .standard) -> [CGFloat] {
        guard rows < 4 else { return [0] }
        return switch size {
        case .smaller, .standard: [0.42, 0.34, 0.26, 0.18]
        case .larger: [0.42, 0.34, 0.26, 0.18, 0.1]
        case .largest: [0.42, 0.34, 0.26, 0.18, 0.1, 0]
        }
    }

    /// How the steps fit their boxes: one text scale and one photo height for them all.
    struct Fit: Equatable {
        var scale: CGFloat
        var photoShare: CGFloat
        /// The steps that go without their photo: still too long at the smallest text and photo.
        var bare: Set<Int> = []
    }

    /// The photo a step gives up before it scrolls: Default's smallest, at every text size, so the
    /// same steps go without at each and a bigger pick is never smaller.
    static let smallestShare: CGFloat = 0.18

    /// The biggest text, up to `most`, at which every step fits its box; all of them get the same.
    /// `height` is how tall step `i`'s title and text are at a width, both at a scale of 1. Text
    /// shrinks before photos do, up to Default. For a bigger pick it's the other way around: the
    /// photos keep what they can while the text is the size picked, and otherwise give the words all
    /// their room, so a bigger pick is never smaller than Default. A step still too long at the
    /// smallest text and photo gives up its own photo, and scrolls in its box if that isn't enough.
    static func fit(
        cell: CGSize, photos: [Bool], shares: [CGFloat], most: CGFloat, floor: CGFloat,
        height: (_ step: Int, _ width: CGFloat) -> CGFloat
    ) -> Fit {
        let most = max(most, floor)
        func fits(_ i: Int, _ scale: CGFloat, _ share: CGFloat) -> Bool {
            height(i, cell.width / scale) * scale <= cell.height * (1 - share) - 1
        }
        let smallest = min(smallestShare, shares.first ?? 0)
        let bare = Set(photos.indices.filter { photos[$0] && !fits($0, floor, smallest) })
        func allFit(_ scale: CGFloat, _ share: CGFloat) -> Bool {
            photos.indices.allSatisfy { fits($0, scale, photos[$0] && !bare.contains($0) ? share : 0) }
        }
        func biggest(_ share: CGFloat) -> CGFloat {
            var low = floor, high = most
            for _ in 0..<7 {
                let middle = (low + high) / 2
                if allFit(middle, share) { low = middle } else { high = middle }
            }
            return low
        }
        let last = shares.last ?? 0
        if most > 1 || !bare.isEmpty {
            if let share = shares.first(where: { allFit(most, $0) }) {
                return Fit(scale: most, photoShare: share, bare: bare)
            }
            // Even without its photo a step scrolls: the text is the smallest, for them all.
            let scale = allFit(floor, last) ? biggest(last) : floor
            // The steps that fit keep as big a photo as that text leaves room for.
            let share = shares.first { share in
                photos.indices.allSatisfy { !photos[$0] || bare.contains($0) || fits($0, scale, share) }
            }
            return Fit(scale: scale, photoShare: share ?? last, bare: bare)
        }
        for share in shares where allFit(floor, share) {
            return Fit(scale: allFit(most, share) ? most : biggest(share), photoShare: share)
        }
        return Fit(scale: floor, photoShare: last)
    }

    // MARK: The back

    /// How many columns the ingredients get at a text scale, each wide enough for an amount and a
    /// name.
    static func ingredientColumns(width: CGFloat, scale: CGFloat) -> Int {
        max(1, min(2, Int(width / (300 * max(scale, 0.5)))))
    }

    /// Splits a list into `columns` runs of about the same height, in order. `heights` are the
    /// items' heights in any unit.
    static func split(_ heights: [CGFloat], columns: Int) -> [Range<Int>] {
        guard columns > 1, heights.count > 1 else { return [0..<heights.count] }
        let total = heights.reduce(0, +)
        var out: [Range<Int>] = []
        var start = 0, sum: CGFloat = 0
        for (i, height) in heights.enumerated() {
            // An item goes where most of it lies.
            if out.count < columns - 1, i > start, sum + height / 2 > total * CGFloat(out.count + 1) / CGFloat(columns)
            {
                out.append(start..<i)
                start = i
            }
            sum += height
        }
        return out + [start..<heights.count]
    }
}
