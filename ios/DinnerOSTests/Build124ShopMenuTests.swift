import Foundation
import SwiftUI
import Testing
import UIKit

@testable import DinnerOS

/// Hark's build 124 review: Shop's rows and cards, the order review, the put-away finish, and
/// the Menu's meal cards.
@MainActor
struct Build124ShopMenuTests {
    // MARK: - Did You Order These?

    /// One item: "I Ordered It", not "Ordered All 1"; more than one still counts them.
    @Test func oneItemReadsIOrderedIt() throws {
        func handoff(_ ids: [String]) throws -> ShoppingHandoff {
            let lines = ids.map { id in
                ShoppingFixtures.lineJSON(
                    id: id, key: "ingredient-\(id)", name: "Ground Pork \(id)",
                    productID: "10000000" + String(id.suffix(1)),
                    displayName: "Test pork", size: nil, computed: 1,
                    confirmation: ShoppingFixtures.confirmationJSON(status: "pending"))
            }
            let fields = ShoppingFixtures.proposalFields(lines: lines, excluded: [], links: [])
            let json = ShoppingFixtures.handoffJSON(id: "handoff-1", status: "open", fields: fields)
            return try JSONCoding.makeDecoder().decode(ShoppingHandoff.self, from: Data(json.utf8))
        }
        var one = OrderConfirmationDraft(handoff: try handoff(["l1"]))
        #expect(one.confirmTitle == "I Ordered It")
        one.toggle(one.lines[0])
        #expect(one.confirmTitle == "Ordered 0 of 1")
        #expect(OrderConfirmationDraft(handoff: try handoff(["l1", "l2"])).confirmTitle == "Ordered All 2")
    }

