import Foundation
import Testing

@testable import DinnerOS

/// A tap on Have It shows at once and stays through a pull to refresh (issue 16).
struct ShoppingHoldTests {
    private func with(_ json: String, _ fields: String) -> String {
        String(json.dropLast()) + "," + fields + "}"
    }

    private func share(_ recipeID: String, _ name: String) -> String {
        #"""
        {"recipeId":"\#(recipeID)","recipeName":"\#(name)","amounts":[],"quantityText":"",
         "unquantified":false,"combined":false,"extra":false,"component":null}
        """#
    }

    private func proposal() throws -> ShoppingProposal {
        func line(_ id: String, _ key: String, _ name: String, _ shares: [String]) -> String {
            with(
                ShoppingFixtures.lineJSON(
                    id: id, key: key, name: name, category: "produce", quantityText: "", productID: "1000\(id)",
                    displayName: name, size: nil, computed: 1),
                #""shares":[\#(shares.joined(separator: ","))]"#)
        }
        let lines = [
            line("l1", "i-carrots", "Carrots", [share("r-a", "Meal A"), share("r-b", "Meal B")]),
            line("l2", "i-pork", "Ground Pork", [share("r-a", "Meal A")]),
        ]
        let meals = #"""
            "meals":[{"recipeId":"r-a","recipeName":"Meal A","imageUrl":null,"isAddon":false,"day":"mon"},
                     {"recipeId":"r-b","recipeName":"Meal B","imageUrl":null,"isAddon":false,"day":"tue"}]
            """#
        let json = "{" + ShoppingFixtures.proposalFields(lines: lines, excluded: [], links: []) + "," + meals + "}"
        return try JSONDecoder().decode(ShoppingProposal.self, from: Data(json.utf8))
    }

    private func request(_ key: String, _ name: String, recipe: String?) -> GrocerySkipRequest {
        .haveThisWeek(ingredientKey: key, name: name, recipeID: recipe, week: ISOWeek("2026-W50")!)
    }

    @Test func aHoldMovesTheMealsLinesToAlreadyHaveAndKeepsTheOtherMealsPart() throws {
        let holds = [
            ShoppingHold(request("i-carrots", "Carrots", recipe: "r-a")),
            ShoppingHold(request("i-pork", "Ground Pork", recipe: "r-a")),
        ]
        let shown = try proposal().applying(holds)
        #expect(shown.lines.map(\.ingredientKey) == ["i-carrots"])
        #expect(shown.lines.first?.shares.map(\.recipeID) == ["r-b"])
        #expect(shown.leftOut.map(\.ingredientKey).sorted() == ["i-carrots", "i-pork"])
        #expect(shown.leftOut.allSatisfy { $0.text == "Already have" })

        let layout = ShopMealLayout(proposal: shown)
        let mealA = try #require(layout.groups.first { $0.meal?.recipeID == "r-a" })
        #expect(mealA.rows.allSatisfy { $0.isLeftOut })
        let mealB = try #require(layout.groups.first { $0.meal?.recipeID == "r-b" })
        #expect(mealB.rows.contains { !$0.isLeftOut })
    }

    @Test func noHoldsLeavesTheMatchAlone() throws {
        let original = try proposal()
        #expect(original.applying([]) == original)
    }
}
