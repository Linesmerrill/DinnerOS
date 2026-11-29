import SwiftUI

/// The Change Product rows of a Shop line's menu, like Skip It in the Recipe: a product for one
/// meal ("Just for Tacos"), or for every recipe, with a checkmark on the one the line buys. A
/// meal's own product can go back to the usual one. Rows for the line's opaque menu card
/// (`DSMenuPopover`): the system menu is glass, and the green Open in Walmart button showed
/// through it so a row looked selected (Hark's build 123 review).
enum ProductChangeMenu {
    static func items(
        _ options: ProductChangeOptions, choose: @escaping (ProductChangeOptions.Option) -> Void,
        useUsual: (() -> Void)?
    ) -> [DSMenuItem] {
        var items: [DSMenuItem] = options.justFor.map { option in
            DSMenuItem(
                title: option.title, systemImage: "fork.knife", isChecked: option.isActive,
                identity: "change|\(option.id)"
            ) { choose(option) }
        }
        items.append(
            DSMenuItem(
                title: options.everyRecipe.title, systemImage: "arrow.triangle.2.circlepath",
                isChecked: options.everyRecipe.isActive, identity: "change|\(options.everyRecipe.id)"
            ) { choose(options.everyRecipe) })
        if options.usualKey != nil, let useUsual {
            items.append(
                DSMenuItem(
                    title: String(localized: "Use the Usual Product"), systemImage: "arrow.uturn.backward",
                    identity: "change|usual", action: useUsual))
        }
        items[0].group = String(localized: "Change Product")
        return items
    }
}
