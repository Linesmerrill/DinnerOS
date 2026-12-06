import Foundation

/// The app's one search matcher, for every list searched on the device: recipes, meals,
/// companions, the pantry, leftovers, stores, cuisines and time zones.
///
/// Ignores case, accents and punctuation ("Liège" finds "liege", "shepherds" finds
/// "Shepherd's", "lemon herb" finds "Lemon-Herb"). Query words match in any order, as whole
/// words, prefixes or parts of words, with a typo allowed: none for words under 4 letters, 1 for
/// 4 to 7, 2 for 8 or more; two letters swapped count as one typo. Every query word must match the name or one of the other fields
/// (ingredients, cuisine, tags); items whose name matches rank first.
nonisolated enum FuzzySearch {
    /// Lowercased, accents folded, apostrophes dropped, other punctuation turned to spaces.
    static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        var out = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            switch scalar {
            case "'", "\u{2019}", "\u{2018}", "`":
                continue
            default:
                if CharacterSet.alphanumerics.contains(scalar) {
                    out.append(scalar)
                } else {
                    out.append(" ")
                }
            }
        }
        return String(out)
    }

    /// The words of `text`, normalized.
    static func tokens(_ text: String) -> [String] {
        normalize(text).split(separator: " ").map(String.init)
    }

    /// Typos allowed in a query word of `length` letters.
    static func allowedEdits(forLength length: Int) -> Int {
        switch length {
        case ..<4: 0
        case 4...7: 1
        default: 2
        }
    }

    /// How well one query word matches one item word: 4 exact, 3 prefix, 2 inside the word,
    /// 1 with a typo, `nil` for no match.
    static func score(_ word: String, against token: String) -> Int? {
        if token == word { return 4 }
        if token.hasPrefix(word) { return 3 }
        if word.count >= 3, token.contains(word) { return 2 }
        let allowed = allowedEdits(forLength: word.count)
        guard allowed > 0 else { return nil }
        let w = Array(word)
        let t = Array(token)
        if abs(t.count - w.count) <= allowed, editDistance(w, t, limit: allowed) <= allowed { return 1 }
        // A word still being typed, with a typo: "chik" for "chicken".
        if t.count > w.count, editDistance(w, Array(t.prefix(w.count)), limit: allowed) <= allowed { return 1 }
        return nil
    }

    /// Edit distance counting a swap of two neighboring letters as one typo ("toamto" for
    /// "tomato", "walmrat" for "walmart"), stopping early once every path is over `limit`.
    static func editDistance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var beforePrevious = [Int](repeating: 0, count: b.count + 1)
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            var rowMin = current[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var best = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    best = min(best, beforePrevious[j - 2] + 1)
                }
                current[j] = best
                rowMin = min(rowMin, best)
            }
            if rowMin > limit { return limit + 1 }
            (beforePrevious, previous, current) = (previous, current, beforePrevious)
        }
        return previous[b.count]
    }
}

/// Items with their words worked out once, so each keystroke only compares words.
nonisolated struct FuzzySearchIndex<Item> {
    private struct Entry {
        let item: Item
        let nameTokens: [String]
        let otherTokens: [String]
    }

    private let entries: [Entry]

    /// `name` ranks first; `other` is everything else worth finding it by: ingredients,
    /// cuisine, tags.
    init(_ items: [Item], name: (Item) -> String, other: (Item) -> [String] = { _ in [] }) {
        entries = items.map { item in
            Entry(
                item: item, nameTokens: FuzzySearch.tokens(name(item)),
                otherTokens: other(item).flatMap(FuzzySearch.tokens))
        }
    }

    var count: Int { entries.count }

    /// The items matching every word of `query`, best first. An empty query returns them all
    /// in their order.
    func search(_ query: String) -> [Item] {
        let words = Array(Set(FuzzySearch.tokens(query))).sorted()
        guard !words.isEmpty else { return entries.map(\.item) }
        var ranked: [(index: Int, allInName: Bool, score: Int, item: Item)] = []
        for (index, entry) in entries.enumerated() {
            var total = 0
            var allInName = true
            var matched = true
            for word in words {
                let inName = entry.nameTokens.compactMap { FuzzySearch.score(word, against: $0) }.max()
                if let inName {
                    total += 100 + inName
                    continue
                }
                allInName = false
                if let inOther = entry.otherTokens.compactMap({ FuzzySearch.score(word, against: $0) }).max() {
                    total += inOther
                } else {
                    matched = false
                    break
                }
            }
            if matched { ranked.append((index, allInName, total, entry.item)) }
        }
        ranked.sort { lhs, rhs in
            if lhs.allInName != rhs.allInName { return lhs.allInName }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }
        return ranked.map(\.item)
    }
}

extension FuzzySearchIndex where Item == RecipeSummary {
    /// Recipes by name, then headline (which names the main ingredients) and tags (cuisine,
    /// protein, diet).
    init(recipes: [RecipeSummary]) {
        self.init(recipes, name: \.name, other: { [$0.headline ?? ""] + $0.tags })
    }
}

extension FuzzySearchIndex where Item == MenuCard {
    init(cards: [MenuCard]) {
        self.init(cards, name: \.recipe.name, other: { [$0.recipe.headline ?? ""] + $0.recipe.tags })
    }
}

extension FuzzySearchIndex where Item == Companion {
    /// Companions by name, then what to buy, the recipe they come from, and what they go with.
    init(companions: [Companion]) {
        self.init(
            companions, name: \.name,
            other: {
                [$0.storeItem ?? "", $0.linkedRecipe?.name ?? "", $0.summary] + $0.cuisines + $0.recipes.map(\.name)
                    + $0.mealCategories
            })
    }
}

extension FuzzySearchIndex where Item == PantryItem {
    /// Pantry items by name, then the ingredient they are, their aisle, other names they go by,
    /// and their note.
    nonisolated init(pantryItems: [PantryItem]) {
        self.init(
            pantryItems, name: \.displayName,
            other: { [$0.key, PantryCategory.title($0.category), $0.note] + $0.alsoCountsAs })
    }
}
