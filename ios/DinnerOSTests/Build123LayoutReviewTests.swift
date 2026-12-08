import CoreGraphics
import Foundation
import Testing

@testable import DinnerOS

/// Build 123, from Hark's build 122 round 5 screenshot review.
struct Build123LayoutReviewTests {
    private let locale = Locale(identifier: "en_US")

    // MARK: - Shared Recipes: See All over the row's last card

    /// Three recipes on an iPad in landscape: the title line ends at the third card, not at the
    /// screen's far side.
    @Test func aShortRowsTitleLineEndsAtItsLastCard() throws {
        let rowWidth: CGFloat = 1210
        let card = DiscoverLayout.fittedCardWidth(rowWidth: rowWidth, isWide: true)
        let width = try #require(
            DiscoverLayout.headerWidth(rowWidth: rowWidth, cardWidth: card, count: 3, isWide: true))
        #expect(width == card * 3 + DiscoverLayout.rowSpacing * 2)
        #expect(width < rowWidth - DiscoverLayout.margin(isWide: true) * 2)
    }

    @Test func aFullRowsTitleLineSpansTheRow() {
        let rowWidth: CGFloat = 1210
        let card = DiscoverLayout.fittedCardWidth(rowWidth: rowWidth, isWide: true)
        #expect(DiscoverLayout.headerWidth(rowWidth: rowWidth, cardWidth: card, count: 12, isWide: true) == nil)
        // Not measured yet, or empty.
        #expect(DiscoverLayout.headerWidth(rowWidth: 0, cardWidth: card, count: 3, isWide: true) == nil)
        #expect(DiscoverLayout.headerWidth(rowWidth: rowWidth, cardWidth: card, count: 0, isWide: true) == nil)
    }

    // MARK: - Pantry: an amount shown once

    /// Garlic, 8 cloves, all there: "~100% left", not "~100% left (8 cloves)" under "8 cloves".
    @Test func theEstimateDoesntRepeatTheRowsAmount() {
        let garlic = PantryFixtures.estimate(percentRemaining: 100, unit: "clove", start: 8, remaining: 8)
        #expect(PantryUsageFormat.remainingShort(garlic, besides: "8 cloves", locale: locale) == "~100% left")
        #expect(PantryUsageFormat.remainingShort(garlic, locale: locale) == "~100% left (8 cloves)")
    }

    @Test func theEstimateStillSaysAnAmountThatDiffers() {
        let used = PantryFixtures.estimate(percentRemaining: 67, unit: "oz", start: 8, remaining: 5.33)
        #expect(PantryUsageFormat.remainingShort(used, besides: "8 oz", locale: locale) == "~67% left (5.5 oz)")
    }
}
