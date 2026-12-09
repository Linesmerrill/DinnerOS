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

    // MARK: Columns

    /// The steps' share of an iPad on its side, beside the ingredients.
    private var padGrid: CGSize {
        CGSize(width: padLandscape.width * (1 - RecipeCardFit.ingredientsShare), height: padLandscape.height)
    }

    @Test func sixStepsWithPhotosAreThreeAcrossAndTwoDown() {
        #expect(RecipeCardFit.columns(steps: 6, width: padGrid.width, height: padGrid.height, photos: true) == 3)
    }

    @Test func fourStepsAreTwoByTwo() {
        #expect(RecipeCardFit.columns(steps: 4, width: padGrid.width, height: padGrid.height, photos: true) == 2)
    }

    @Test func eightStepsAreFourAcross() {
        #expect(RecipeCardFit.columns(steps: 8, width: padGrid.width, height: padGrid.height, photos: true) == 4)
    }

    @Test func manyStepsNeverPassFiveColumns() {
        for steps in 9...20 {
            let columns = RecipeCardFit.columns(
                steps: steps, width: padGrid.width, height: padGrid.height, photos: true)
            #expect(columns >= 3 && columns <= RecipeCardFit.maxColumns, "\(steps) steps: \(columns) columns")
        }
    }

    @Test func oneOrNoStepIsOneColumn() {
        #expect(RecipeCardFit.columns(steps: 1, width: padGrid.width, height: padGrid.height, photos: true) == 1)
        #expect(RecipeCardFit.columns(steps: 0, width: padGrid.width, height: padGrid.height, photos: true) == 1)
    }

    @Test func aNarrowScreenHasFewerColumns() {
        let wide = RecipeCardFit.columns(steps: 6, width: padGrid.width, height: padGrid.height, photos: true)
        let narrow = RecipeCardFit.columns(steps: 6, width: phone.width, height: phone.height * 0.6, photos: true)
        #expect(narrow < wide)
        #expect(narrow <= 2)
    }

    @Test func stepsWithoutPhotosAreWider() {
        // Without photos a step is mostly words, which read better wide: fewer columns, never more.
        for steps in 2...10 {
            let photos = RecipeCardFit.columns(steps: steps, width: padGrid.width, height: padGrid.height, photos: true)
            let words = RecipeCardFit.columns(steps: steps, width: padGrid.width, height: padGrid.height, photos: false)
            #expect(words <= photos, "\(steps) steps")
        }
    }

    @Test func theLastRowIsNeverMostlyEmpty() {
        for steps in 2...12 {
            let columns = RecipeCardFit.columns(
                steps: steps, width: padGrid.width, height: padGrid.height, photos: true)
            let empty = (columns - steps % columns) % columns
            #expect(empty < columns - 1 || columns <= 2, "\(steps) steps in \(columns) columns")
        }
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

    /// The steps' share of an iPad on its side when each step lists its own ingredients.
    private var padGridByStep: CGSize {
        RecipeCardFit.gridArea(screen: padLandscape, stepsHoldIngredients: true)
    }

    @Test func stepsThatHoldTheirIngredientsGetMoreOfTheWidth() {
        #expect(RecipeCardFit.sideShare(stepsHoldIngredients: true) < RecipeCardFit.ingredientsShare)
        #expect(RecipeCardFit.sideShare(stepsHoldIngredients: false) == RecipeCardFit.ingredientsShare)
        #expect(padGridByStep.width > padGrid.width)
        #expect(padGridByStep.height == padLandscape.height)
        // Upright, the one list above the steps takes more of the height than the dish's name.
        let upright = RecipeCardFit.gridArea(screen: padPortrait, stepsHoldIngredients: true)
        let uprightList = RecipeCardFit.gridArea(screen: padPortrait, stepsHoldIngredients: false)
        #expect(upright.width == padPortrait.width && uprightList.width == padPortrait.width)
        #expect(upright.height > uprightList.height)
    }

    @Test func sixStepsWithTheirIngredientsAreStillThreeAcross() {
        let columns = RecipeCardFit.columns(
            steps: 6, width: padGridByStep.width, height: padGridByStep.height, photos: true, ingredients: true)
        #expect(columns == 3)
    }

    @Test func stepsWithTheirIngredientsNeverHaveFewerColumns() {
        // A step's rows don't shrink as its box widens, so its boxes aim taller: as many columns
        // or more, never fewer, and never past the most.
        for steps in 2...12 {
            for photos in [true, false] {
                let plain = RecipeCardFit.columns(
                    steps: steps, width: padGridByStep.width, height: padGridByStep.height, photos: photos)
                let held = RecipeCardFit.columns(
                    steps: steps, width: padGridByStep.width, height: padGridByStep.height, photos: photos,
                    ingredients: true)
                #expect(held >= plain && held <= RecipeCardFit.maxColumns, "\(steps) steps: \(held) vs \(plain)")
            }
        }
    }

    @Test func aPhoneStillGetsNoMoreThanTwoColumnsWithIngredients() {
        let area = RecipeCardFit.gridArea(screen: phone, stepsHoldIngredients: true)
        let columns = RecipeCardFit.columns(
            steps: 6, width: area.width, height: area.height, photos: true, ingredients: true)
        #expect(columns <= 2)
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

    @Test func aStepsPhotoSitsBesideItsListOnlyInAWideBox() {
        // An iPad on its side: three boxes across the steps' share of the screen.
        let pad = RecipeCardFit.gridArea(screen: padLandscape, stepsHoldIngredients: true).width / 3
        #expect(RecipeCardFit.photoBesideList(screenWidth: pad))
        // A phone: two boxes across.
        #expect(!RecipeCardFit.photoBesideList(screenWidth: phone.width / 2))
        #expect(!RecipeCardFit.photoBesideList(screenWidth: 0))
    }

    // MARK: A phone on its side (build 142)

    // The steps' area on a phone on its side, inside the safe area and under the slim top bar:
    // an iPhone 17 Pro Max (Dynamic Island on one side, the same inset kept on the other), a 17
    // Pro, a 16e, and an iPhone SE.
    private let phoneLandscapeWidths: [CGFloat] = [832, 750, 750, 667]

    @Test func aPhoneOnItsSideShowsThreeOrFourColumns() {
        for width in phoneLandscapeWidths {
            for size in RecipeCardTextSize.allCases {
                for steps in 4...8 {
                    let columns = RecipeCardFit.phoneLandscapeColumns(steps: steps, width: width, factor: size.factor)
                    #expect((3...4).contains(columns), "\(steps) steps, \(size), \(width) wide: \(columns)")
                }
            }
        }
    }

    @Test func aPhoneOnItsSideMatchesTheColumnsToTheSteps() {
        let width: CGFloat = 832
        // Four where that saves a row; three where the rows are the same and three leaves fewer
        // empty boxes.
        let expected = [4: 4, 5: 3, 6: 3, 7: 4, 8: 4]
        for (steps, columns) in expected {
            #expect(RecipeCardFit.phoneLandscapeColumns(steps: steps, width: width) == columns, "\(steps) steps")
        }
    }

    @Test func largerTextOnASidewaysPhoneKeepsThreeColumns() {
        for steps in 4...8 {
            #expect(RecipeCardFit.phoneLandscapeColumns(steps: steps, width: 832, factor: 1.2) == 3)
            // An iPhone SE has room for three at Default and Larger.
            for size in [RecipeCardTextSize.standard, .larger] {
                #expect(RecipeCardFit.phoneLandscapeColumns(steps: steps, width: 667, factor: size.factor) == 3)
            }
        }
        // Smaller text on a Pro Max: four where four saves a row.
        #expect(RecipeCardFit.phoneLandscapeColumns(steps: 8, width: 832, factor: 0.85) == 4)
        #expect(RecipeCardFit.phoneLandscapeColumns(steps: 6, width: 832, factor: 0.85) == 3)
        // Smaller text on an SE fits four too.
        #expect(RecipeCardFit.phoneLandscapeColumns(steps: 8, width: 667, factor: 0.85) == 4)
    }

    @Test func aShortRecipeOnASidewaysPhoneGetsAColumnPerStep() {
        #expect(RecipeCardFit.phoneLandscapeColumns(steps: 1, width: 832) == 1)
        #expect(RecipeCardFit.phoneLandscapeColumns(steps: 2, width: 832) == 2)
        #expect(RecipeCardFit.phoneLandscapeColumns(steps: 3, width: 667, factor: 1.2) == 3)
        // A recipe with no steps, or a zero width, never makes no columns.
        #expect(RecipeCardFit.phoneLandscapeColumns(steps: 0, width: 832) == 1)
        #expect(RecipeCardFit.phoneLandscapeColumns(steps: 6, width: 0) == 3)
    }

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
}
