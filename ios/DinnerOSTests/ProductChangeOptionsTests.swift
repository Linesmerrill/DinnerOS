import Foundation
import Testing

@testable import DinnerOS

/// Change Product › Just for a meal or Every Recipe: decoding the API's choices, the menu's
/// wording and keys, what the chooser saves, and how a meal's own product shows on the Shop tab.
struct ProductChangeOptionsTests {
    private let meals = #"""
        "meals":[{"recipeId":"r-tacos","recipeName":"Beef Tacos","imageUrl":null,"isAddon":false,"day":"mon"},
                 {"recipeId":"r-chili","recipeName":"Chili","imageUrl":null,"isAddon":false,"day":"thu"}]
        """#

    private func with(_ json: String, _ fields: String) -> String {
        String(json.dropLast()) + "," + fields + "}"
    }

    private func share(_ recipeID: String, _ name: String, _ quantity: String) -> String {
        #"""
        {"recipeId":"\#(recipeID)","recipeName":"\#(name)","amounts":[],"quantityText":"\#(quantity)",
         "unquantified":false,"combined":false,"extra":false,"component":null}
        """#
    }

    /// Both meals can have their own; `forRecipe` names the meal on its own line.
    private func choices(forRecipe: String? = nil) -> String {
        let forRecipe =
            forRecipe.map { id in
                #"{"id":"\#(id)","name":"\#(id == "r-tacos" ? "Beef Tacos" : "Chili")"}"#
            } ?? "null"
        let note = forRecipe == "null" ? "null" : #""Just for Beef Tacos""#
        return #"""
            "productChoices":{"ingredientKey":"i-beef","recipes":[
              {"recipeId":"r-tacos","recipeName":"Beef Tacos","key":"i-beef@r-tacos"},
              {"recipeId":"r-chili","recipeName":"Chili","key":"i-beef@r-chili"}],
             "forRecipe":\#(forRecipe),"note":\#(note)}
            """#
    }

    private func line(key: String, id: String, product: String, shares: [String], choices: String) -> String {
        with(
            ShoppingFixtures.lineJSON(
                id: id, key: key, name: "Ground Beef", category: "meat-seafood", quantityText: "12 oz",
                productID: product, displayName: "Beef \(product)", size: nil, computed: 1),
            #""shares":[\#(shares.joined(separator: ","))],\#(choices)"#)
    }

    private func proposal(_ lines: [String]) throws -> ShoppingProposal {
        let json = "{" + ShoppingFixtures.proposalFields(lines: lines, excluded: [], links: []) + "," + meals + "}"
        return try JSONDecoder().decode(ShoppingProposal.self, from: Data(json.utf8))
    }

    /// The tacos have their own product: two lines, one under each meal.
    private func splitProposal() throws -> ShoppingProposal {
        try proposal([
            line(
                key: "i-beef", id: "l1", product: "100000001", shares: [share("r-chili", "Chili", "16 oz")],
                choices: choices()),
            line(
                key: "i-beef@r-tacos", id: "l2", product: "100000031",
                shares: [share("r-tacos", "Beef Tacos", "8 oz")], choices: choices(forRecipe: "r-tacos")),
        ])
    }

    @Test func decodesTheChoicesAndBuildsTheMenu() throws {
        let proposal = try splitProposal()
        let usual = try #require(proposal.lines.first)
        let options = try #require(ProductChangeOptions(choices: usual.productChoices))
        #expect(options.justFor.map(\.title) == ["Just for Beef Tacos", "Just for Chili"])
        #expect(options.justFor.map(\.key) == ["i-beef@r-tacos", "i-beef@r-chili"])
        #expect(options.justFor.map(\.recipeName) == ["Beef Tacos", "Chili"])
        #expect(options.justFor.allSatisfy { !$0.everyRecipe })
        #expect(options.everyRecipe.title == "Every Recipe")
        #expect(options.everyRecipe.key == "i-beef")
        #expect(options.everyRecipe.everyRecipe)
        // The usual product has nothing to go back to.
        #expect(options.usualKey == nil)
        #expect(usual.productChoices?.note == nil)

        let tacos = try #require(proposal.lines.last)
        #expect(tacos.productChoices?.forRecipe?.name == "Beef Tacos")
        #expect(tacos.productChoices?.note == "Just for Beef Tacos")
        #expect(ProductChangeOptions(choices: tacos.productChoices)?.usualKey == "i-beef@r-tacos")
    }

    /// Hark's build 123 review: a meal's own line offers only that meal, checked, and Every Recipe;
    /// the usual line checks Every Recipe and never offers a meal that has a line of its own, even
    /// from a server that sent every meal.
    @Test func eachLineOffersItsOwnMealsAndChecksItsChoice() throws {
        let proposal = try splitProposal()
        let usual = try #require(proposal.lines.first)
        let tacos = try #require(proposal.lines.last)
        let lines = Set(proposal.lines.map(\.ingredientKey))

        let own = try #require(ProductChangeOptions(choices: tacos.productChoices, ownLines: lines))
        #expect(own.justFor.map(\.title) == ["Just for Beef Tacos"])
        #expect(own.justFor.map(\.isActive) == [true])
        #expect(!own.everyRecipe.isActive)
        #expect(own.usualKey == "i-beef@r-tacos")
        let ownItems = ProductChangeMenu.items(own, choose: { _ in }, useUsual: {})
        #expect(ownItems.map(\.title) == ["Just for Beef Tacos", "Every Recipe", "Use the Usual Product"])
        #expect(ownItems.map(\.isChecked) == [true, false, false])
        #expect(ownItems.first?.group == "Change Product")

        let shared = try #require(ProductChangeOptions(choices: usual.productChoices, ownLines: lines))
        #expect(shared.justFor.map(\.title) == ["Just for Chili"])
        #expect(shared.everyRecipe.isActive)
        #expect(shared.justFor.allSatisfy { !$0.isActive })
        let sharedItems = ProductChangeMenu.items(shared, choose: { _ in }, useUsual: {})
        // The usual product has nothing to go back to.
        #expect(sharedItems.map(\.title) == ["Just for Chili", "Every Recipe"])
        #expect(sharedItems.map(\.isChecked) == [false, true])
        // Different ids from Skip It in the Recipe's "Every Recipe" and "Just for" rows.
        #expect(sharedItems.allSatisfy { $0.id.hasPrefix("change|") })

        // A line no meal has its own product for offers every meal.
        let unsplit = try #require(ProductChangeOptions(choices: usual.productChoices, ownLines: ["i-beef"]))
        #expect(unsplit.justFor.map(\.title) == ["Just for Beef Tacos", "Just for Chili"])
    }

    @Test func anOlderServerOrAnAddedItemKeepsThePlainChangeProduct() throws {
        let old = try proposal([
            ShoppingFixtures.lineJSON(
                id: "l1", key: "i-beef", name: "Ground Beef", category: "meat-seafood", quantityText: "12 oz",
                productID: "100000001", displayName: "Beef", size: nil, computed: 1)
        ])
        #expect(old.lines.first?.productChoices == nil)
        #expect(ProductChangeOptions(choices: old.lines.first?.productChoices) == nil)
        let none = ShoppingProductChoices(ingredientKey: "i-beef", recipes: [])
        #expect(ProductChangeOptions(choices: none) == nil)
    }

    @Test func eachMealShowsTheProductItBuys() throws {
        let layout = ShopMealLayout(proposal: try splitProposal())
        #expect(layout.groups.map(\.title) == ["Beef Tacos", "Chili"])
        let tacos = try #require(layout.groups.first?.rows.first)
        let chili = try #require(layout.groups.last?.rows.first)
        // Two purchases, each under its own meal, neither pointing at the other.
        #expect(tacos.isPrimary && chili.isPrimary)
        #expect(tacos.alsoIn.isEmpty && chili.alsoIn.isEmpty)
        guard case .line(let tacosLine) = tacos.kind, case .line(let chiliLine) = chili.kind else {
            Issue.record("not lines")
            return
        }
        #expect(tacosLine.product.productID == "100000031")
        #expect(chiliLine.product.productID == "100000001")
        // Leaving it out or checking it off is about the ingredient, whichever product.
        #expect(tacos.ingredientKey == "i-beef")
        #expect(tacos.id != chili.id)
    }

    @Test func theChooserSavesWhereItWasOpenedFor() throws {
        let proposal = try splitProposal()
        let usual = try #require(proposal.lines.first)
        let options = try #require(ProductChangeOptions(choices: usual.productChoices))
        let url = try #require(URL(string: "https://www.walmart.com/ip/Lean-Beef-1-lb/100000031"))

        let justTacos = WalmartChooser.Item(line: usual, option: options.justFor[0])
        #expect(justTacos.ingredientKey == "i-beef@r-tacos")
        #expect(justTacos.scopeText == "Just for Beef Tacos")
        let request = try #require(
            WalmartChooser.request(for: justTacos, url: url, pageName: "Lean Beef, 1 lb", priceText: nil))
        #expect(request.recipeName == "Beef Tacos")
        #expect(!request.everyRecipe)
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any]
        #expect(body?["recipeName"] as? String == "Beef Tacos")
        #expect(body?["everyRecipe"] == nil)

        let every = WalmartChooser.Item(line: usual, option: options.everyRecipe)
        #expect(every.ingredientKey == "i-beef")
        #expect(every.scopeText == "For every recipe")
        let everyRequest = try #require(
            WalmartChooser.request(for: every, url: url, pageName: "Lean Beef, 1 lb", priceText: nil))
        let everyBody = try JSONSerialization.jsonObject(with: JSONEncoder().encode(everyRequest)) as? [String: Any]
        #expect(everyBody?["everyRecipe"] as? Bool == true)
        #expect(everyBody?["recipeName"] == nil)

        // The plain Change Product still saves under the line's own key.
        #expect(WalmartChooser.Item(line: usual).scopeText == nil)
        #expect(WalmartChooser.Item(line: usual).ingredientKey == "i-beef")
    }

    @Test func aLineKeyNamesItsIngredient() {
        #expect(ShoppingLineKey.ingredient(of: "i-beef@r-tacos") == "i-beef")
        #expect(ShoppingLineKey.ingredient(of: "name:red onion") == "name:red onion")
        #expect(ShoppingLineKey.ingredient(of: "name:red onion@66e5a1f2c3b4a5d6e7f80201") == "name:red onion")
    }

    @Test func aMealsOwnSavedProductSaysSo() throws {
        let json = #"""
            {"id":"p1","provider":"walmart","ingredientKey":"i-beef@r-tacos","ingredientId":"i-beef",
             "ingredientName":"Ground Beef","recipeId":"r-tacos","recipeName":"Beef Tacos","note":"Just for Beef Tacos",
             "productId":"100000031","productUrl":"https://www.walmart.com/ip/100000031","displayName":"Lean beef",
             "packageSize":null,"coverage":"","priceCents":null,"priceUpdatedAt":null,"priceSource":null,"check":null,
             "needsRechoosing":false,"changeRequested":false,"createdBy":"u","createdAt":"2026-11-29T10:00:00Z",
             "updatedBy":"u","updatedAt":"2026-11-29T10:00:00Z"}
            """#
        let preference = try JSONCoding.makeDecoder().decode(ShoppingPreference.self, from: Data(json.utf8))
        #expect(preference.recipeID == "r-tacos")
        #expect(preference.note == "Just for Beef Tacos")
    }
}
