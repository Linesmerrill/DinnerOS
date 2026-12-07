import Foundation

/// Buy it or make it yourself, for one sauce, paste or blend in a meal (Merrill, Dec 6). The
/// server buys anything that can be bought by default; this flips one ingredient.
nonisolated enum SpecialtyBuyOrMake {
    /// The specialty ingredient a recipe line names, by its name or another name it goes by.
    static func specialty(named name: String, in items: [SpecialtyIngredient]) -> SpecialtyIngredient? {
        let key = normalized(name)
        guard !key.isEmpty else { return nil }
        return items.first { item in
            !item.retired && ([item.name] + item.aliases).contains { normalized($0) == key }
        }
    }

    /// Whether the household makes it: a batch, or a mix of store ingredients, is in force.
    static func isMade(_ item: SpecialtyIngredient) -> Bool {
        guard let choice = item.choice else { return false }
        return choice.type != .asIs
    }

    /// The option "Make It Yourself" picks: the house-made batch, else the default mix of
    /// store ingredients, else the first option. `nil` when there's nothing to make.
    static func makeOptionID(_ item: SpecialtyIngredient) -> String? {
        if let batch = item.options.first(where: { $0.type == .houseMadeBatch }) { return batch.id }
        if let mix = item.options.first(where: { $0.id == item.defaultOptionID }) { return mix.id }
        return item.options.first?.id
    }

    private static func normalized(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
