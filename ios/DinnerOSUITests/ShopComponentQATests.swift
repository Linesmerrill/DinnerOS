import XCTest

/// Skipping every item of a component means the household has them, not that it skips the dish
/// (Merrill, Nov 22: Milk skipped, and Shop said "Not making this" over the Cream Sauce Base).
/// The sauce stays made on Shop, on the recipe page and on the cooking screen.
final class ShopComponentQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private let recipe = "Creamy Penne"
    private let sauce = "Cream Sauce Base"

    @MainActor
    func testSkippingEveryPartOfASauceStillMakesIt() throws {
        let name = recipe
        let sauce = sauce
        // Cream Sauce Base is made from butter, flour and milk by default, so it shows on Shop as
        // a component. Butter and flour are had this week through the API; Milk through Shop.
        let own = try ownHousehold("component") { own in
            try await own.shopAtWalmart()
            let id = try await own.addRecipe(
                name,
                ingredients: [("Penne", "6", "oz"), (sauce, "2", "tbsp")],
                steps: [
                    "Boil the penne until tender.", "Stir the cream sauce base into the pan until thick.",
                    "Toss the penne in the sauce.",
                ])
            try await own.plan(id, weeksAhead: 0)
            let parts = try await own.groceryItems(weeksAhead: 0).filter { $0.component == sauce }
            XCTAssertEqual(parts.count, 3, "Cream Sauce Base isn’t made from three items: \(parts)")
            for part in parts where part.name != "Milk" {
                try await own.haveThisWeek(key: part.key, name: part.name, weeksAhead: 0)
            }
        }
        let app = launchSignedIn(as: own)
        app.buttons["Shop"].firstMatch.tap()

        let header = app.descendants(matching: .any)["shop.component.\(sauce)"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 30), "No \(sauce) on Shop")
        // A household with a store: Send List near the top, in view with no scrolling (Merrill
        // looked for it in build 123 and couldn't find it under the list).
        let withStore = "Shop › Send List with a store"
        sleep(1)
        let sendListProblems = ShopQAChecks.checkSendListInView(app, screen: withStore)
        XCTAssertTrue(sendListProblems.isEmpty, sendListProblems.joined(separator: "\n"))
        snap(app, "\(withStore) (\(mode))")
        let milkOptions = app.buttons["Remove Milk"].firstMatch
        reveal(milkOptions, in: app)
        // On the small iPhone one swipe carried Milk's button up under Shop's pinned week header
        // (y 64 of 667), where the tap missed it and no menu opened (build 131 and 132 matrix):
        // brought back down into the open list first.
        for _ in 0..<3 where milkOptions.exists && milkOptions.frame.minY < app.frame.height * 0.25 {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: app.frame.height * 0.2)))
            sleep(1)
        }
        XCTAssertTrue(milkOptions.waitForExistence(timeout: 10), "No Remove for Milk")
        milkOptions.tap()
        let have = app.buttons["Have It This Week"].firstMatch
        XCTAssertTrue(have.waitForExistence(timeout: 5), "No Have It This Week for Milk")
        have.tap()

        // Every part is skipped now, and the sauce is still made: nothing to buy.
        let nothing = NSPredicate(format: "label CONTAINS 'Nothing to buy'")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: nothing, evaluatedWith: header)], timeout: 20), .completed,
            "\(sauce) doesn’t say Nothing to buy: \(header.label)")
        XCTAssertFalse(header.label.contains("Not making this"), "Skipping every part said Not making this")
        XCTAssertFalse(
            app.buttons["Make \(sauce) Again"].exists, "Skipping every part offered to make the sauce again")
        reveal(header, in: app)
        // The meal's name whole under the week bar, with its sauce under it: revealing the sauce
        // alone left "Creamy Penne" resting half under the bar (Hark's build 122 round 5, item 9).
        showMealName(above: header, in: app)
        sleep(1)
        XCTAssertTrue(header.isHittable, "\(sauce) went off screen bringing \(name) into view")
        snap(app, "Shop › Sauce with every item had (\(mode))")

        // The recipe page and the cooking screen still make it.
        app.buttons.matching(NSPredicate(format: "label == 'Menu'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Week Menu"].waitForExistence(timeout: 10), "The Menu tab didn’t open")
        open(name, in: app)
        let start = app.buttons["Start Cooking"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 15), "\(name) didn’t open")
        XCTAssertFalse(
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Not making this'")).firstMatch.exists,
            "The recipe page says Not making this")
        start.tap()
        let welcome = app.staticTexts["Welcome to Cooking with DinnerOS"]
        if welcome.waitForExistence(timeout: 4) {
            app.buttons["Skip"].firstMatch.tap()
            _ = waitGone(welcome, timeout: 5)
        }
        XCTAssertTrue(openedCooking(name, in: app), "Start Cooking didn’t open \(name)")
        let steps =
            app.segmentedControls.buttons["Steps"].firstMatch.exists
            ? app.segmentedControls.buttons["Steps"].firstMatch : app.buttons["Steps"].firstMatch
        if steps.exists, steps.isHittable { steps.tap() }
        let sauceStep = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] 'cream sauce base' OR label CONTAINS[c] 'butter'"))
            .firstMatch
        XCTAssertTrue(sauceStep.waitForExistence(timeout: 10), "The sauce’s step isn’t in the cooking steps")
        XCTAssertFalse(
            app.staticTexts["Nothing to do here. You skip everything in this step."].exists,
            "A cooking step says it’s skipped")
        XCTAssertFalse(
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Not making this'")).firstMatch.exists,
            "The cooking screen says Not making this")
        app.terminate()
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    /// Scrolls back in short steps until the meal's name sits whole below the week bar, as long
    /// as the sauce's header stays on screen above the bottom bars.
    @MainActor
    private func showMealName(above header: XCUIElement, in app: XCUIApplication) {
        let meal = app.staticTexts[recipe].firstMatch
        let bar = app.staticTexts["This Week"].firstMatch
        guard bar.exists else { return }
        // Past the bar's own padding and the fade under it (`DS.Size.edgeFade`), so the name
        // is whole and at full strength.
        func barEdge() -> CGFloat { bar.frame.maxY + 48 }
        for _ in 0..<6 {
            if meal.exists, !meal.frame.isEmpty, meal.frame.minY >= barEdge() { return }
            // Stop before the sauce's header would drop under Open in Walmart and the tab bar.
            guard header.frame.maxY < app.frame.minY + app.frame.height * 0.6 else { return }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
            sleep(1)
        }
    }

    @MainActor
    private func open(_ recipe: String, in app: XCUIApplication) {
        let field = app.textFields["Search meals"].firstMatch
        if !field.exists {
            let search = app.buttons["Search meals"].firstMatch
            reveal(search, in: app, maxSwipes: 12)
            search.tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 5), "No meal search")
        field.tap()
        field.typeText(recipe)
        let done = app.buttons["MenuSearchDone"].firstMatch
        if done.waitForExistence(timeout: 2) { done.tap() }
        let cards = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", recipe))
        var card: XCUIElement?
        for _ in 0..<12 where card == nil {
            card = cards.allElementsBoundByIndex.first { $0.isHittable }
            if card == nil { sleep(1) }
        }
        guard let card else {
            XCTFail("\(recipe) isn’t in All Meals")
            return
        }
        card.tap()
    }
}
