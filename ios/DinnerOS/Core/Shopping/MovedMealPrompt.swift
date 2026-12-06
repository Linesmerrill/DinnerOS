import Foundation

/// The question on a Shop meal moved from a week whose groceries were already bought (Merrill,
/// Dec 6: he moved Szechuan Pork Noodle Stir-Fry to this week, had bought its ingredients last
/// week, and Shop listed them all to buy). The API marks the meal (`GroceryMeal.movedFromBoughtWeek`);
/// "Yes, I have them" marks the meal's lines Have It for this week, that meal only, and "No"
/// hides the question for that meal and week on this phone.
nonisolated enum MovedMealPrompt {
    /// The question, naming the week the meal came from when it's the one before.
    static func question(movedFrom: String, week: ISOWeek) -> String {
        if ISOWeek(movedFrom) == week.previous {
            return String(localized: "Already bought these last week?")
        }
        return String(localized: "Already bought these in an earlier week?")
    }

    /// Whether `group` asks: its meal was moved from a bought week, it still has something to buy,
    /// and nobody said No here.
    static func shows(for group: ShopMealLayout.Group, declined: Set<String>, householdID: String?, week: ISOWeek)
        -> Bool
    {
        guard let meal = group.meal, meal.movedFromBoughtWeek != nil else { return false }
        if declined.contains(declineKey(householdID: householdID, week: week, recipeID: meal.recipeID)) {
            return false
        }
        return !haveRequests(for: group, week: week).isEmpty
    }

    /// "Yes, I have them": Have It This Week for each of the meal's lines still to buy, for that
    /// meal only (the week's other meals that use the same item still buy theirs). Lines already
    /// left out, pairings, items added by hand, and lines made for several meals together are
    /// left as they are.
    static func haveRequests(for group: ShopMealLayout.Group, week: ISOWeek) -> [GrocerySkipRequest] {
        guard let meal = group.meal else { return [] }
        var seen: Set<String> = []
        var requests: [GrocerySkipRequest] = []
        for row in group.rows + group.components.flatMap(\.rows) {
            guard !row.isLeftOut, !row.isAdded, row.recipeID == meal.recipeID,
                seen.insert(row.ingredientKey).inserted
            else { continue }
            requests.append(
                .haveThisWeek(ingredientKey: row.ingredientKey, name: row.name, recipeID: meal.recipeID, week: week))
        }
        return requests
    }

    /// What "No" remembers: this household's meal in this week.
    static func declineKey(householdID: String?, week: ISOWeek, recipeID: String) -> String {
        "\(householdID ?? "")|\(week.description)|\(recipeID)"
    }
}

/// The meals whose "Already bought these?" got a No, kept on this phone so the question doesn't
/// come back each time Shop opens. A few dozen keys at most; the oldest go first.
nonisolated struct MovedMealDeclines {
    static let defaultsKey = "shop.movedMealDeclines"
    static let limit = 60

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var keys: Set<String> { Set(defaults.stringArray(forKey: Self.defaultsKey) ?? []) }

    func decline(_ key: String) {
        var list = defaults.stringArray(forKey: Self.defaultsKey) ?? []
        guard !list.contains(key) else { return }
        list.append(key)
        defaults.set(Array(list.suffix(Self.limit)), forKey: Self.defaultsKey)
    }
}