    @Test func theProductLineIsLeftOffWhenItRepeatsTheName() {
        #expect(ShoppingProductLine.text(product: "Ground Pork", itemName: "Ground Pork") == nil)
        #expect(ShoppingProductLine.text(product: "ground pork ", itemName: "Ground Pork") == nil)
        #expect(ShoppingProductLine.text(product: "", itemName: "Ground Pork") == nil)
        #expect(
            ShoppingProductLine.text(product: "Great Value 80/20 Ground Pork", itemName: "Ground Pork")
                == "Great Value 80/20 Ground Pork")
    }

    @Test func aMealsCountReadsInWords() {
        #expect(OrderMealHeaderText.count(checked: 1, of: 1) == "1 of 1 ordered")
        #expect(OrderMealHeaderText.count(checked: 2, of: 3) == "2 of 3 ordered")
    }

    private func height(of view: some View, width: CGFloat) -> CGFloat {
        let controller = UIHostingController(
            rootView: AnyView(view.environment(\.dynamicTypeSize, .large).frame(width: width)))
        return controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    private func header(_ name: String) -> some View {
        OrderMealHeader(
            meal: OrderConfirmationGroups.Meal(recipeID: "r", name: name, imageURL: nil, day: .tue, lines: []),
            checked: 1, isComplete: true, isOpen: false)
    }

    /// "Sesame Pork Bowls" wrapped after "Sesame" beside "1 of 1 ordered" on a large iPhone. The
    /// count is under the name now, so the name gets the row's width and stays on one line.
    @Test func aMealsNameKeepsOneLineOnAPhone() {
        // A large iPhone's row (440 points, less the list's and the row's margins), and an SE's.
        for width: CGFloat in [362, 311] {
            let short = height(of: header("Tacos"), width: width)
            let long = height(of: header("Sesame Pork Bowls"), width: width)
            #expect(long - short < 4, "at \(width): Tacos \(short), Sesame Pork Bowls \(long)")
        }
    }

    // MARK: - Skipped Items

    @Test func skippedItemsHasOneName() {
        #expect(ShopSkippedText.title(count: nil) == "Skipped Items")
        #expect(ShopSkippedText.title(count: 0) == "Skipped Items")
        #expect(ShopSkippedText.title(count: 6) == "Skipped Items (6)")
        #expect(!ShopSkippedText.title(count: 6).contains("Cart"))
    }

    // MARK: - The put-away finish

    private func answer(_ card: PrepCard, portions: Int?) -> PendingPrepAnswer {
        PendingPrepAnswer(
            householdID: "household-1", week: "2026-W38", cardID: card.id, name: card.name, status: .done,
            portions: portions)
    }

    @Test func theFinishSaysWhereThingsWent() throws {
        let start = try #require(
            PrepPreviewData.session([PrepPreviewData.oneBagJSON, PrepPreviewData.leftoverOnlyJSON]))
        // The suggestion taken for the turkey (1 bag); the beef has nothing to freeze.
        let answers = start.cards.map { answer($0, portions: nil) }
        let text = PrepSummaryText(session: start.applying(answers), answers: answers)
        #expect(text.title == "All Put Away")
        #expect(text.detail == "1 bag in the freezer, 1 item in the fridge.")
    }

    @Test func theFinishCountsTheBagsChosenOnThisPhone() throws {
        let start = try #require(
            PrepPreviewData.session([PrepPreviewData.severalBagsJSON, PrepPreviewData.noPhotoJSON]))
        let answers = [answer(start.cards[0], portions: 3), answer(start.cards[1], portions: 2)]
        let text = PrepSummaryText(session: start.applying(answers), answers: answers)
        #expect(text.detail == "5 bags in the freezer.")
    }

    // MARK: - The Menu's meal cards

    /// On an iPhone SE the card's Serves control sat under the tab bar at rest: the photo
    /// flattens on a short screen, and stays 4:3 on a tall one or an iPad.
    @Test func aShortScreenFlattensTheMealCardsPhoto() {
        let standard: CGFloat = 4.0 / 3.0
        // iPhone SE (667 points), a large iPhone (956), an iPad on its side (834, wide cards).
        let se = MealCarouselLayout.photoAspectRatio(cardWidth: 315, visibleHeight: 667)
        #expect(se > standard)
        // The SE's photo is short enough for the control: 4:3 was 236 points tall.
        #expect(315 / se <= 667 - MealCarouselLayout.cardChrome + 0.5)
        #expect(MealCarouselLayout.photoAspectRatio(cardWidth: 370, visibleHeight: 956) == standard)
        #expect(MealCarouselLayout.photoAspectRatio(cardWidth: 352, visibleHeight: 834) == standard)
        // Never a thin strip, and 4:3 before anything is measured.
        #expect(MealCarouselLayout.photoAspectRatio(cardWidth: 391, visibleHeight: 520) == MealCarouselLayout.flattest)
        #expect(MealCarouselLayout.photoAspectRatio(cardWidth: 0, visibleHeight: 0) == standard)
    }

    @Test func aSuggestionNeverSaysItGoesWithItsOwnMeal() {
        let pasta = "Chicken Penne al Limone"
        #expect(MealCardPairing.reason("Goes with \(pasta)", onCardOf: pasta) == nil)
        #expect(MealCardPairing.reason("goes with chicken penne al limone", onCardOf: pasta) == nil)
        #expect(MealCardPairing.reason("Your rule for pasta", onCardOf: pasta) == "Your rule for pasta")
        #expect(MealCardPairing.reason(nil, onCardOf: pasta) == nil)
    }

    @Test func aMealIsNeverSuggestedWithItself() throws {
        let week = try JSONCoding.makeDecoder().decode(
            WeekPairings.self,
            from: Data(
                PairingFixtures.weekPairings(meals: [
                    PairingFixtures.meal(
                        entryID: "pasta",
                        pairings: [
                            PairingFixtures.pairing(key: "recipe:self", name: "Chicken Penne al Limone"),
                            PairingFixtures.pairing(),
                        ])
                ]).utf8))
        let offered = week.meal(entryID: "pasta")?.pairings ?? []
        #expect(MealCardPairing.shown(offered, mealName: "Chicken Penne al Limone")?.name == "Sample Garlic Bread")
        #expect(MealCardPairing.shown(offered)?.name == "Chicken Penne al Limone")
    }

    // MARK: - Thumbnails without a photo

    @Test func aThumbnailHasNoCutOffPattern() {
        #expect(!RecipePlaceholderStyle.showsPattern(size: CGSize(width: 48, height: 48)))
        #expect(RecipePlaceholderStyle.showsPattern(size: CGSize(width: 340, height: 255)))
    }
}
