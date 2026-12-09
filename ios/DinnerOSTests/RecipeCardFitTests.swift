import CoreGraphics
import Foundation
import Testing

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
}
