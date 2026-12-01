import Foundation
import Testing

@testable import DinnerOS

/// A shared Shop line's skip rows offer each meal its Change Product does (Hark's build 123
/// review, round 8): Salsa in the tacos and the bowls offers "Skip in Chicken Tacos" and "Skip in
/// Burrito Bowls". They say "Skip in", so no row reads like Change Product's "Just for" or "Every
/// Recipe" in the same menu (round 9: two "Every Recipe" rows under "Skip It in the Recipe").
struct ShopSkipPerMealTests {
    private func choices(forRecipe: String? = nil) throws -> ProductChangeOptions {
        let forRecipe = forRecipe.map { #"{"id":"\#($0)","name":"Chicken Tacos"}"# } ?? "null"
        let json = #"""
            {"ingredientKey":"i-salsa","recipes":[
              {"recipeId":"r-tacos","recipeName":"Chicken Tacos","key":"i-salsa@r-tacos"},
              {"recipeId":"r-bowls","recipeName":"Burrito Bowls","key":"i-salsa@r-bowls"}],
             "forRecipe":\#(forRecipe),"note":null}
            """#
        let decoded = try JSONDecoder().decode(ShoppingProductChoices.self, from: Data(json.utf8))
        return try #require(ProductChangeOptions(choices: decoded))
    }

    @Test func theMealsAreTheChangeProductMeals() throws {
        let options = try choices()
        #expect(
            options.meals
                == [
                    ProductChangeOptions.Meal(recipeID: "r-tacos", name: "Chicken Tacos"),
                    ProductChangeOptions.Meal(recipeID: "r-bowls", name: "Burrito Bowls"),
                ])
        // A meal's own line is for that meal only.
        #expect(try choices(forRecipe: "r-tacos").meals.map(\.name) == ["Chicken Tacos"])
    }

    @Test func aSharedLineSkipsForEachMeal() throws {
        var skipped: [String] = []
        var remove = ShopRemoveOptions(
            name: "Salsa", mealName: "Chicken Tacos", justThisMeal: { skipped.append("this") }, thisWeek: {},
            always: {})
        remove.skipForMeal = { skipped.append($0) }
        remove.lineMeals = try choices().meals
        let skip = remove.menuItems.drop { $0.id.hasPrefix("skip|") == false }
        #expect(skip.map(\.title) == ["Skip in Chicken Tacos", "Skip in Burrito Bowls", "Skip in Every Recipe"])
        // One group with no heading: each row says what it does.
        #expect(skip.map(\.group) == ["", nil, nil])
        skip.dropFirst().first?.action()
        #expect(skipped == ["r-bowls"])
        // Every row is its own: Skip It's "Just for" rows don't share an id with Change Product's.
        #expect(Set(skip.map(\.id)).count == skip.count)
    }

    @Test func aLineForOneMealOffersThatMeal() throws {
        var remove = ShopRemoveOptions(
            name: "Salsa", mealName: "Chicken Tacos", justThisMeal: {}, thisWeek: {}, always: {})
        remove.skipForMeal = { _ in }
        remove.lineMeals = try choices(forRecipe: "r-tacos").meals
        let skip = remove.menuItems.drop { $0.id.hasPrefix("skip|") == false }
        #expect(skip.map(\.title) == ["Skip in Chicken Tacos", "Skip in Every Recipe"])
    }

    /// With Change Product's rows in the same menu, every title shows once: no two "Every Recipe"
    /// or "Just for" rows.
    @Test func noTitleShowsTwiceBesideChangeProduct() throws {
        let options = try choices()
        var remove = ShopRemoveOptions(
            name: "Salsa", mealName: "Chicken Tacos", justThisMeal: {}, thisWeek: {}, always: {})
        remove.skipForMeal = { _ in }
        remove.lineMeals = options.meals
        remove.sameAs = {}
        let titles = options.justFor.map(\.title) + [options.everyRecipe.title] + remove.menuItems.map(\.title)
        #expect(Set(titles).count == titles.count, "\(titles)")
        #expect(!titles.contains("Skip It in the Recipe"))
    }
}
