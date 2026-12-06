import Foundation

extension PantryItem {
    /// Whether it can be picked to use up: in stock and not past its date, the same rule the
    /// Pantry and the grocery list use for what's at home. Low and Out items, and anything
    /// expired or past its best-by date, aren't offered (the server drops them too).
    nonisolated func canBeUsedUp(today: Date = .now, timeZone: TimeZone = .autoupdatingCurrent) -> Bool {
        shownStatus(today: today, timeZone: timeZone) == .status(.inStock)
    }
}

/// What the "Ingredients to Use Up" sheet has picked and is searching for. Plain values, so the
/// sheet's rules (what's offered, what a search finds, the chips) are tested without a screen.
nonisolated struct UseIngredientsSelection: Equatable, Sendable {
    /// One picked item, as a removable chip at the top of the sheet.
    struct Chip: Equatable, Sendable, Identifiable {
        let id: String
        let name: String
    }

    /// Picked pantry item IDs, in the order they were picked.
    private(set) var selectedIDs: [String]
    /// What's typed in the search field.
    var search = ""
    /// Names for picks the pantry list doesn't have (yet), from the saved picks: offline with no
    /// saved pantry, the chips still say what's picked.
    private var knownNames: [String: String]

    init(saved: AutopilotUseIngredients = .empty) {
        selectedIDs = saved.pantryItemIDs
        knownNames = Dictionary(
            saved.items.map { ($0.pantryItemID, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    var maxCount: Int { AutopilotUseIngredients.maxItems }
    var isFull: Bool { selectedIDs.count >= maxCount }

    var trimmedSearch: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    func isSelected(_ id: String) -> Bool { selectedIDs.contains(id) }

    /// The pantry items that can be picked, by name.
    static func selectable(
        _ items: [PantryItem], today: Date = .now, timeZone: TimeZone = .autoupdatingCurrent
    ) -> [PantryItem] {
        items.filter { $0.canBeUsedUp(today: today, timeZone: timeZone) }
            .sorted {
                let order = $0.displayName.localizedStandardCompare($1.displayName)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    /// The rows to show: the pickable items matching the search (`FuzzySearch`: typos, any word
    /// order, aisle and other names), best match first.
    func results(
        in items: [PantryItem], today: Date = .now, timeZone: TimeZone = .autoupdatingCurrent
    ) -> [PantryItem] {
        FuzzySearchIndex(pantryItems: Self.selectable(items, today: today, timeZone: timeZone)).search(search)
    }

    /// The search when it finds nothing to pick, for "No results for “asparagus”" and Add to
    /// Pantry; `nil` while the search is empty or finds something.
    func noResultsQuery(
        in items: [PantryItem], today: Date = .now, timeZone: TimeZone = .autoupdatingCurrent
    ) -> String? {
        let query = trimmedSearch
        guard !query.isEmpty, results(in: items, today: today, timeZone: timeZone).isEmpty else { return nil }
        return query
    }

    /// The picked items as chips, in the order picked, named as the pantry has them now.
    func chips(in items: [PantryItem]) -> [Chip] {
        let byID = Dictionary(items.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        return selectedIDs.compactMap { id in
            guard let name = byID[id] ?? knownNames[id] else { return nil }
            return Chip(id: id, name: name)
        }
    }

    /// Picks an item, unless the list is full.
    mutating func select(_ item: PantryItem) {
        guard !isSelected(item.id), !isFull else { return }
        selectedIDs.append(item.id)
        knownNames[item.id] = item.displayName
    }

    mutating func remove(_ id: String) {
        selectedIDs.removeAll { $0 == id }
    }

    mutating func toggle(_ item: PantryItem) {
        if isSelected(item.id) {
            remove(item.id)
        } else {
            select(item)
        }
    }

    /// Whether Done would change what's saved: the same items in any order are the same picks.
    func differs(from saved: AutopilotUseIngredients) -> Bool {
        Set(selectedIDs) != Set(saved.pantryItemIDs)
    }
}
