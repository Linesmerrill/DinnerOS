import CoreGraphics
import Foundation
import Testing

@testable import DinnerOS

/// Hark's build 136 review: the cooking list's amount column, a short tab's start, and a heading
/// that never rests alone over the bottom bar.
struct Build136ReviewTests {
    // MARK: Item 1: "1 tsp (or 1 bouillon cube)"

    @Test func anAmountWithAnotherWayToMeasureItSplits() {
        let split = RecipeFormat.splitOrAmount("1 tsp (or 1 bouillon cube)")
        #expect(split.amount == "1 tsp")
        #expect(split.or == "or 1 bouillon cube")
        let two = RecipeFormat.splitOrAmount("2 tsp (or 2 bouillon cubes)")
        #expect(two.amount == "2 tsp")
        #expect(two.or == "or 2 bouillon cubes")
    }

    @Test func otherAmountsStayAsTheyAre() {
        for text in ["½ cup", "1 can (15 oz)", "(or 1 cube)", "2 Tbsp"] {
            let split = RecipeFormat.splitOrAmount(text)
            #expect(split.amount == text)
            #expect(split.or == nil)
        }
        #expect(RecipeFormat.splitOrAmount(nil).amount == nil)
    }

    @Test func theOtherWayComesFirstInTheNote() {
        #expect(RecipeFormat.cookNote(or: "or 1 bouillon cube", prep: nil) == "or 1 bouillon cube")
        #expect(
            RecipeFormat.cookNote(or: "or 1 bouillon cube", prep: "from step 2") == "or 1 bouillon cube, from step 2")
        #expect(RecipeFormat.cookNote(or: nil, prep: "sliced") == "sliced")
        #expect(RecipeFormat.cookNote(or: nil, prep: nil) == nil)
    }

    @Test func aNumberStaysWithItsUnitWhenAnAmountWraps() {
        #expect(RecipeFormat.amountWords("1 ½ cups") == ["1\u{00A0}½\u{00A0}cups"])
        #expect(RecipeFormat.amountWords("1 1/2 cups") == ["1\u{00A0}½\u{00A0}cups"])
        #expect(RecipeFormat.amountWords("2 cans (15 oz each)") == ["2\u{00A0}cans", "(15\u{00A0}oz", "each)"])
        #expect(RecipeFormat.amountWords("") == [])
    }

    @Test func longAmountsWrapInsideTheColumn() {
        let words = [CGSize(width: 40, height: 20), CGSize(width: 30, height: 20), CGSize(width: 50, height: 20)]
        let lines = CookAmountColumn.lines(words, width: 64, spacing: 4)
        #expect(lines.width == 64)
        #expect(lines.frames.map(\.minY) == [0, 20, 40])
        #expect(lines.frames.allSatisfy { $0.maxX <= 64 })
        // Two short words share a line.
        let short = CookAmountColumn.lines(
            [CGSize(width: 20, height: 20), CGSize(width: 30, height: 20)], width: 64, spacing: 4)
        #expect(short.frames.map(\.minY) == [0, 0])
        #expect(short.frames[1].minX == 24)
    }

    @Test func aWordWiderThanTheColumnWidensItRatherThanBreaking() {
        let lines = CookAmountColumn.lines([CGSize(width: 80, height: 20)], width: 64, spacing: 4)
        #expect(lines.width == 80)
    }

    // MARK: Item 8: a short tab picked with the picker pinned

    @Test func aTabTooShortToPinStartsWithTheTitleUnderTheBar() {
        let zone: ClosedRange<CGFloat> = 200...500
        #expect(RecipeDetailHeader.shortTabStart(offset: 500, zone: zone, filler: 300) == 200)
        // Tall enough: it stays pinned.
        #expect(RecipeDetailHeader.shortTabStart(offset: 500, zone: zone, filler: 0) == nil)
        // Already at or above the title: it stays put.
        #expect(RecipeDetailHeader.shortTabStart(offset: 200, zone: zone, filler: 300) == nil)
        #expect(RecipeDetailHeader.shortTabStart(offset: 50, zone: zone, filler: 300) == nil)
        #expect(RecipeDetailHeader.shortTabStart(offset: 500, zone: nil, filler: 300) == nil)
    }

    // MARK: Item 21: "Steps" with nothing under it

    @Test func aHeadingIsKeptWithTheFirstLineUnderIt() {
        let heading = DSRestText.Block(top: 400, bottom: 425, pitch: 25, kind: .heading)
        let step = DSRestText.Block(top: 441, bottom: 485, pitch: 22, kind: .lines)
        // The bar starts just under the heading: the step's lines are under the fade.
        let fade = DSRestText.sparing(fadeTop: 418, solidFrom: 450, blocks: [heading, step])
        // The heading is hidden with the step, never whole above it alone.
        #expect(fade.solidFrom <= 400 + 25 * DSRestText.inkTop + 0.5)
        // As plain lines it read whole above the fade, its step hidden.
        let plain = DSRestText.Block(top: 400, bottom: 425, pitch: 25, kind: .lines)
        let alone = DSRestText.sparing(fadeTop: 418, solidFrom: 450, blocks: [plain, step])
        #expect(alone.solidFrom > 425)
    }

    @Test func aHeadingWithItsLineShowingKeepsTheUsualFade() {
        let heading = DSRestText.Block(top: 300, bottom: 325, pitch: 25, kind: .heading)
        let step = DSRestText.Block(top: 341, bottom: 363, pitch: 22, kind: .lines)
        let fade = DSRestText.sparing(fadeTop: 438, solidFrom: 470, blocks: [heading, step])
        #expect(fade.fadeTop == 438)
        #expect(fade.solidFrom == 470)
    }
}
