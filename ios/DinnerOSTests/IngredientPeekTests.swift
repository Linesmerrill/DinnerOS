import CoreGraphics
import Testing

@testable import DinnerOS

/// The recipe page's ingredient list at rest: the row after the last whole one peeks out above
/// the bottom bar's fade (Hark's build 123 review, round 10, item 1: the imported recipe showed
/// 7 of 17 rows, then a blank band, the eighth hidden in the fade).
struct IngredientPeekTests {
    private let spacing: CGFloat = 14
    private func rows(_ count: Int, height: CGFloat = 48) -> [CGFloat] { Array(repeating: height, count: count) }

    /// The imported recipe on a large iPhone: the eighth row starts 9 points into the fade.
    @Test func aRowHiddenInTheFadeIsBroughtOutToPeek() {
        let heights = rows(17)
        let fadeTop: CGFloat = 7 * 62 - 9
        #expect(!IngredientPeek.readsRight(heights: heights, spacing: spacing, listTop: 0, fadeTop: fadeTop))
        let extra = IngredientPeek.extraSpacing(heights: heights, spacing: spacing, listTop: 0, fadeTop: fadeTop)
        #expect(extra != 0)
        #expect(IngredientPeek.range.contains(extra))
        #expect(IngredientPeek.readsRight(heights: heights, spacing: spacing + extra, listTop: 0, fadeTop: fadeTop))
    }

    /// A blank band: the last whole row ends just above the fade, the next starts below its top.
    @Test func aBlankBandAboveTheFadeIsFilled() {
        let heights = rows(17)
        let fadeTop: CGFloat = 7 * 62 - 10
        let extra = IngredientPeek.extraSpacing(heights: heights, spacing: spacing, listTop: 0, fadeTop: fadeTop)
        #expect(IngredientPeek.readsRight(heights: heights, spacing: spacing + extra, listTop: 0, fadeTop: fadeTop))
    }

    /// A list whose next row already peeks (18 points out, 30 under): nothing changes.
    @Test func aListThatAlreadyPeeksIsLeftAlone() {
        let fadeTop: CGFloat = 8 * 62 + 18
        #expect(IngredientPeek.extraSpacing(heights: rows(13), spacing: spacing, listTop: 0, fadeTop: fadeTop) == 0)
    }

    /// A list that ends above the fade has nothing to show: nothing changes.
    @Test func aListEndingAboveTheFadeIsLeftAlone() {
        #expect(IngredientPeek.extraSpacing(heights: rows(5), spacing: spacing, listTop: 0, fadeTop: 600) == 0)
        #expect(IngredientPeek.extraSpacing(heights: rows(1), spacing: spacing, listTop: 0, fadeTop: 20) == 0)
    }

    /// Wherever the fade falls, with three rows or more above it, some row peeks, and the room
    /// between rows changes by no more than the range allows: every screen, bar and header.
    @Test func everyFadeLineGetsAPeek() {
        for listTop in stride(from: CGFloat(0), through: 80, by: 20) {
            for fadeTop in stride(from: listTop + 3 * 62, through: listTop + 12 * 62, by: 0.5) {
                let heights = rows(17)
                let extra = IngredientPeek.extraSpacing(
                    heights: heights, spacing: spacing, listTop: listTop, fadeTop: fadeTop)
                #expect(IngredientPeek.range.contains(extra))
                #expect(
                    IngredientPeek.readsRight(
                        heights: heights, spacing: spacing + extra, listTop: listTop, fadeTop: fadeTop),
                    "fade at \(fadeTop), list at \(listTop)")
            }
        }
    }

    /// A taller row ("Made with…") has its photo centered: the peek counts from the photo's top.
    @Test func aTallRowPeeksFromItsPhoto() {
        // A 72-point row whose top is 25 points above the fade: its photo's top is only 13 out.
        #expect(!IngredientPeek.peeks(top: 100 - 25, height: 72, fadeTop: 100))
        #expect(IngredientPeek.peeks(top: 100 - 35, height: 72, fadeTop: 100))
        let heights: [CGFloat] = [48, 48, 48, 72, 48, 48]
        let fadeTop: CGFloat = 3 * 62 + 25
        let extra = IngredientPeek.extraSpacing(heights: heights, spacing: spacing, listTop: 0, fadeTop: fadeTop)
        #expect(IngredientPeek.readsRight(heights: heights, spacing: spacing + extra, listTop: 0, fadeTop: fadeTop))
    }

    /// The fade's line on the screen, in the page's content while the picker rests pinned.
    @Test func theFadeLineMapsIntoThePageContent() {
        #expect(RecipeDetailHeader.contentLine(screenLine: 776, pickerContentTop: 500, pinLine: 160) == 1116)
    }
}
