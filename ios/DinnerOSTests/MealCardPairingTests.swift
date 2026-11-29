import Foundation
import Testing

@testable import DinnerOS

/// Suggestions on the meal card they go with (Merrill, Nov 29): "Add Garlic Bread?" sat in
/// "Goes well with your meals", under Shared Recipes and far from its meal.
struct MealCardPairingTests {
    private func week(_ meals: [String]) throws -> WeekPairings {
        try JSONCoding.makeDecoder().decode(
            WeekPairings.self, from: Data(PairingFixtures.weekPairings(meals: meals).utf8))
    }

    /// Each suggestion belongs to its meal's card; none is left for the section.
    @Test func everySuggestionWithACardGoesOnTheCard() throws {
        let pairings = try week([
            PairingFixtures.meal(entryID: "pasta", pairings: [PairingFixtures.pairing()]),
            PairingFixtures.meal(
                entryID: "soup", name: "Sample Soup", pairings: [PairingFixtures.crackersPairing()]),
        ])
        let unplaced = MealCardPairing.unplaced(
            pairings.openSuggestions, entryID: \.entryID, cardEntryIDs: ["pasta", "soup", "tacos"])
        #expect(unplaced.isEmpty)
        #expect(MealCardPairing.shown(pairings.meal(entryID: "pasta")?.pairings ?? [])?.name == "Sample Garlic Bread")
        #expect(MealCardPairing.shown(pairings.meal(entryID: "soup")?.pairings ?? [])?.name == "Club Crackers")
    }

    /// A suggestion whose meal has no card (the plan hasn't loaded, or the meal isn't in it)
    /// still shows, in the section.
    @Test func aSuggestionWithNoCardStaysInTheSection() throws {
        let pairings = try week([
            PairingFixtures.meal(entryID: "pasta", pairings: [PairingFixtures.pairing()]),
            PairingFixtures.meal(
                entryID: "gone", name: "Sample Soup", pairings: [PairingFixtures.crackersPairing()]),
        ])
        let unplaced = MealCardPairing.unplaced(
            pairings.openSuggestions, entryID: \.entryID, cardEntryIDs: ["pasta"])
        #expect(unplaced.map(\.pairing.name) == ["Club Crackers"])
        let noCards = MealCardPairing.unplaced(pairings.openSuggestions, entryID: \.entryID, cardEntryIDs: [])
        #expect(noCards.count == 2)
    }

    /// One suggestion per card, the first; the next shows once that one is answered.
    @Test func aCardShowsItsFirstSuggestion() throws {
        let pairings = try week([
            PairingFixtures.meal(
                entryID: "pasta",
                pairings: [
                    PairingFixtures.pairing(),
                    PairingFixtures.pairing(key: "recipe:addon-2", name: "Sample Salad"),
                ])
        ])
        let offered = pairings.meal(entryID: "pasta")?.pairings ?? []
        #expect(MealCardPairing.shown(offered)?.name == "Sample Garlic Bread")
        #expect(MealCardPairing.shown(Array(offered.dropFirst()))?.name == "Sample Salad")
        #expect(MealCardPairing.shown([]) == nil)
    }

    /// The other cards keep the row's room when one card shows a suggestion, so the week's cards
    /// stay one height; with no suggestion nothing is held.
    @Test func cardsKeepRoomOnlyWhenOneShowsASuggestion() {
        typealias Meal = MealCardRows.Meal
        let none = [Meal(outcome: nil, nightHasPassed: false, canRate: true)]
        #expect(!MealCardRows.of(none).holdsPairing)
        let one = [
            Meal(outcome: nil, nightHasPassed: false, canRate: true, offersPairing: true),
            Meal(outcome: nil, nightHasPassed: false, canRate: true),
        ]
        #expect(MealCardRows.of(one).holdsPairing)
        #expect(!MealCardRows.none.holdsPairing)
    }

    @Test func theMealIsNamedWithItsDay() {
        #expect(MealCardPairing.withMeal(name: "Chili", day: nil) == "with Chili")
        #expect(MealCardPairing.withMeal(name: "Chili", day: PlanDay.mon) == "with Chili on Monday")
    }
}
