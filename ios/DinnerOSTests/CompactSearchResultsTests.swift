import Testing

@testable import DinnerOS

/// Search results are short rows (Merrill, build 128): a full card showed one result at a time.
struct CompactSearchResultsTests {
    @Test func aTypedSearchShowsRowsWithOrWithoutTheKeyboard() {
        #expect(AllMealsLayout.showsSearchRows(isSearching: false, isKeyboardUp: false, hasQuery: true))
        #expect(AllMealsLayout.showsSearchRows(isSearching: true, isKeyboardUp: false, hasQuery: true))
        #expect(!AllMealsLayout.showsSearchRows(isSearching: false, isKeyboardUp: false, hasQuery: false))
    }

    @Test func theMenuHidesTheTitleAndChipsWhileSearching() {
        // The Menu's field sits above All Meals, so results start right under it.
        #expect(!AllMealsLayout.showsHeader(hasQuery: true, showsSearch: false))
        #expect(AllMealsLayout.showsHeader(hasQuery: false, showsSearch: false))
        // A section with its own search chip keeps its chips.
        #expect(AllMealsLayout.showsHeader(hasQuery: true, showsSearch: true))
    }

    @Test func theMenuHidesEverythingAboveAllMealsWhileSearching() {
        var query = MenuRecipeQuery()
        #expect(!MenuEntryPoints.isSearchingMeals(query))
        query.search = "  "
        #expect(!MenuEntryPoints.isSearchingMeals(query))
        query.search = "one pot italian"
        #expect(MenuEntryPoints.isSearchingMeals(query))
    }

    @Test func aRowShowsTheRatingOnlyWhenSomeoneRatedIt() {
        #expect(MenuFormat.searchRowRating(.unrated) == nil)
        #expect(MenuFormat.searchRowRating(HouseholdRating(average: 4.5, count: 2)) == "4.5")
        #expect(MenuFormat.searchRowRating(HouseholdRating(average: 4, count: 1)) == "4.0")
        #expect(MenuFormat.searchRowRating(HouseholdRating(average: nil, count: 3)) == nil)
    }
}

/// The meal search's own Done (Hark's build 136 review, items 3 and 6): only while the search has
/// the keyboard, never for another field's keyboard over the Menu, and never once it's put away.
struct MenuSearchDoneTests {
    @Test func doneShowsOnlyWhileTheSearchHasTheKeyboard() {
        #expect(MenuSearchDone.shows(focused: true, keyboardUp: true))
        #expect(!MenuSearchDone.shows(focused: false, keyboardUp: true))
        #expect(!MenuSearchDone.shows(focused: true, keyboardUp: false))
        #expect(!MenuSearchDone.shows(focused: false, keyboardUp: false))
        #expect(MenuSearchDone.identifier == "MenuSearchDone")
    }
}
