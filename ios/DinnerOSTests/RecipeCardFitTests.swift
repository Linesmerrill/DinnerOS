import CoreGraphics
import Foundation
import Testing
import UIKit

@testable import DinnerOS

/// The recipe card (build 139): which view the cooking screen opens, how many columns of steps
/// suit a screen, and the scale that fits the whole card on it.
struct RecipeCardFitTests {
    // An 11-inch iPad's screen under the bar, on its side and upright, and an iPhone 17 Pro's.
    private let padLandscape = CGSize(width: 1210, height: 760)
    private let padPortrait = CGSize(width: 834, height: 1136)
    private let phone = CGSize(width: 402, height: 780)

    // MARK: Which view

    @Test func anIPadOnItsSideOpensTheRecipeCard() {
        #expect(CookStepsView.resolve(saved: "", isPad: true, size: padLandscape) == .card)
    }

    @Test func anUprightIPadOpensStepByStep() {
        #expect(CookStepsView.resolve(saved: "", isPad: true, size: padPortrait) == .steps)
    }

    @Test func aPhoneOpensStepByStepEvenOnItsSide() {
        #expect(CookStepsView.resolve(saved: "", isPad: false, size: phone) == .steps)
        #expect(CookStepsView.resolve(saved: "", isPad: false, size: CGSize(width: 874, height: 360)) == .steps)
    }

    @Test func aPickIsKeptOverTheDevicesDefault() {
        #expect(CookStepsView.resolve(saved: "steps", isPad: true, size: padLandscape) == .steps)
        #expect(CookStepsView.resolve(saved: "card", isPad: false, size: phone) == .card)
        #expect(CookStepsView.resolve(saved: "card", isPad: true, size: padPortrait) == .card)
    }

    @Test func anUnknownSavedValueFallsBackToTheDefault() {
        #expect(CookStepsView.resolve(saved: "grid", isPad: true, size: padLandscape) == .card)
        #expect(CookStepsView.resolve(saved: "grid", isPad: false, size: phone) == .steps)
    }

    @Test func theUITestsPickTheViewAsTheAppStarts() {
        #expect(CookStepsView.launchOverride(environment: [:]) == nil)
        #expect(CookStepsView.launchOverride(environment: ["QA_MARKERS": "1"]) == "steps")
        #expect(CookStepsView.launchOverride(environment: ["QA_MARKERS": "1", "QA_COOK_VIEW": "reset"]) == "")
        #expect(CookStepsView.launchOverride(environment: ["QA_MARKERS": "1", "QA_COOK_VIEW": "keep"]) == nil)
        #expect(CookStepsView.launchOverride(environment: ["QA_COOK_VIEW": "card"]) == "card")
    }

    @Test func theIngredientsSitBesideTheStepsOnAWideScreenOnly() {
        #expect(RecipeCardFit.ingredientsBeside(width: padLandscape.width, height: padLandscape.height))
        #expect(!RecipeCardFit.ingredientsBeside(width: padPortrait.width, height: padPortrait.height))
        #expect(!RecipeCardFit.ingredientsBeside(width: phone.width, height: phone.height))
    }

    // MARK: Scale

    /// A card whose words rewrap as it's laid out wider, keeping their area, plus photos whose
    /// height on the screen doesn't change with the scale: how tall it is, in its own points, when
    /// laid out `1 / scale` times the screen's width.
    private func cardHeight(scale: CGFloat, words: CGFloat, photos: CGFloat, width: CGFloat) -> CGFloat {
        words * scale / width + photos / scale
    }

    private func settle(words: CGFloat, photos: CGFloat, fixed: CGFloat = 0, screen: CGSize, factor: CGFloat = 1)
        -> (scale: CGFloat, passes: Int)
    {
        var scale: CGFloat = 0.8
        var previous: RecipeCardFit.Measure?
        for pass in 0..<16 {
            let height = cardHeight(scale: scale, words: words, photos: photos, width: screen.width) + fixed
            let now = RecipeCardFit.Measure(scale: scale, contentHeight: height)
            if RecipeCardFit.isSettled(now, available: screen.height, factor: factor) { return (scale, pass) }
            let next = RecipeCardFit.nextScale(now, previous: previous, available: screen.height, factor: factor)
            previous = now
            scale = next
        }
        return (scale, 16)
    }

