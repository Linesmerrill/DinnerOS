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

    @Test func aTabTooShortToPinStartsAtThePageTop() {
        let zone: ClosedRange<CGFloat> = 200...500
        #expect(RecipeDetailHeader.shortTabStartsAtTop(offset: 500, zone: zone, filler: 300))
        // Tall enough: it stays pinned.
        #expect(!RecipeDetailHeader.shortTabStartsAtTop(offset: 500, zone: zone, filler: 0))
        // Already at or above the title: it stays put.
        #expect(!RecipeDetailHeader.shortTabStartsAtTop(offset: 200, zone: zone, filler: 300))
        #expect(!RecipeDetailHeader.shortTabStartsAtTop(offset: 50, zone: zone, filler: 300))
        #expect(!RecipeDetailHeader.shortTabStartsAtTop(offset: 500, zone: nil, filler: 300))
    }

    // MARK: Item 12: a solid band over a Customize choice

    @Test func aPageAtRestMovesSoTheUsualFadeHidesNoLine() throws {
        // A choice's name whole above the fade, its amount (read whole or not at all) straddling
        // it: the fade needs a solid band. The page moves the amount up clear of the fade.
        let name = DSRestText.Block(top: 400, bottom: 422, pitch: 22, kind: .lines)
        let amount = DSRestText.Block(top: 430, bottom: 450, pitch: nil, kind: .whole)
        // Where it rests now, the fade can only hide the amount under a solid band.
        let shift = try #require(
            RecipeDetailHeader.textRestShift(
                blocks: [name, amount], barTop: 450, usual: 32, allowed: -100...100, maxShift: 72
            ) { _ in true })
        #expect(abs(shift) <= 72)
        // Up: the amount ends above the fade's top. Or down: under the bar.
        #expect(450 - shift <= 418 + 0.01 || 430 - shift >= 450 - 0.01)
    }

    @Test func aCleanRestOrNoRoomMovesNothing() {
        let line = DSRestText.Block(top: 300, bottom: 322, pitch: 22, kind: .lines)
        #expect(
            RecipeDetailHeader.textRestShift(blocks: [line], barTop: 470, usual: 32, allowed: -100...100, maxShift: 72)
            { _ in true } == nil)
        let amount = DSRestText.Block(top: 430, bottom: 450, pitch: nil, kind: .whole)
        #expect(
            RecipeDetailHeader.textRestShift(blocks: [amount], barTop: 450, usual: 32, allowed: 0...0, maxShift: 72) {
                _ in true
            } == nil)
        // Where every place would leave a row half under the picker, it stays.
        #expect(
            RecipeDetailHeader.textRestShift(
                blocks: [amount], barTop: 450, usual: 32, allowed: -100...100, maxShift: 72
            ) { _ in false } == nil)
    }
}
