import Foundation
import Testing

@testable import DinnerOS

/// Every search the app runs on the device uses `FuzzySearch`: a misspelled, reordered query
/// finds the item, other fields (aisle, note, aliases, description) find it too, and the best
/// match comes first.
struct FuzzyEverywhereTests {
    // 2026-12-05 12:00 UTC.
    private static let today = Date(timeIntervalSince1970: 1_796_472_000)

    private static let pantry: [PantryItem] = [
        PantryFixtures.item(id: "p-paste", name: "Tomato Paste", category: "pantry"),
        PantryFixtures.item(id: "p-tomatoes", name: "Diced Tomatoes", category: "pantry"),
        PantryFixtures.item(id: "p-asparagus", name: "Asparagus", category: "produce"),
        PantryFixtures.item(id: "p-cumin", name: "Cumin", category: "spices", note: "Top shelf by the stove"),
        PantryFixtures.item(id: "p-butter", name: "Butter", category: "dairy-eggs"),
    ]

    private func ids(_ sections: [PantrySection]) -> [String] {
        sections.flatMap { $0.items.map(\.id) }
    }

    // MARK: Pantry tab

    @Test func pantrySearchFindsAMisspelledReorderedName() {
        #expect(ids(PantryList.sections(Self.pantry, search: "toamto paste", today: Self.today)) == ["p-paste"])
        #expect(ids(PantryList.sections(Self.pantry, search: "paste tomato", today: Self.today)) == ["p-paste"])
        // Best match first: the name with "tomato" ranks over a name with "tomatoes".
        #expect(ids(PantryList.sections(Self.pantry, search: "tomato", today: Self.today)).first == "p-paste")
    }

    @Test func pantrySearchMatchesTheAisleAndTheNote() {
        #expect(ids(PantryList.sections(Self.pantry, search: "spices", today: Self.today)) == ["p-cumin"])
        #expect(ids(PantryList.sections(Self.pantry, search: "stove shelf", today: Self.today)) == ["p-cumin"])
        #expect(ids(PantryList.sections(Self.pantry, search: "dairy", today: Self.today)) == ["p-butter"])
    }

    @Test func pantrySearchPutsTheBestMatchesAisleFirst() {
        // Produce comes before Pantry in aisle order, but the search is for the paste.
        let sections = PantryList.sections(Self.pantry, search: "paste", today: Self.today)
        #expect(sections.map(\.category) == ["pantry"])
        let both = PantryList.sections(Self.pantry, search: "", today: Self.today)
        #expect(both.first?.category == "produce")
    }

    // MARK: Leftovers

    @Test func leftoverSearchFindsAMisspelledReorderedName() {
        let items = [
            LeftoverItem(key: "coconut milk", name: "Coconut Milk", choice: .ask, source: .suggested),
            LeftoverItem(key: "tomato paste", name: "Tomato Paste", choice: .ask, source: .suggested),
        ]
        #expect(LeftoverItem.matching(items, search: "milk cocnut").map(\.key) == ["coconut milk"])
        #expect(LeftoverItem.matching(items, search: "toamto").map(\.key) == ["tomato paste"])
        #expect(LeftoverItem.matching(items, search: " ").count == 2)
    }

    // MARK: Pick Ingredients

    @Test func pickIngredientsFindsAMisspelledName() {
        var selection = UseIngredientsSelection()
        selection.search = "asparags"
        #expect(selection.results(in: Self.pantry, today: Self.today, timeZone: .gmt).map(\.id) == ["p-asparagus"])
        selection.search = "paste toamto"
        #expect(selection.results(in: Self.pantry, today: Self.today, timeZone: .gmt).map(\.id) == ["p-paste"])
    }

    @Test func pickIngredientsMatchesTheAisle() {
        var selection = UseIngredientsSelection()
        selection.search = "produce"
        #expect(selection.results(in: Self.pantry, today: Self.today, timeZone: .gmt).map(\.id) == ["p-asparagus"])
    }

    // MARK: Time zone

    @Test @MainActor func timeZoneFindsAReorderedCity() {
        #expect(TimeZonePicker.results(for: "york new").first == "America/New_York")
        #expect(TimeZonePicker.results(for: "denvr").first == "America/Denver")
        #expect(TimeZonePicker.results(for: "").count == TimeZone.knownTimeZoneIdentifiers.count)
    }

    @Test @MainActor func timeZoneMatchesTheRegion() {
        #expect(TimeZonePicker.results(for: "america phoenix") == ["America/Phoenix"])
    }

    // MARK: Cuisine

    private static let cuisines = [
        AutopilotOption(value: "italian", label: "Italian", description: "Pasta, risotto, pizza", recipeCount: 4),
        AutopilotOption(value: "mexican", label: "Mexican", description: "Tacos, enchiladas", recipeCount: 3),
        AutopilotOption(value: "thai", label: "Thai", description: nil, recipeCount: 1),
    ]

    @Test func cuisineFindsAMisspelledName() {
        #expect(RecipeCuisines.filter(Self.cuisines, query: "itlian").map(\.value) == ["italian"])
    }

    @Test func cuisineMatchesTheDescription() {
        #expect(RecipeCuisines.filter(Self.cuisines, query: "tacos").map(\.value) == ["mexican"])
    }

    // MARK: Request a store

    private static let stores = [
        ShoppingCatalogItem(key: "walmart", name: "Walmart", kind: .grocer, status: .available),
        ShoppingCatalogItem(
            key: "kroger", name: "Kroger", kind: .grocer, status: .available, aliases: ["King Soopers", "Fry's"]),
        ShoppingCatalogItem(key: "traderjoes", name: "Trader Joe's", kind: .grocer, status: .unsupported),
    ]

    @Test func storeFindsAMisspelledName() {
        #expect(ShoppingCatalogItem.search(Self.stores, for: "walmrat").map(\.key) == ["walmart"])
        #expect(ShoppingCatalogItem.search(Self.stores, for: "joes trader").map(\.key) == ["traderjoes"])
    }

    @Test func storeMatchesAnAlias() {
        #expect(ShoppingCatalogItem.search(Self.stores, for: "soopers king").map(\.key) == ["kroger"])
        #expect(ShoppingCatalogItem.search(Self.stores, for: "frys").map(\.key) == ["kroger"])
    }

    // MARK: Shop: "Same as" picker

    @Test func sameItemPickerFindsAMisspelledReorderedName() {
        let choices = [
            SameItemChoice(key: "i-rwv", name: "Rice Wine Vinegar", source: .pastWeek),
            SameItemChoice(key: "i-garlic", name: "Garlic", source: .thisWeek),
        ]
        #expect(SameItemChoice.filter(choices, by: "vinegr rice").map(\.key) == ["i-rwv"])
    }

    // MARK: The matcher

    @Test func twoSwappedLettersAreOneTypo() {
        #expect(FuzzySearch.score("toamto", against: "tomato") == 1)
        #expect(FuzzySearch.score("walmrat", against: "walmart") == 1)
        #expect(FuzzySearch.editDistance(Array("ab"), Array("ba"), limit: 2) == 1)
    }
}