    @Test func aLongCardSettlesWhereItJustFits() {
        let (scale, passes) = settle(words: 900_000, photos: 260, screen: padLandscape)
        let shown = cardHeight(scale: scale, words: 900_000, photos: 260, width: padLandscape.width) * scale
        #expect(scale < 1)
        #expect(passes < 8)
        // Whole, with its margin under the last line, and not far short of the screen.
        #expect(shown <= padLandscape.height - RecipeCardFit.bottomMargin + 0.5, "\(shown)")
        #expect(shown >= padLandscape.height - RecipeCardFit.bottomMargin - 6, "\(shown)")
    }

    /// The iPad's first card (build 139): an ingredient list whose height doesn't change with the
    /// width, beside photos that take the same room on the screen at any scale. The square-root
    /// guess alone stopped 4 points past the screen's bottom after 12 tries.
    @Test func aCardWithAFixedHeightListSettlesUnderTheScreensEdge() {
        // The list: 1,100 of the card's points tall at any width.
        let fixed: CGFloat = 1_100
        let (scale, passes) = settle(words: 0, photos: 0, fixed: fixed, screen: padLandscape)
        let shown = fixed * scale
        #expect(passes < 8, "\(passes) passes")
        #expect(shown <= padLandscape.height - RecipeCardFit.bottomMargin + 0.5, "\(shown)")
        #expect(shown >= padLandscape.height - RecipeCardFit.bottomMargin - 6, "\(shown)")
    }

    @Test func aShortCardIsNeverBlownUp() {
        let (scale, _) = settle(words: 100_000, photos: 100, screen: padLandscape)
        #expect(scale == RecipeCardFit.maxScale)
    }

    @Test func aVeryLongCardStopsAtAReadableSizeAndScrolls() {
        let (scale, _) = settle(words: 20_000_000, photos: 400, screen: phone)
        #expect(scale == RecipeCardFit.minScale)
    }

    @Test func largerTextRunsPastTheScreenAndSmallerLeavesRoom() {
        let words: CGFloat = 900_000, photos: CGFloat = 260
        let standard = settle(words: words, photos: photos, screen: padLandscape).scale
        let larger = settle(
            words: words, photos: photos, screen: padLandscape, factor: RecipeCardTextSize.larger.factor
        ).scale
        let smaller = settle(
            words: words, photos: photos, screen: padLandscape, factor: RecipeCardTextSize.smaller.factor
        ).scale
        #expect(larger > standard)
        #expect(smaller < standard)
        let largerShown = cardHeight(scale: larger, words: words, photos: photos, width: padLandscape.width) * larger
        #expect(largerShown > padLandscape.height)
        let smallerShown = cardHeight(scale: smaller, words: words, photos: photos, width: padLandscape.width) * smaller
        #expect(smallerShown < padLandscape.height)
    }

    @Test func nothingMeasuredKeepsTheScale() {
        #expect(RecipeCardFit.nextScale(.init(scale: 0.7, contentHeight: 0), available: 700) == 0.7)
        #expect(RecipeCardFit.nextScale(.init(scale: 0.7, contentHeight: 500), available: 0) == 0.7)
    }

    @Test func aGuessNeverMovesMoreThan40Percent() {
        let next = RecipeCardFit.nextScale(.init(scale: 0.9, contentHeight: 20_000), available: 700)
        #expect(abs(next - 0.9 * 0.6) < 0.0001 || next == RecipeCardFit.minScale)
    }

    // MARK: Ingredients by step (build 140)

    @Test func stepsThatHoldTheirIngredientsGetMoreOfTheWidth() {
        #expect(RecipeCardFit.sideShare(stepsHoldIngredients: true) < RecipeCardFit.ingredientsShare)
        #expect(RecipeCardFit.sideShare(stepsHoldIngredients: false) == RecipeCardFit.ingredientsShare)
    }

