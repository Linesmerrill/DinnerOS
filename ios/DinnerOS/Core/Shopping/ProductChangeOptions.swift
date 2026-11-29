import Foundation

/// What a Shop line's "Change Product" offers, built from the API's `productChoices`: a product
/// for one meal only ("Just for Tacos", one per meal that uses the ingredient this week), or for
/// every recipe. A meal's own product can also go back to the usual one. Pure, so the menu's
/// wording and the keys it saves under are tested without a view.
nonisolated struct ProductChangeOptions: Equatable, Sendable {
    /// One place to save a product.
    struct Option: Equatable, Sendable, Identifiable {
        let title: String
        /// The saved-product key: `<ingredientKey>@<recipeId>` for one meal, the ingredient's own
        /// key for every recipe.
        let key: String
        /// The meal, for a product chosen for it alone.
        let recipeName: String?
        /// Makes it the product every recipe uses, removing the per-meal ones.
        let everyRecipe: Bool

        var id: String { everyRecipe ? "every|\(key)" : key }
    }

    /// "Just for <meal>", one per meal, in plan order.
    let justFor: [Option]
    let everyRecipe: Option
    /// Goes back to the usual product: set on a meal's own line only.
    let usualKey: String?

    /// `nil` when the API sent no choices (an older server), so the row offers a plain Change
    /// Product as before.
    init?(choices: ShoppingProductChoices?) {
        guard let choices, !choices.recipes.isEmpty else { return nil }
        justFor = choices.recipes.map {
            Option(
                title: String(localized: "Just for \($0.recipeName)"), key: $0.key, recipeName: $0.recipeName,
                everyRecipe: false)
        }
        everyRecipe = Option(
            title: String(localized: "Every Recipe"), key: choices.ingredientKey, recipeName: nil, everyRecipe: true)
        usualKey = choices.forRecipe == nil ? nil : Self.lineKey(choices)
    }

    init(justFor: [Option], everyRecipe: Option, usualKey: String?) {
        self.justFor = justFor
        self.everyRecipe = everyRecipe
        self.usualKey = usualKey
    }

    /// The key of a meal's own line: its meal's choice.
    private static func lineKey(_ choices: ShoppingProductChoices) -> String? {
        choices.recipes.first { $0.recipeID == choices.forRecipe?.id }?.key
    }
}

/// Shop line keys. A meal's own product is a line under `<ingredientKey>@<recipeId>`; everything
/// about the ingredient itself (leaving it out, checking it off) uses the plain key.
nonisolated enum ShoppingLineKey {
    static let recipeSeparator: Character = "@"

    /// The ingredient's own key: `key` without a meal.
    static func ingredient(of key: String) -> String {
        key.split(separator: recipeSeparator, maxSplits: 1).first.map(String.init) ?? key
    }
}
