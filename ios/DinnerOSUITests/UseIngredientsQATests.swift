import XCTest

/// "Pick Ingredients to Use Up" (Merrill, Dec 5): beside Suggested for You on next week's Menu, a
/// menu opens a sheet of the pantry's in-stock items. The expired milk isn't offered; a search
/// finds asparagus and chives, which become chips; a search with no match offers Add to Pantry,
/// whose new item comes back picked; Done saves the picks and suggests the week again, with a
/// card that says "Uses your ..." and a "Using up" line under the row.
///
/// A household of the test's own, with Plus (the development-only route) and Autopilot set up
/// through the API, so suggestions can be made.
final class UseIngredientsQATests: XCTestCase {
    private var problems: [String] = []

    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    @MainActor
    func testPickIngredientsToUseUpAndSuggestAgain() throws {
        let own = try ownHousehold("useingredients", recipe: "", name: "Our Kitchen") { own in
            let h = "households/\(own.householdID)"
            try await QAOwnHousehold.call("POST", "\(h)/plus/dev-comp", token: own.token)
            // Autopilot set up with its usual answers.
            let profile = try await QAOwnHousehold.call("GET", "\(h)/autopilot/profile", token: own.token)
            var settings: [String: Any] = [:]
            for key in ["taste", "restrictions", "schedule", "cookTime", "novelty", "equipment", "weekdayRules", "pairings"] {
                settings[key] = profile[key]
            }
            try await QAOwnHousehold.call("PUT", "\(h)/autopilot/profile", token: own.token, body: settings)
            let recipes: [(String, String, String, String)] = [
                ("Asparagus Risotto", "Asparagus", "1", "lb"), ("Chive and Cheddar Omelette", "Chives", "1", "oz"),
                ("Lemon Chicken", "Chicken breast", "1", "lb"), ("Beef Tacos", "Ground beef", "1", "lb"),
                ("Chickpea Curry", "Chickpeas", "1", "can"), ("Tomato Spaghetti", "Spaghetti", "8", "oz"),
                ("Salmon and Rice", "Salmon fillets", "2", "count"),
            ]
            for (name, ingredient, quantity, unit) in recipes {
                try await own.addRecipe(name, ingredients: [(ingredient, quantity, unit)], steps: ["Cook it all."])
            }
            try await own.addToPantry("Asparagus", quantity: "1", unit: "lb")
            try await own.addToPantry("Chives", quantity: "1", unit: "oz")
            try await own.addToPantry("Whole Milk", quantity: "4", unit: "cup", expiresOn: own.date(daysFromToday: -3))
            // Next week's suggestions, so Suggested for You shows there.
            try await QAOwnHousehold.call(
                "POST", "\(h)/autopilot/weeks/\(own.week(weeksAhead: 1))/generate", token: own.token, body: [:])
        }
        let app = launchSignedIn(as: own)
        let next = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Next Week'")).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 10), "No Next Week on the Menu")
        next.tap()

        // 1. The menu beside Suggested for You.
        let menu = app.buttons["UseIngredients.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 30), "No ingredients menu beside Suggested for You")
        reveal(menu, in: app)
        sleep(1)
        menu.tap()
        let pick = app.buttons["Pick Ingredients to Use Up"].firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout: 5), "No Pick Ingredients to Use Up in the menu")
        XCTAssertFalse(app.buttons["Clear Ingredients"].exists, "Clear Ingredients shows with nothing picked")
        snap(app, "Use up › The ingredients menu (\(mode))")
        pick.tap()

        // 2. The sheet: in-stock items only.
        let asparagus = app.buttons["UseIngredients.row.Asparagus"]
        XCTAssertTrue(asparagus.waitForExistence(timeout: 15), "Asparagus isn’t offered")
        XCTAssertTrue(app.buttons["UseIngredients.row.Chives"].exists, "Chives aren’t offered")
        XCTAssertFalse(app.buttons["UseIngredients.row.Whole Milk"].exists, "The expired milk is offered")
        snap(app, "Use up › The pantry’s in-stock items (\(mode))")

