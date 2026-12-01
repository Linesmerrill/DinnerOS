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

    @Test func theMealIsNamedWithItsDay() {
        #expect(MealCardPairing.withMeal(name: "Chili", day: nil) == "with Chili")
        #expect(MealCardPairing.withMeal(name: "Chili", day: PlanDay.mon) == "with Chili on Monday")
    }

    /// Wide cards put the suggestion beside the servings control; phones, the Duo and
    /// accessibility text sizes keep it under (Hark's build 123 review, round 11).
    @Test func aWideCardPutsTheSuggestionBesideServings() {
        typealias Placement = MealCardSuggestionPlacement
        // The iPad's grid cards, upright and in landscape.
        #expect(Placement.of(cardWidth: 352, regularWidth: true, largeText: false) == .beside)
        // A large iPhone's card and the Duo's cover screen.
        #expect(Placement.of(cardWidth: 370, regularWidth: false, largeText: false) == .below)
        #expect(Placement.of(cardWidth: 391, regularWidth: false, largeText: false) == .below)
        // Any card 480 points or wider.
        #expect(Placement.of(cardWidth: 480, regularWidth: false, largeText: false) == .beside)
        // Text larger than the default size, and a card not laid out yet.
        #expect(Placement.of(cardWidth: 352, regularWidth: true, largeText: true) == .below)
        #expect(Placement.of(cardWidth: 0, regularWidth: true, largeText: false) == .below)
    }
}