    /// Chicken Penne al Limone listed by step: its six steps' words and photos, plus each step's
    /// ingredient rows, which keep their height in the card's points however wide it's laid out.
    @Test func aCardWithEachStepsIngredientsSettlesUnderTheScreensEdge() {
        let rows: CGFloat = 13 * 30 / 3  // 13 rows of about 30 points, in 2 rows of 3 steps' boxes
        let (scale, passes) = settle(words: 700_000, photos: 260, fixed: rows, screen: padLandscape)
        let shown =
            (cardHeight(scale: scale, words: 700_000, photos: 260, width: padLandscape.width) + rows) * scale
        #expect(scale > RecipeCardFit.minScale && scale < 1, "\(scale)")
        #expect(passes < 8, "\(passes) passes")
        #expect(shown <= padLandscape.height - RecipeCardFit.bottomMargin + 0.5, "\(shown)")
        #expect(shown >= padLandscape.height - RecipeCardFit.bottomMargin - 6, "\(shown)")
    }

    /// A card too tall for the screen at its smallest readable size (any recipe on a phone, a
    /// long one on an iPad) still gets smaller and larger text: the floor moves with the size
    /// picked (Merrill on a phone, build 140: Smaller and Larger changed nothing).
    @Test func textSizeStillChangesACardThatScrolls() {
        for screen in [phone, padLandscape] {
            let sizes = [RecipeCardTextSize.smaller, .standard, .larger].map {
                settle(words: 20_000_000, photos: 400, fixed: 3_000, screen: screen, factor: $0.factor).scale
            }
            #expect(sizes[0] < sizes[1] && sizes[1] < sizes[2], "\(screen): \(sizes)")
            #expect(abs(sizes[1] - RecipeCardFit.minScale) < 0.0001, "\(sizes)")
            #expect(abs(sizes[0] - RecipeCardFit.minScale * RecipeCardTextSize.smaller.factor) < 0.0001, "\(sizes)")
            #expect(abs(sizes[2] - RecipeCardFit.minScale * RecipeCardTextSize.larger.factor) < 0.0001, "\(sizes)")
        }
    }

