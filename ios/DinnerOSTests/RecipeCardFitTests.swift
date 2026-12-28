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

    /// The printed card with 7 steps: the panel is the first box of a 4 by 2 grid (issue 33).
    @Test func theSidePanelIsABoxOfTheGridForFiveSevenAndEightSteps() {
        let area = bigPadLandscape
        func plan(_ steps: Int, wide: Bool = true, panel: Bool = true) -> RecipeCardFit.Plan {
            RecipeCardFit.plan(steps: steps, wide: wide, hasPanel: panel, area: area, panelWidth: 300, gap: 12)
        }
        #expect(plan(7) == .init(panelInGrid: true, columns: 4))
        #expect(RecipeCardFit.gridRows(steps: 8, columns: 4) == 2)
        #expect(plan(5) == .init(panelInGrid: true, columns: 3))
        #expect(plan(8).columns == 5 || plan(8) == .init(panelInGrid: false, columns: 4))
        // The panel stays down the side for 4 and 6, and when there's none or the screen is upright.
        #expect(plan(6) == .init(panelInGrid: false, columns: 3))
        #expect(plan(4) == .init(panelInGrid: false, columns: 2))
        #expect(!plan(7, panel: false).panelInGrid)
        #expect(!plan(7, wide: false).panelInGrid)
    }

    /// The printed card's grid (issue 33): 4 steps are 2 by 2, 6 are 3 by 2, 5 are 3 and 2.
    @Test func theGridIsFixedByHowManyStepsThereAre() {
        let wide = [1: (1, 1), 2: (2, 1), 3: (3, 1), 4: (2, 2), 5: (3, 2), 6: (3, 2), 7: (3, 3), 9: (3, 3), 10: (4, 3)]
        for (steps, (columns, rows)) in wide {
            #expect(RecipeCardFit.columns(steps: steps, wide: true) == columns, "\(steps) steps")
            #expect(RecipeCardFit.gridRows(steps: steps, columns: columns) == rows, "\(steps) steps")
        }
        let upright = [1: 1, 2: 2, 4: 2, 6: 2, 8: 2, 9: 3]
        for (steps, columns) in upright { #expect(RecipeCardFit.columns(steps: steps, wide: false) == columns) }
        #expect(RecipeCardFit.columns(steps: 0, wide: true) == 1)
    }

    // A step whose text wraps: its area is `size` at a scale of 1.
    private func fit(_ areas: [CGFloat], photos: Bool = true, most: CGFloat = 1, cell: CGSize) -> RecipeCardFit.Fit {
        RecipeCardFit.fit(
            cell: cell, photos: areas.map { _ in photos }, shares: RecipeCardFit.photoShares(rows: 2), most: most,
            floor: RecipeCardFit.floor(isPhone: false)
        ) { i, width in areas[i] / width }
    }

    @Test func theTextIsTheSizePickedWhenEveryStepFits() {
        let cell = CGSize(width: 300, height: 400)
        let short = fit([20_000, 30_000], cell: cell)
        #expect(short == RecipeCardFit.Fit(scale: 1, photoShare: 0.42))
        #expect(fit([20_000], most: 1.35, cell: cell).scale == 1.35)
    }

    @Test func theLongestStepShrinksEveryStepsTextAlike() {
        let cell = CGSize(width: 300, height: 400)
        let found = fit([10_000, 90_000], cell: cell)
        #expect(found.photoShare == 0.42)
        // It just fits: 90,000 × scale² over 300 points wide is 58% of 400.
        let ideal = (0.58 * 400 * 300 / 90_000 as CGFloat).squareRoot()
        #expect(found.scale <= ideal && found.scale > ideal - 0.01, "\(found.scale) for \(ideal)")
    }

    @Test func photosGiveUpRoomOnlyAtTheSmallestText() {
        let cell = CGSize(width: 300, height: 400)
        let found = fit([130_000], cell: cell)
        #expect(found.photoShare < 0.42)
        #expect(found.scale >= RecipeCardFit.floor(isPhone: false))
        // No photo: the text has the whole box.
        #expect(fit([120_000], photos: false, cell: cell).scale > fit([120_000], cell: cell).scale)
    }

    /// Every pick, from steps with room to spare to ones that fill the box. Larger once came out
    /// smaller than Default on an upright iPad (issue 33).
    @Test(arguments: Array(stride(from: CGFloat(10_000), through: 300_000, by: 5_000)))
    func aBiggerPickIsNeverSmallerText(area: CGFloat) {
        let floor = RecipeCardFit.floor(isPhone: false)
        let fits = RecipeCardTextSize.allCases.map { size in
            RecipeCardFit.fit(
                cell: CGSize(width: 300, height: 400), photos: [true],
                shares: RecipeCardFit.photoShares(rows: 2, size: size), most: size.factor, floor: floor
            ) { _, width in area / width }
        }
        // To within what the search leaves over.
        let slack: CGFloat = 0.01
        #expect(fits[1].scale >= fits[0].scale - slack)
        #expect(fits[2].scale >= fits[1].scale - slack)
        #expect(fits[3].scale >= fits[2].scale - slack)
        // Bigger for real wherever there's a photo left to take room from.
        if fits[1].scale > floor + 0.02, fits[1].bare.isEmpty {
            #expect(fits[2].scale > fits[1].scale + 0.02, "\(fits)")
        }
    }

    @Test func aBiggerPickKeepsThePhotosWhenItsStepsFit() {
        func fit(_ size: RecipeCardTextSize, _ area: CGFloat) -> RecipeCardFit.Fit {
            RecipeCardFit.fit(
                cell: CGSize(width: 300, height: 400), photos: [true],
                shares: RecipeCardFit.photoShares(rows: 2, size: size), most: size.factor,
                floor: RecipeCardFit.floor(isPhone: false)
            ) { _, width in area / width }
        }
        #expect(fit(.largest, 15_000) == RecipeCardFit.Fit(scale: 1.8, photoShare: 0.42))
        #expect(fit(.larger, 90_000).photoShare == 0.1)
        #expect(fit(.largest, 90_000).photoShare == 0)
        #expect(RecipeCardFit.photoShares(rows: 4, size: .largest) == [0])
    }

    /// Two long steps on an 11-inch iPad: they give up their photos before they scroll, and the
    /// others keep theirs (issue 33).
    @Test func onlyAStepThatStillDoesntFitGivesUpItsPhoto() {
        let cell = CGSize(width: 300, height: 400)
        let found = fit([20_000, 190_000, 30_000], cell: cell)
        #expect(found.bare == [1])
        // The others keep theirs whole, and the room the long one freed is the text's.
        #expect(found.photoShare == 0.42)
        #expect(found.scale > RecipeCardFit.floor(isPhone: false))
        #expect(fit([20_000, 30_000], cell: cell).bare.isEmpty)
        // One with no photo to give up isn't listed.
        #expect(fit([190_000], photos: false, cell: cell).bare.isEmpty)
    }

    @Test func aStepTooLongAtTheSmallestTextStopsThere() {
        let found = fit([900_000, 1000], cell: CGSize(width: 300, height: 400))
        #expect(found.scale == RecipeCardFit.floor(isPhone: false))
        #expect(found.scale * RecipeCardFit.bodySize == 13)
        #expect(RecipeCardFit.floor(isPhone: true) * RecipeCardFit.bodySize == 11)
    }

    @Test func theBacksColumnsShareTheListInOrder() {
        #expect(RecipeCardFit.split([1, 1, 1, 1], columns: 1) == [0..<4])
        #expect(RecipeCardFit.split([1, 1, 1, 1], columns: 2) == [0..<2, 2..<4])
        #expect(RecipeCardFit.split([5, 1, 1, 1, 1, 1], columns: 2) == [0..<1, 1..<6])
        #expect(RecipeCardFit.split([], columns: 2) == [0..<0])
        for columns in 1...3 {
            let runs = RecipeCardFit.split([2, 1, 3, 1, 1, 4, 1], columns: columns)
            #expect(runs.flatMap { Array($0) } == Array(0..<7))
        }
        #expect(RecipeCardFit.ingredientColumns(width: 900, scale: 1) == 2)
        #expect(RecipeCardFit.ingredientColumns(width: 900, scale: 1.8) == 1)
        #expect(RecipeCardFit.ingredientColumns(width: 380, scale: 1) == 1)
    }

    @MainActor @Test func theCardRemembersItsSideAndEachSidesPlace() {
        let memory = CardScrollMemory()
        #expect(!memory.showsBack(recipe: "a"))
        memory.flip(recipe: "a")
        #expect(memory.showsBack(recipe: "a") && !memory.showsBack(recipe: "b"))
        memory.setPage(80, "a|back")
        #expect(memory.pageOffset("a|back") == 80 && memory.pageOffset("a") == 0)
        memory.flip(recipe: "a")
        #expect(!memory.showsBack(recipe: "a") && memory.pageOffset("a|back") == 80)
    }

    // MARK: Bullets

    private func bullets(_ text: String) -> [String] {
        StepBlocks.bullets([InstructionSegment(kind: .text, text: text)]).map {
            $0.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    @Test func aStepIsABulletPerSentenceWithShortOnesKeptTogether() {
        #expect(
            bullets(
                "Add the potatoes to the boiling water and cook until tender. Drain. Mash with the butter and the sour cream until smooth."
            )
                == [
                    "Add the potatoes to the boiling water and cook until tender. Drain.",
                    "Mash with the butter and the sour cream until smooth.",
                ])
    }

    @Test func aTipIsItsOwnBullet() {
        let lines = bullets("Cook the pork until browned on both sides. TIP: Lower the heat.")
        #expect(lines == ["Cook the pork until browned on both sides.", "TIP: Lower the heat."])
        #expect(StepBlocks.isTip([InstructionSegment(kind: .text, text: "TIP: Lower the heat.")]))
        #expect(!StepBlocks.isTip([InstructionSegment(kind: .text, text: "Tip the rice into a bowl.")]))
    }

    // MARK: What the server sends for the card

    @Test func theCardsFieldsDecodeAndAreEmptyFromAnOlderServer() throws {
        let new = Data(
            """
            {"recipeId":"r1","steps":[{"index":1,"title":"Cook Pasta","text":"Boil it."}],
             "card":{"tip":"Salt the water.","tools":["Large pot"],"staples":[{"name":"Butter","amountText":"2 Tbsp"},{"name":"Salt"}]}}
            """.utf8)
        let now = try JSONCoding.makeDecoder().decode(RecipeInstructions.self, from: new)
        #expect(now.steps.first?.title == "Cook Pasta")
        #expect(now.card.tip == "Salt the water." && now.card.tools == ["Large pot"])
        #expect(now.card.staples == [.init(name: "Butter", amountText: "2 Tbsp"), .init(name: "Salt")])
        let older = try JSONCoding.makeDecoder().decode(
            RecipeInstructions.self, from: Data(#"{"recipeId":"r1","steps":[{"index":1,"text":"Boil it."}]}"#.utf8))
        #expect(older.steps.first?.title == "" && older.card.isEmpty)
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