        // 3. Search and pick two.
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5), "No search field")
        search.tap()
        search.typeText("asp")
        XCTAssertTrue(waitGone(app.buttons["UseIngredients.row.Chives"]), "The search didn’t narrow the list")
        asparagus.tap()
        XCTAssertTrue(app.buttons["UseIngredients.chip.Asparagus"].waitForExistence(timeout: 5), "No Asparagus chip")
        snap(app, "Use up › Searched and picked (\(mode))")
        clear(search, in: app)
        search.typeText("chi")
        let chives = app.buttons["UseIngredients.row.Chives"]
        XCTAssertTrue(chives.waitForExistence(timeout: 5), "The search doesn’t find chives")
        chives.tap()
        XCTAssertTrue(app.buttons["UseIngredients.chip.Chives"].waitForExistence(timeout: 5), "No Chives chip")

        // 4. No match: Add to Pantry, and it comes back picked.
        clear(search, in: app)
        search.typeText("zucchini")
        let none = app.staticTexts["UseIngredients.noResults"]
        XCTAssertTrue(none.waitForExistence(timeout: 5), "No no-results line")
        XCTAssertEqual(none.label, "No results for “zucchini”")
        snap(app, "Use up › No results (\(mode))")
        app.buttons["UseIngredients.addToPantry"].tap()
        let amount = app.textFields["pantry.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 10), "Add to Pantry didn’t open")
        let name = app.textFields["pantry.name"]
        XCTAssertEqual(name.value as? String, "Zucchini", "The name isn’t filled in")
        amount.tap()
        amount.typeText("2")
        snap(app, "Use up › Add to Pantry, filled in (\(mode))")
        app.buttons["Add"].firstMatch.tap()
        XCTAssertTrue(waitGone(amount, timeout: 15), "Add to Pantry didn’t save")
        XCTAssertTrue(
            app.buttons["UseIngredients.chip.Zucchini"].waitForExistence(timeout: 10), "The new zucchini isn’t picked")
        // Adding ends the search, so Done shows again.
        XCTAssertTrue(app.buttons["UseIngredients.done"].waitForExistence(timeout: 5), "Done didn’t come back")
        sleep(1)
        snap(app, "Use up › Three picked (\(mode))")

        // 5. Done: saved, and the week is suggested again with them.
        app.buttons["UseIngredients.done"].tap()
        XCTAssertTrue(waitGone(app.buttons["UseIngredients.done"], timeout: 30), "The sheet didn’t close")
        let summary = app.descendants(matching: .any)["UseIngredients.summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 30), "No Using up line under Suggested for You")
        XCTAssertTrue(summary.label.contains("asparagus"), "The line says \(summary.label)")
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Uses your'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "No suggestion says Uses your …")
        bringWhole(card, in: app)
        snap(app, "Use up › Suggested again (\(mode))")

        // 6. Reopening shows the picks, and the menu can clear them.
        reveal(menu, in: app)
        menu.tap()
        XCTAssertTrue(app.buttons["Clear Ingredients"].waitForExistence(timeout: 5), "No Clear Ingredients")
        app.buttons["Pick Ingredients to Use Up"].firstMatch.tap()
        XCTAssertTrue(app.buttons["UseIngredients.chip.Asparagus"].waitForExistence(timeout: 10), "The picks weren’t kept")
        XCTAssertTrue(app.buttons["UseIngredients.chip.Chives"].exists, "Chives weren’t kept")
        app.buttons["UseIngredients.cancel"].tap()
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        app.terminate()
    }

    @MainActor
    private func clear(_ field: XCUIElement, in app: XCUIApplication) {
        let clearText = field.buttons["Clear text"]
        if clearText.exists {
            clearText.tap()
        } else {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12))
        }
        if !app.keyboards.firstMatch.exists { field.tap() }
    }
}