    /// A card settled at one size moves when another is picked: a short card at its largest goes
    /// down for Smaller, and a long card at its smallest goes up for Larger (build 140 on a phone:
    /// both counted as settled and stayed put).
    @Test func aSettledCardMovesWhenTheSizeChanges() {
        let short = RecipeCardFit.Measure(scale: RecipeCardFit.maxScale, contentHeight: 300)
        #expect(RecipeCardFit.isSettled(short, available: 780))
        #expect(!RecipeCardFit.isSettled(short, available: 780, factor: RecipeCardTextSize.smaller.factor))
        #expect(
            RecipeCardFit.nextScale(short, available: 780, factor: RecipeCardTextSize.smaller.factor)
                < RecipeCardFit.maxScale)
        let long = RecipeCardFit.Measure(scale: RecipeCardFit.minScale, contentHeight: 9_000)
        #expect(RecipeCardFit.isSettled(long, available: 780))
        #expect(!RecipeCardFit.isSettled(long, available: 780, factor: RecipeCardTextSize.larger.factor))
        #expect(
            RecipeCardFit.nextScale(long, available: 780, factor: RecipeCardTextSize.larger.factor)
                > RecipeCardFit.minScale)
    }

    @Test func aLongGroupedRecipeStopsAtAReadableSizeAndScrolls() {
        // Twenty steps' worth of rows: too tall at the smallest readable size, so it scrolls.
        let rows: CGFloat = 2_400
        let (scale, _) = settle(words: 900_000, photos: 260, fixed: rows, screen: padLandscape)
        #expect(scale == RecipeCardFit.minScale)
        let shown = (cardHeight(scale: scale, words: 900_000, photos: 260, width: padLandscape.width) + rows) * scale
        #expect(shown > padLandscape.height)
    }

    @Test func theBottomMarginStaysWithIngredientsInTheSteps() {
        // Whole above the margin, unless it's at the smallest readable size, where it scrolls.
        let rows: CGFloat = 400
        for factor in [RecipeCardTextSize.smaller.factor, 1] {
            let (scale, _) = settle(words: 700_000, photos: 260, fixed: rows, screen: padLandscape, factor: factor)
            let shown =
                (cardHeight(scale: scale, words: 700_000, photos: 260, width: padLandscape.width) + rows) * scale
            let target = RecipeCardFit.target(available: padLandscape.height, factor: factor)
            #expect(
                shown <= target + 0.5 || abs(scale - RecipeCardFit.minScale * factor) < 0.0001,
                "\(factor): \(shown) at \(scale)")
        }
        let (standard, _) = settle(words: 700_000, photos: 260, fixed: rows, screen: padLandscape)
        #expect(standard > RecipeCardFit.minScale)
    }

    // MARK: A phone on its side (build 142)

    @Test func onlyAPhoneOnItsSideGetsTheSlimTopBar() {
        #expect(RecipeCardFit.slimTopBar(isPhone: true, width: 832, height: 330))
        #expect(!RecipeCardFit.slimTopBar(isPhone: true, width: phone.width, height: phone.height))
        #expect(!RecipeCardFit.slimTopBar(isPhone: false, width: padLandscape.width, height: padLandscape.height))
        #expect(!RecipeCardFit.slimTopBar(isPhone: false, width: padPortrait.width, height: padPortrait.height))
    }

    @Test func onlyTheCardLetsAPhoneTurn() {
        #expect(PhoneOrientation.mask(allowsLandscape: false) == .portrait)
        #expect(PhoneOrientation.mask(allowsLandscape: true).contains(.landscapeLeft))
        #expect(PhoneOrientation.mask(allowsLandscape: true).contains(.landscapeRight))
        #expect(!PhoneOrientation.mask(allowsLandscape: true).contains(.portraitUpsideDown))
    }

    @Test func theCardTurnsAPhoneThatsAlreadyOnItsSide() {
        #expect(PhoneOrientation.turn(allows: true, device: .landscapeLeft) == .landscapeRight)
        #expect(PhoneOrientation.turn(allows: true, device: .landscapeRight) == .landscapeLeft)
        #expect(PhoneOrientation.turn(allows: true, device: .portrait) == nil)
        #expect(PhoneOrientation.turn(allows: true, device: .faceUp) == nil)
        // Leaving the card stands it upright, however it's held.
        #expect(PhoneOrientation.turn(allows: false, device: .landscapeLeft) == .portrait)
        #expect(PhoneOrientation.turn(allows: false, device: .portrait) == .portrait)
    }

    @MainActor @Test func anIPadTurnsEveryWay() {
        #expect(PhoneOrientation.supported(isPad: true) == .all)
    }

    // MARK: The fixed grid (build 143)

    // A phone on its side, under the slim top bar: an iPhone 17 Pro Max, and an iPhone SE.
    private let phoneLandscape = CGSize(width: 832, height: 330)
    private let seLandscape = CGSize(width: 667, height: 340)
    // A 13-inch iPad on its side.
    private let bigPadLandscape = CGSize(width: 1376, height: 960)

    @Test func anythingOnItsSideHasThreeColumns() {
        for screen in [padLandscape, bigPadLandscape, phoneLandscape, seLandscape] {
            for steps in 3...12 {
                #expect(
                    RecipeCardFit.gridColumns(steps: steps, width: screen.width, height: screen.height) == 3,
                    "\(screen), \(steps) steps")
            }
        }
    }

    @Test func anUprightIPadHasTwoColumnsAndAnUprightPhoneOne() {
        for steps in 2...12 {
            #expect(RecipeCardFit.gridColumns(steps: steps, width: padPortrait.width, height: padPortrait.height) == 2)
            #expect(RecipeCardFit.gridColumns(steps: steps, width: phone.width, height: phone.height) == 1)
        }
    }

    @Test func aShortRecipeHasAColumnPerStepAndNeverNone() {
        #expect(RecipeCardFit.gridColumns(steps: 2, width: padLandscape.width, height: padLandscape.height) == 2)
        #expect(RecipeCardFit.gridColumns(steps: 1, width: padLandscape.width, height: padLandscape.height) == 1)
        #expect(RecipeCardFit.gridColumns(steps: 0, width: padLandscape.width, height: padLandscape.height) == 1)
        #expect(RecipeCardFit.gridColumns(steps: 6, width: 0, height: 0) == 1)
    }

    @Test func theRowsHoldEveryStep() {
        #expect(RecipeCardFit.gridRows(steps: 6, columns: 3) == 2)
        #expect(RecipeCardFit.gridRows(steps: 7, columns: 3) == 3)
        #expect(RecipeCardFit.gridRows(steps: 9, columns: 3) == 3)
        #expect(RecipeCardFit.gridRows(steps: 5, columns: 2) == 3)
        #expect(RecipeCardFit.gridRows(steps: 4, columns: 1) == 4)
        #expect(RecipeCardFit.gridRows(steps: 0, columns: 3) == 1)
        #expect(RecipeCardFit.gridRows(steps: 3, columns: 0) == 3)
    }

    @Test func onlyAnUprightPhoneScrolls() {
        #expect(RecipeCardFit.gridFillsScreen(width: padLandscape.width, height: padLandscape.height))
        #expect(RecipeCardFit.gridFillsScreen(width: padPortrait.width, height: padPortrait.height))
        #expect(RecipeCardFit.gridFillsScreen(width: phoneLandscape.width, height: phoneLandscape.height))
        #expect(!RecipeCardFit.gridFillsScreen(width: phone.width, height: phone.height))
    }

    @Test func everyBoxIsTheSameSizeAndTheGridFillsItsArea() {
        let area = CGSize(width: 900, height: 700)
        for (columns, rows) in [(3, 2), (3, 3), (2, 4), (1, 6)] {
            let cell = RecipeCardFit.cellSize(area: area, columns: columns, rows: rows, spacing: 12)
            let width = cell.width * CGFloat(columns) + 12 * CGFloat(columns - 1)
            let height = cell.height * CGFloat(rows) + 12 * CGFloat(rows - 1)
            #expect(abs(width - area.width) < 0.001, "\(columns)×\(rows): \(width)")
            #expect(abs(height - area.height) < 0.001, "\(columns)×\(rows): \(height)")
        }
        let six = RecipeCardFit.cellSize(area: area, columns: 3, rows: 2, spacing: 12)
        #expect(abs(six.width - 292) < 0.001 && abs(six.height - 344) < 0.001)
        // Never no size.
        let none = RecipeCardFit.cellSize(area: .zero, columns: 3, rows: 2, spacing: 12)
        #expect(none.width >= 1 && none.height >= 1)
    }

    @Test func aStepThatSaysEveryAmountListsNamesOnly() {
        let text = "Add 1 ½ cups penne and 2 Tbsp olive oil to the pot."
        #expect(RecipeCardFit.textGivesEveryAmount(text, amounts: ["1 ½ cups", "2 Tbsp"]))
        // An amount written with a no-break space, and one with no amount at all.
        #expect(RecipeCardFit.textGivesEveryAmount(text, amounts: ["1\u{00A0}½ cups", nil, ""]))
        #expect(RecipeCardFit.textGivesEveryAmount(text, amounts: []))
        // One amount the text doesn't give keeps the amounts in the list.
        #expect(!RecipeCardFit.textGivesEveryAmount(text, amounts: ["1 ½ cups", "1 tsp"]))
        #expect(!RecipeCardFit.textGivesEveryAmount("Add the penne.", amounts: ["8 oz"]))
    }

    /// A box on the screen `width` by `cell` points: its step's text rewraps as the box's width in
    /// the card's points changes with the scale (`words` is its area), under a number `header`
    /// points tall, with `rows` points of ingredients that keep their height at any width.
    private struct Box {
        var words: CGFloat
        var header: CGFloat = 28
        var rows: CGFloat
        var width: CGFloat = 300
        var cell: CGFloat = 340

        func text(_ scale: CGFloat) -> CGFloat { 24 + max(header, words * scale / width) }

        func measure(_ scale: CGFloat) -> RecipeCardFit.GridMeasure {
            let own = text(scale)
            return .init(
                scale: scale, text: own + 8 + min(rows, RecipeCardFit.listReserve), whole: own + 8 + rows)
        }
    }

    private func settle(
        _ box: Box, factor: CGFloat = 1, range: (least: CGFloat, most: CGFloat) = (0, .infinity),
        from start: CGFloat = 0.8
    ) -> (scale: CGFloat, passes: Int) {
        var scale = start
        var previous: RecipeCardFit.GridMeasure?
        for pass in 0..<16 {
            let now = box.measure(scale)
            if RecipeCardFit.isGridSettled(
                now, cell: box.cell, factor: factor, least: range.least, most: range.most)
            {
                return (scale, pass)
            }
            let next = RecipeCardFit.nextGridScale(
                now, previous: previous, cell: box.cell, factor: factor, least: range.least, most: range.most)
            previous = now
            scale = next
        }
        return (scale, 16)
    }

    @Test func theTallestBoxSettlesWhereItJustFits() {
        let box = Box(words: 60_000, rows: 160)
        let (scale, passes) = settle(box)
        let shown = box.measure(scale).whole * scale
        let target = RecipeCardFit.target(available: box.cell)
        #expect(passes < 10, "\(passes) passes")
        #expect(shown <= target + 0.5 && shown >= target - RecipeCardFit.gridBand, "\(shown) for \(target) at \(scale)")
    }

    @Test func theGridSettlesAtTheSameSizeFromAnyStart() {
        let box = Box(words: 60_000, rows: 160)
        let factor = RecipeCardTextSize.larger.factor
        var ends: [CGFloat] = []
        for start in [CGFloat(0.5), 0.8, 1.1] {
            var scale = start
            var previous: RecipeCardFit.GridMeasure?
            for _ in 0..<16 {
                let now = box.measure(scale)
                if RecipeCardFit.isGridSettled(now, cell: box.cell, factor: factor) { break }
                let next = RecipeCardFit.nextGridScale(now, previous: previous, cell: box.cell, factor: factor)
                previous = now
                scale = next
            }
            ends.append(scale)
        }
        #expect((ends.max() ?? 0) / (ends.min() ?? 1) < 1.01, "\(ends)")
    }

    @Test func aStepsTextIsNeverCut() {
        for words in [CGFloat(20_000), 60_000, 120_000, 200_000] {
            for rows in [CGFloat(0), 60, 200, 600] {
                for size in RecipeCardTextSize.allCases {
                    for cell in [CGFloat(140), 340, 460] {
                        let box = Box(words: words, rows: rows, cell: cell)
                        let (scale, _) = settle(box, factor: size.factor)
                        let text = box.measure(scale).text * scale
                        let fits = text <= RecipeCardFit.target(available: cell) + 0.5
                        let atFloor = scale <= RecipeCardFit.minScale + 0.0001
                        #expect(fits || atFloor, "\(words), \(rows) rows, \(size), \(cell): \(text) at \(scale)")
                    }
                }
            }
        }
    }

    @Test func theTextSizeChangesTheGrid() {
        // Ingredients long enough that Larger runs them past the box, where they scroll.
        let box = Box(words: 60_000, rows: 160)
        let sizes = RecipeCardTextSize.allCases.map { settle(box, factor: $0.factor).scale }
        #expect(sizes[0] < sizes[1] && sizes[1] < sizes[2], "\(sizes)")
        #expect(sizes[2] / sizes[0] > 1.15, "\(sizes)")
        let larger = box.measure(sizes[2])
        #expect(larger.whole * sizes[2] > box.cell, "Larger's ingredients run past the box")
        #expect(larger.text * sizes[2] <= RecipeCardFit.target(available: box.cell) + 0.5)
    }

    @Test func aLongStepsTextSetsTheSize() {
        // Larger would have this box bigger, but its text then wouldn't fit: it stops where the
        // text just fits.
        let box = Box(words: 150_000, rows: 30)
        let (scale, _) = settle(box, factor: RecipeCardTextSize.larger.factor)
        let text = box.measure(scale).text * scale
        let target = RecipeCardFit.target(available: box.cell)
        #expect(text <= target + 0.5 && text >= target - RecipeCardFit.gridBand, "\(text) for \(target) at \(scale)")
        #expect(scale < RecipeCardFit.maxScale * RecipeCardTextSize.larger.factor)
    }

    // MARK: Text sizes against Default (build 144)

    @Test func eachTextSizeIsAStepFromDefault() {
        let larger = RecipeCardFit.sizeRange(.larger, defaultScale: 0.6)
        #expect(abs(larger.least - 0.6 * RecipeCardFit.largerStep) < 0.0001 && larger.most == .infinity)
        let smaller = RecipeCardFit.sizeRange(.smaller, defaultScale: 0.6)
        #expect(smaller.least == 0 && abs(smaller.most - 0.6 * RecipeCardFit.smallerStep) < 0.0001)
        #expect(RecipeCardFit.sizeRange(.standard, defaultScale: 0.6) == (0, .infinity))
        // Before Default has fitted, nothing holds a size back.
        #expect(RecipeCardFit.sizeRange(.larger, defaultScale: nil) == (0, .infinity))
        // Default and Larger never go under the smallest readable size; Smaller may, to stay a
        // step under a Default already there (a long step on a phone on its side).
        #expect(RecipeCardFit.sizeRange(.standard, defaultScale: 0.4, floor: 0.4) == (0.4, .infinity))
        #expect(RecipeCardFit.sizeRange(.larger, defaultScale: nil, floor: 0.4) == (0.4, .infinity))
        #expect(abs(RecipeCardFit.sizeRange(.smaller, defaultScale: 0.4, floor: 0.4).most - 0.352) < 0.0001)
        #expect(RecipeCardFit.textLow(floor: 0.4, least: 0, most: 0.352) == 0.352)
        #expect(RecipeCardFit.textLow(floor: 0.55, least: 0.62, most: .infinity) == 0.62)
        #expect(RecipeCardFit.textLow(floor: 0.55, least: 0, most: .infinity) == 0.55)
        // Never past the largest Larger can be.
        #expect(RecipeCardFit.sizeRange(.larger, defaultScale: 1.15).least <= RecipeCardFit.maxScale * 1.2)
        #expect(RecipeCardFit.largerStep >= 1.1 && RecipeCardFit.smallerStep <= 0.9)
    }

    @Test func aLongRecipesTextStillChangesSize() {
        // Merrill, build 143: the longest step's text set one size for all three, and only the
        // checkmark moved. Larger now takes the steps' photos' room, and Smaller is a step down.
        let box = Box(words: 150_000, rows: 30)
        let standard = settle(box).scale
        #expect(RecipeCardFit.textOverflows(box.measure(standard), cell: box.cell) == false)
        let roomy = Box(words: 150_000, rows: 30, width: 300 / (1 - RecipeCardFit.photoShare))
        let larger = settle(
            roomy, factor: RecipeCardTextSize.larger.factor,
            range: RecipeCardFit.sizeRange(.larger, defaultScale: standard)
        ).scale
        let smaller = settle(
            box, factor: RecipeCardTextSize.smaller.factor,
            range: RecipeCardFit.sizeRange(.smaller, defaultScale: standard)
        ).scale
        #expect(larger >= standard * 1.1, "\(standard) to \(larger)")
        #expect(smaller <= standard * 0.9, "\(standard) to \(smaller)")
        // And Larger's text still fits its box whole.
        #expect(!RecipeCardFit.textOverflows(roomy.measure(larger), cell: roomy.cell), "\(larger)")
    }

    @Test func largerWithNoRoomLeftMakesTheBoxesTaller() {
        // With the photos already out of the way, Larger stays a step up and the boxes grow to
        // hold its text, rather than going back to Default's size.
        let box = Box(words: 150_000, rows: 30)
        let standard = settle(box).scale
        let range = RecipeCardFit.sizeRange(.larger, defaultScale: standard)
        let larger = settle(box, factor: RecipeCardTextSize.larger.factor, range: range).scale
        #expect(abs(larger - range.least) < 0.0001, "\(larger) for \(range.least)")
        let measure = box.measure(larger)
        #expect(RecipeCardFit.textOverflows(measure, cell: box.cell))
        #expect(RecipeCardFit.cellHeight(fitted: box.cell / larger, tallestText: measure.text) == measure.text)
    }

    @Test func aSizeIsNeverSettledOutsideItsRange() {
        let box = Box(words: 150_000, rows: 30)
        let standard = settle(box).scale
        // Just picked: Larger at Default's scale isn't done.
        let range = RecipeCardFit.sizeRange(.larger, defaultScale: standard)
        #expect(
            !RecipeCardFit.isGridSettled(
                box.measure(standard), cell: box.cell, factor: 1.2, least: range.least, most: range.most))
        let next = RecipeCardFit.nextGridScale(
            box.measure(standard), cell: box.cell, factor: 1.2, least: range.least, most: range.most)
        #expect(next >= range.least - 0.0001)
        let down = RecipeCardFit.sizeRange(.smaller, defaultScale: standard)
        #expect(
            !RecipeCardFit.isGridSettled(
                box.measure(standard), cell: box.cell, factor: 0.85, least: down.least, most: down.most))
    }

    @Test func aStepTooLongForTheSmallestTextMakesEveryBoxTaller() {
        let box = Box(words: 2_000_000, rows: 100, cell: 150)
        let (scale, _) = settle(box)
        #expect(abs(scale - RecipeCardFit.minScale) < 0.0001, "\(scale)")
        let fitted = box.cell / scale
        let tallest = box.measure(scale).text
        #expect(RecipeCardFit.cellHeight(fitted: fitted, tallestText: tallest) == tallest)
        #expect(RecipeCardFit.cellHeight(fitted: 500, tallestText: 300) == 500)
    }

    @Test func aShortStepIsNeverBlownUpPastItsSize() {
        let box = Box(words: 5_000, rows: 0)
        for size in RecipeCardTextSize.allCases {
            let (scale, _) = settle(box, factor: size.factor)
            #expect(abs(scale - RecipeCardFit.maxScale * size.factor) < 0.0001, "\(size): \(scale)")
        }
    }

    @Test func aPhoneOnItsSideFitsALongStepWithSmallerText() {
        // A box on a phone on its side: short, with a step that lists what it adds line by line.
        let box = Box(words: 120_000, rows: 80, width: 245, cell: 160)
        let floor = RecipeCardFit.textFloor(slim: true)
        #expect(floor < RecipeCardFit.minScale)
        #expect(RecipeCardFit.textFloor(slim: false) == RecipeCardFit.minScale)
        var scale: CGFloat = 0.8
        var previous: RecipeCardFit.GridMeasure?
        for _ in 0..<16 {
            let now = box.measure(scale)
            if RecipeCardFit.isGridSettled(now, cell: box.cell, floor: floor) { break }
            let next = RecipeCardFit.nextGridScale(now, previous: previous, cell: box.cell, floor: floor)
            previous = now
            scale = next
        }
        let text = box.measure(scale).text * scale
        #expect(scale < RecipeCardFit.minScale && scale >= floor, "\(scale)")
        #expect(text <= RecipeCardFit.target(available: box.cell) + 0.5, "\(text) at \(scale)")
    }
}
