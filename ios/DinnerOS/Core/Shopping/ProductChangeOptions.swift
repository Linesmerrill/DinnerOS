import Foundation

/// What a Shop line's "Change Product" offers, built from the API's `productChoices`: a product
/// for one meal only ("Just for Tacos"), or for every recipe. A meal's own product can also go
/// back to the usual one. Pure, so the menu's wording and the keys it saves under are tested
/// without a view.
///
/// Each line offers only the meals it's bought for, and checks the choice it is (Hark's build
/// 123 review): a meal's own line offers "Just for <that meal>" (checked) and Every Recipe; the
/// usual line offers the meals still on it and Every Recipe (checked), never a meal that has a
/// line of its own. The API sends only those meals; `ownLines` drops the others when an older
/// server sent every meal.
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
        /// The line's product is this choice's: shown with a checkmark.
        var isActive = false

        var id: String { everyRecipe ? "every|\(key)" : key }
    }

    /// A meal the line is bought for.
    struct Meal: Equatable, Sendable {
        let recipeID: String
        let name: String
    }

    /// "Just for <meal>", one per meal the line is bought for, in plan order.
    let justFor: [Option]

    /// The meals the line is bought for, in plan order: what its Skip It in the Recipe offers.
    var meals: [Meal] {
        justFor.compactMap { option in
            guard let name = option.recipeName else { return nil }
            let parts = option.key.split(separator: ShoppingLineKey.recipeSeparator, maxSplits: 1)
            return parts.count == 2 ? Meal(recipeID: String(parts[1]), name: name) : nil
        }
    }
    let everyRecipe: Option
    /// Goes back to the usual product: set on a meal's own line only.
    let usualKey: String?

    /// `nil` when the API sent no choices (an older server), so the row offers a plain Change
    /// Product as before. `ownLines` are the keys of the list's other lines, so a meal with a
    /// line of its own isn't offered on the usual line.
    init?(choices: ShoppingProductChoices?, ownLines: Set<String> = []) {
        guard let choices, !choices.recipes.isEmpty else { return nil }
        let forRecipe = choices.forRecipe?.id
        let recipes =
            forRecipe.map { id in choices.recipes.filter { $0.recipeID == id } }
            ?? choices.recipes.filter { !ownLines.contains($0.key) }
        justFor = recipes.map {
            Option(
                title: String(localized: "Just for \($0.recipeName)"), key: $0.key, recipeName: $0.recipeName,
                everyRecipe: false, isActive: forRecipe != nil)
        }
        everyRecipe = Option(
            title: String(localized: "Every Recipe"), key: choices.ingredientKey, recipeName: nil, everyRecipe: true,
            isActive: forRecipe == nil)
        usualKey = forRecipe == nil ? nil : justFor.first?.key
    }

    init(justFor: [Option], everyRecipe: Option, usualKey: String?) {
        self.justFor = justFor
        self.everyRecipe = everyRecipe
        self.usualKey = usualKey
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
