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

    // MARK: Ingredients by step (build 140)

    @Test func stepsThatHoldTheirIngredientsGetMoreOfTheWidth() {
        #expect(RecipeCardFit.sideShare(stepsHoldIngredients: true) < RecipeCardFit.ingredientsShare)
        #expect(RecipeCardFit.sideShare(stepsHoldIngredients: false) == RecipeCardFit.ingredientsShare)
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

    // MARK: Text size and scrolling steps (issue 25)

    @Test func eachTextSizeIsBiggerThanTheOneBefore() {
        let sizes = RecipeCardTextSize.allCases.sorted { $0.factor < $1.factor }
        #expect(sizes == [.smaller, .standard, .larger, .largest])
        for (small, big) in zip(sizes, sizes.dropFirst()) {
            #expect(big.factor >= small.factor * 1.15, "\(small) to \(big)")
        }
        #expect(RecipeCardTextSize.standard.factor == 1)
    }

    @Test func theLargestTextIsWellPastTheOldLargest() {
        #expect(RecipeCardTextSize.largest.factor >= 1.7)
    }

    @Test func aSavedSizeStillReadsAfterTheNewOneIsAdded() {
        #expect(RecipeCardTextSize(rawValue: "larger") == .larger)
        #expect(RecipeCardTextSize(rawValue: "smaller") == .smaller)
    }

    @MainActor @Test func eachStepRemembersItsScrollForTheSession() {
        let memory = CardScrollMemory()
        #expect(memory.offset(recipe: "a", step: 1) == 0)
        memory.set(120, recipe: "a", step: 1)
        memory.set(40, recipe: "a", step: 2)
        memory.set(75, recipe: "b", step: 1)
        #expect(memory.offset(recipe: "a", step: 1) == 120)
        #expect(memory.offset(recipe: "a", step: 2) == 40)
        #expect(memory.offset(recipe: "b", step: 1) == 75)
        memory.set(0, recipe: "a", step: 1)
        #expect(memory.offset(recipe: "a", step: 1) == 0)
        // Never a negative place, which a bounce past the top reports.
        memory.set(-30, recipe: "a", step: 2)
        #expect(memory.offset(recipe: "a", step: 2) == 0)
    }
}
