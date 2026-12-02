import Foundation
import Testing

@testable import DinnerOS

/// A Shop line's Leftovers row shares the Pantry row with Always Have It (build 124): a line in
/// two meals ran past the bottom of a small iPhone and the iPhone Duo's cover screen with
/// Leftovers as a group of its own. Every choice is still in the menu.
@MainActor
struct ShopLeftoversMenuTests {
    private let leftovers = DSMenuItem.submenu(
        "Leftovers", systemImage: "takeoutbag.and.cup.and.straw", group: "",
        items: LeftoverChoice.allCases.map { DSMenuItem(title: $0.title, systemImage: $0.systemImage) {} })

    private func remove(alwaysHave: Bool) -> ShopRemoveOptions {
        var remove = ShopRemoveOptions(
            name: "Salsa", mealName: "Chicken Tacos", justThisMeal: {}, thisWeek: {}, always: {})
        remove.skipForMeal = { _ in }
        remove.lineMeals = [
            ProductChangeOptions.Meal(recipeID: "r-tacos", name: "Chicken Tacos"),
            ProductChangeOptions.Meal(recipeID: "r-bowls", name: "Burrito Bowls"),
        ]
        if alwaysHave { remove.alwaysHave = {} }
        return remove
    }

    @Test func leftoversSharesThePantryRowWithAlwaysHaveIt() throws {
        let before = remove(alwaysHave: true).menuItems
        let items = LeftoverMenu.joined(before, leftovers: leftovers)
        // No row added and no new group: the menu is no taller than before.
        #expect(items.count == before.count)
        #expect(items.filter { $0.group != nil }.count == before.filter { $0.group != nil }.count)
        #expect(!items.contains { $0.title == "Always Have It" || $0.title == "Leftovers" })
        let pantry = try #require(items.first { $0.title == "Pantry" })
        #expect(pantry.opensSubmenu == true)
        #expect(pantry.group == nil)
        #expect(
            pantry.submenu.map(\.title) == ["Always Have It", "Keep in Pantry", "Ask me", "Don’t keep"])
        // Its leftover choices sit under a Leftovers heading.
        #expect(pantry.submenu.map(\.group) == [nil, "Leftovers", nil, nil])
        // It stands where Always Have It was, under Have It This Week.
        let have = items.firstIndex { $0.title == "Have It This Week" }
        #expect(have.map { items[$0 + 1].title } == "Pantry")
        // Opened, the card shows a row back, then each choice.
        let shown = DSMenuRows.shown(items, openSubmenu: pantry.id)
        #expect(shown.map(\.title) == ["Pantry", "Always Have It", "Keep in Pantry", "Ask me", "Don’t keep"])
    }

    @Test func withoutAlwaysHaveItLeftoversJoinsAlreadyHaveIt() {
        let items = LeftoverMenu.joined(remove(alwaysHave: false).menuItems, leftovers: leftovers)
        let have = items.firstIndex { $0.title == "Have It This Week" }
        #expect(have.map { items[$0 + 1].title } == "Leftovers")
        #expect(items.first { $0.title == "Leftovers" }?.group == nil)
    }

    @Test func aMenuWithNoPantryRowsEndsWithLeftovers() {
        let items = LeftoverMenu.joined(
            [DSMenuItem(title: "Change Product", systemImage: "arrow.triangle.2.circlepath") {}], leftovers: leftovers)
        #expect(items.map(\.title) == ["Change Product", "Leftovers"])
        #expect(items.last?.group == "")
    }
}
