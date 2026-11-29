import XCTest

/// Same As… offers past weeks' items too (Merrill, Nov 29): White Wine Vinegar on this week's
/// list can be the same as the Rice Wine Vinegar an earlier week's list had. The picker shows
/// this week's items, past weeks' and the pantry's, each saying where it's from; search finds the
/// past week's item; picking it makes this week's line that item, and later weeks buy it too.
final class ShopSameAsQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    @MainActor
    func testSameAsOffersAPastWeeksItem() throws {
        let own = try ownHousehold("same-as") { own in
            try await own.shopAtWalmart()
            let noodles = try await own.addRecipe(
                "Sesame Noodles",
                ingredients: [
                    ("Rice Wine Vinegar", "2", "tbsp"), ("Udon Noodles", "8", "oz"), ("Scallions", "3", nil),
                ],
                steps: ["Boil the noodles.", "Whisk the vinegar with the sesame oil.", "Toss with the scallions."],
                cuisine: "Japanese")
            try await own.plan(noodles, weeksAhead: -1)
            let salad = try await own.addRecipe(
                "Shallot Herb Salad",
                ingredients: [("White Wine Vinegar", "2", "tbsp"), ("Shallot", "1", nil), ("Mixed Greens", "5", "oz")],
                steps: ["Mince the shallot into the vinegar.", "Toss the greens in the dressing."])
            try await own.plan(salad, weeksAhead: 0)
            try await own.plan(salad, weeksAhead: 1)
            try await own.addToPantry("Fish Sauce", quantity: "8", unit: "oz")
            let thisWeek = try await own.groceryItems(weeksAhead: 0).map(\.name)
            XCTAssertFalse(
                thisWeek.contains("Rice Wine Vinegar"), "Rice Wine Vinegar is on this week’s list: \(thisWeek)")
        }
        let app = launchSignedIn(as: own)
        app.buttons["Shop"].firstMatch.tap()

        let options = app.buttons["Remove White Wine Vinegar"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 30), "No White Wine Vinegar on Shop")
        reveal(options, in: app)
        options.tap()
        let sameAs = app.buttons["Same as Another Item…"].firstMatch
        XCTAssertTrue(sameAs.waitForExistence(timeout: 5), "No Same as Another Item… for White Wine Vinegar")
        sameAs.tap()

        // Every kind of choice, each saying where it's from.
        let past = app.staticTexts["From a past week"].firstMatch
        XCTAssertTrue(past.waitForExistence(timeout: 20), "The picker shows nothing from a past week")
        XCTAssertTrue(
            app.staticTexts["On this week’s list"].firstMatch.exists, "The picker shows nothing from this week")
        let pantry = app.staticTexts["In your pantry"].firstMatch
        XCTAssertTrue(pantry.exists, "The picker shows nothing from the pantry")
        XCTAssertFalse(
            choice("White Wine Vinegar", in: app).exists, "The picker offers White Wine Vinegar as the same as itself")
        XCTAssertTrue(choice("Udon Noodles", in: app).exists, "Udon Noodles from last week isn’t offered")
        XCTAssertTrue(choice("Shallot", in: app).exists, "Shallot from this week isn’t offered")
        snap(app, "Shop › Same As › This week, past weeks and pantry (\(mode))")

        // Search covers past weeks.
        let search = app.searchFields.firstMatch
        // The Duo's cover screen folds search into a round button in the corner.
        if !search.waitForExistence(timeout: 3) {
            let button = app.buttons.matching(NSPredicate(format: "label == 'Search'")).allElementsBoundByIndex
                .last { $0.isHittable }
            button?.tap()
        }
        XCTAssertTrue(search.waitForExistence(timeout: 5), "The picker has no search")
        search.tap()
        search.typeText("rice wine")
        let rice = choice("Rice Wine Vinegar", in: app)
        XCTAssertTrue(rice.waitForExistence(timeout: 5), "Search didn’t find Rice Wine Vinegar")
        XCTAssertTrue(
            rice.label.contains("From a past week"),
            "Rice Wine Vinegar doesn’t say it’s from a past week: \(rice.label)")
        XCTAssertFalse(choice("Udon Noodles", in: app).exists, "Search for rice wine still shows Udon Noodles")
        snap(app, "Shop › Same As › Search finds last week’s item (\(mode))")
        rice.tap()

        // This week's line is Rice Wine Vinegar now, and says what else it's called.
        let merged = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Also called White Wine Vinegar'")).firstMatch
        XCTAssertTrue(
            merged.waitForExistence(timeout: 20), "Shop doesn’t say Rice Wine Vinegar is also White Wine Vinegar")
        XCTAssertTrue(
            app.buttons["Remove Rice Wine Vinegar"].firstMatch.waitForExistence(timeout: 5),
            "This week’s line isn’t Rice Wine Vinegar")
        XCTAssertFalse(app.buttons["Remove White Wine Vinegar"].exists, "White Wine Vinegar is still its own line")
        reveal(merged, in: app)
        snap(app, "Shop › White Wine Vinegar bought as Rice Wine Vinegar (\(mode))")

        // Later weeks buy it as Rice Wine Vinegar too.
        let nextWeek = try groceryNames(own, weeksAhead: 1)
        XCTAssertTrue(nextWeek.contains("Rice Wine Vinegar"), "Next week doesn’t buy Rice Wine Vinegar: \(nextWeek)")
        XCTAssertFalse(nextWeek.contains("White Wine Vinegar"), "Next week still buys White Wine Vinegar: \(nextWeek)")
        app.terminate()
    }

    /// A row of the picker: a button whose label starts with the item's name.
    @MainActor
    private func choice(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + ",")).firstMatch
    }

    /// The names on a week's grocery list, from the API.
    @MainActor
    private func groceryNames(_ own: QAOwnHousehold, weeksAhead: Int) throws -> [String] {
        let box = SameAsNames()
        let done = expectation(description: "The week’s grocery list")
        Task.detached {
            do {
                box.value = .success(try await own.groceryItems(weeksAhead: weeksAhead).map(\.name))
            } catch {
                box.value = .failure(error)
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        return try XCTUnwrap(box.value, "The grocery list didn’t load").get()
    }
}

private final class SameAsNames: @unchecked Sendable {
    var value: Result<[String], Error>?
}
