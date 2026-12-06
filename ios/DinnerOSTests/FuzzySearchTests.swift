import Testing

@testable import DinnerOS

/// The shared search matcher: word order, punctuation and accents, typos, prefixes, other
/// fields, ranking, and no match.
struct FuzzySearchTests {
    private struct Item: Equatable {
        let name: String
        var other: [String] = []
    }

    private static let library: [Item] = [
        Item(name: "Lemon-Herb Chicken", other: ["chicken, lemon, thyme", "mediterranean", "quick"]),
        Item(name: "Shepherd's Pie", other: ["lamb, potatoes, peas", "british"]),
        Item(name: "Liège Waffles", other: ["flour, pearl sugar", "belgian", "breakfast"]),
        Item(name: "Beef Tacos", other: ["ground beef, tortillas", "mexican"]),
        Item(name: "Spaghetti Carbonara", other: ["pasta, eggs, guanciale", "italian"]),
        Item(name: "Asparagus Risotto", other: ["arborio rice, asparagus", "italian", "vegetarian"]),
        Item(name: "Tomato Soup", other: ["tomatoes, basil, chicken stock"]),
    ]

    private func search(_ query: String) -> [String] {
        FuzzySearchIndex(Self.library, name: \.name, other: \.other).search(query).map(\.name)
    }

    @Test func wordsInAnyOrder() {
        #expect(search("chicken lemon").first == "Lemon-Herb Chicken")
        #expect(search("lemon chicken").first == "Lemon-Herb Chicken")
    }

    @Test func punctuationAndAccents() {
        #expect(search("liege") == ["Liège Waffles"])
        #expect(search("LIÈGE waffles") == ["Liège Waffles"])
        #expect(search("shepherds pie") == ["Shepherd's Pie"])
        #expect(search("shepherd’s") == ["Shepherd's Pie"])
        #expect(search("lemon herb chicken") == ["Lemon-Herb Chicken"])
        #expect(search("  beef,  tacos!! ") == ["Beef Tacos"])
    }

    @Test func oneTypoForMidLengthWords() {
        #expect(search("chiken").first == "Lemon-Herb Chicken")
        #expect(search("takos") == ["Beef Tacos"])
        // Two typos in a 6 letter word are too many.
        #expect(search("chkcen").isEmpty)
    }

    @Test func twoTyposForLongWords() {
        #expect(search("spagetti") == ["Spaghetti Carbonara"])
        #expect(search("asparagsu") == ["Asparagus Risotto"])
        #expect(search("carbonaar") == ["Spaghetti Carbonara"])
    }

    @Test func noTyposForShortWords() {
        #expect(search("pie") == ["Shepherd's Pie"])
        #expect(search("pye").isEmpty)
    }

    @Test func prefixesAndPartialWords() {
        #expect(search("spag") == ["Spaghetti Carbonara"])
        #expect(search("risot") == ["Asparagus Risotto"])
        #expect(search("bonara") == ["Spaghetti Carbonara"])
    }

    @Test func matchesIngredientsCuisineAndTags() {
        #expect(search("guanciale") == ["Spaghetti Carbonara"])
        #expect(search("mexican") == ["Beef Tacos"])
        #expect(search("vegetarian") == ["Asparagus Risotto"])
        #expect(search("italian rice") == ["Asparagus Risotto"])
    }

    @Test func nameMatchesRankFirst() {
        // Tomato Soup has chicken stock; Lemon-Herb Chicken has chicken in its name.
        #expect(search("chicken") == ["Lemon-Herb Chicken", "Tomato Soup"])
        #expect(search("tomato") == ["Tomato Soup"])
    }

    @Test func everyWordMustMatch() {
        #expect(search("chicken waffles").isEmpty)
        #expect(search("zzzz").isEmpty)
    }

    @Test func emptyQueryKeepsEverythingInOrder() {
        #expect(search("") == Self.library.map(\.name))
        #expect(search("   ") == Self.library.map(\.name))
    }

    @Test func typoAllowanceByLength() {
        #expect(FuzzySearch.allowedEdits(forLength: 3) == 0)
        #expect(FuzzySearch.allowedEdits(forLength: 4) == 1)
        #expect(FuzzySearch.allowedEdits(forLength: 7) == 1)
        #expect(FuzzySearch.allowedEdits(forLength: 8) == 2)
    }

    @Test func companionsMatchWhatTheyGoWith() {
        let companions = [
            Companion(id: "1", name: "Chips and salsa", cuisines: ["mexican"], summary: "Goes with Mexican"),
            Companion(id: "2", name: "Garlic Bread", mealCategories: ["pasta"], summary: "Goes with pasta meals"),
        ]
        let index = FuzzySearchIndex(companions: companions)
        #expect(index.search("garlc").map(\.id) == ["2"])
        #expect(index.search("mexican").map(\.id) == ["1"])
        #expect(index.search("salsa chips").map(\.id) == ["1"])
    }
}
