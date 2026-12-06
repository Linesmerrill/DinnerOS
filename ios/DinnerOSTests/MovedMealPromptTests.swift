import Foundation
import Testing

@testable import DinnerOS

/// A meal moved from a week whose groceries were bought asks on Shop "Already bought these last
/// week?" (Merrill, Dec 6). "Yes, I have them" marks that meal's lines Have It for this week, that
/// meal only; "No" keeps them and hides the question.
struct MovedMealPromptTests {
    private let week = ISOWeek("2026-W50")!

    private func with(_ json: String, _ fields: String) -> String {
        String(json.dropLast()) + "," + fields + "}"
    }

    private func share(_ recipeID: String, _ name: String) -> String {
        #"""
        {"recipeId":"\#(recipeID)","recipeName":"\#(name)","amounts":[],"quantityText":"",
         "unquantified":false,"combined":false,"extra":false,"component":null}
        """#
    }

    private let meals = #"""
        "meals":[{"recipeId":"r-stirfry","recipeName":"Szechuan Pork Noodle Stir-Fry","imageUrl":null,
                  "isAddon":false,"day":"mon","movedFromBoughtWeek":"2026-W49"},
                 {"recipeId":"r-soup","recipeName":"Chicken Noodle Soup","imageUrl":null,"isAddon":false,"day":"tue"}]
        """#

    private func line(id: String, key: String, name: String, shares: [String]) -> String {
        with(
            ShoppingFixtures.lineJSON(
                id: id, key: key, name: name, category: "produce", quantityText: "", productID: "1000\(id)",
                displayName: name, size: nil, computed: 1),
            #""shares":[\#(shares.joined(separator: ","))]"#)
    }

    private func layout() throws -> ShopMealLayout {
        // Carrots in both meals, pork in the stir-fry only, and its noodles already had.
        let had = with(
            ShoppingFixtures.excludedJSON(
                key: "i-noodles", name: "Udon Noodles", reason: "skipped", text: "Already have",
                groceryStatus: "skipped"),
            #""skipScope":"week","shares":[\#(share("r-stirfry", "Szechuan Pork Noodle Stir-Fry"))]"#)
        let lines = [
            line(
                id: "l1", key: "i-carrots", name: "Carrots",
                shares: [share("r-stirfry", "Szechuan Pork Noodle Stir-Fry"), share("r-soup", "Chicken Noodle Soup")]),
            line(
                id: "l2", key: "i-pork", name: "Ground Pork",
                shares: [share("r-stirfry", "Szechuan Pork Noodle Stir-Fry")]),
        ]
        let json =
            "{" + ShoppingFixtures.proposalFields(lines: lines, excluded: [had], links: []) + "," + meals + "}"
        return ShopMealLayout(proposal: try JSONDecoder().decode(ShoppingProposal.self, from: Data(json.utf8)))
    }

    private func group(_ layout: ShopMealLayout, _ recipeID: String) throws -> ShopMealLayout.Group {
        try #require(layout.groups.first { $0.meal?.recipeID == recipeID })
    }

    @Test func theMealsMarkDecodesAndOlderServersSendNone() throws {
        let layout = try layout()
        #expect(try group(layout, "r-stirfry").meal?.movedFromBoughtWeek == "2026-W49")
        #expect(try group(layout, "r-soup").meal?.movedFromBoughtWeek == nil)
    }

    /// Yes marks each of the stir-fry's lines still to buy as had this week, for the stir-fry
    /// only: the soup still buys its carrots, and the noodles already had aren't sent again.
    @Test func yesMarksThatMealsLinesHadThisWeek() throws {
        let stirFry = try group(try layout(), "r-stirfry")
        let requests = MovedMealPrompt.haveRequests(for: stirFry, week: week)
        #expect(requests.map(\.ingredientKey).sorted() == ["i-carrots", "i-pork"])
        for request in requests {
            #expect(request.scope == .week)
            #expect(request.week == "2026-W50")
            #expect(request.recipeID == "r-stirfry")
            #expect(request.reason == "have")
        }
        #expect(
            requests.first { $0.ingredientKey == "i-carrots" }
                == .haveThisWeek(ingredientKey: "i-carrots", name: "Carrots", recipeID: "r-stirfry", week: week))
    }

    @Test func onlyTheMovedMealAsks() throws {
        let layout = try layout()
        #expect(MovedMealPrompt.shows(for: try group(layout, "r-stirfry"), declined: [], householdID: "h1", week: week))
        #expect(!MovedMealPrompt.shows(for: try group(layout, "r-soup"), declined: [], householdID: "h1", week: week))
    }

    /// No hides it for that meal and week, and only there.
    @Test func noHidesTheQuestionForThatMealAndWeek() throws {
        let stirFry = try group(try layout(), "r-stirfry")
        let suite = "MovedMealPromptTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let declines = MovedMealDeclines(defaults: defaults)
        declines.decline(MovedMealPrompt.declineKey(householdID: "h1", week: week, recipeID: "r-stirfry"))

        #expect(!MovedMealPrompt.shows(for: stirFry, declined: declines.keys, householdID: "h1", week: week))
        #expect(
            MovedMealPrompt.shows(for: stirFry, declined: declines.keys, householdID: "h1", week: week.adding(weeks: 1))
        )
        #expect(MovedMealPrompt.shows(for: stirFry, declined: declines.keys, householdID: "h2", week: week))
    }

    @Test func theQuestionNamesLastWeekOnlyWhenItWas() {
        #expect(MovedMealPrompt.question(movedFrom: "2026-W49", week: week) == "Already bought these last week?")
        #expect(
            MovedMealPrompt.question(movedFrom: "2026-W47", week: week) == "Already bought these in an earlier week?")
    }

    @Test func declinesKeepTheNewestFew() throws {
        let suite = "MovedMealPromptTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let declines = MovedMealDeclines(defaults: defaults)
        for i in 0..<(MovedMealDeclines.limit + 5) { declines.decline("k\(i)") }
        #expect(declines.keys.count == MovedMealDeclines.limit)
        #expect(!declines.keys.contains("k0"))
        #expect(declines.keys.contains("k\(MovedMealDeclines.limit + 4)"))
    }
}
