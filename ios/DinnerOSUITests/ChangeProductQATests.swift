import XCTest

/// Change Product on Shop works like Skip It in the Recipe (Merrill, Nov 29): "Just for" each meal
/// that uses the item, or "Every Recipe". Salsa is in two planned meals; a product just for the
/// tacos splits the row, one under each meal with the product it buys, and Every Recipe brings it
/// back to one product for both. Products come from the app's stand-in for Walmart
/// (`QA_FAKE_WALMART`), so nothing reaches Walmart.
final class ChangeProductQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private let tacos = "Chicken Tacos"
    private let bowls = "Burrito Bowls"
    private let usual = "Hot Salsa Verde"
    private let mild = "Mild Chunky Salsa"

    @MainActor
    func testChangeProductJustForOneRecipeOrEveryRecipe() throws {
        let (tacos, bowls, usual) = (tacos, bowls, usual)
        // Tacos is planned first, so Salsa's row sits under it first.
        let own = try ownHousehold("changeproduct", recipe: "") { own in
            try await own.shopAtWalmart()
            let tacosID = try await own.addRecipe(
                tacos,
                ingredients: [("Chicken thighs", "1", "lb"), ("Salsa", "8", "oz"), ("Flour tortillas", "6", nil)],
                steps: ["Cook the chicken.", "Fill the tortillas with chicken and salsa."], cuisine: "Mexican")
            let bowlsID = try await own.addRecipe(
                bowls, ingredients: [("Jasmine rice", "1", "cup"), ("Salsa", "8", "oz"), ("Black beans", "1", "can")],
                steps: ["Cook the rice.", "Top the rice with beans and salsa."], cuisine: "Mexican")
            try await own.plan(tacosID, weeksAhead: 0)
            try await own.plan(bowlsID, weeksAhead: 0)
            let salsa = try await own.groceryItems(weeksAhead: 0).first { $0.name == "Salsa" }
            let key = try XCTUnwrap(salsa?.key, "Salsa isn’t on the grocery list")
            try await own.chooseWalmartProduct(
                key: key, productID: "900000002", name: usual, size: "16", unit: "oz")
        }
        let app = launchSignedIn(as: own, environment: ["QA_FAKE_WALMART": "1"])
        app.buttons["Shop"].firstMatch.tap()

        // One Salsa row with the usual product; the menu offers each meal and every recipe.
        let options = app.buttons.matching(NSPredicate(format: "label == 'Options for Salsa'"))
        let first = options.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 30), "No Salsa row on Shop")
        XCTAssertEqual(options.count, 1, "Salsa shows more than once before any change")
        XCTAssertTrue(
            app.descendants(matching: .any).containing(label: usual).firstMatch.exists,
            "Salsa’s row doesn’t show \(usual)")
        reveal(first, in: app)
        first.tap()
        let justTacos = app.buttons["Just for \(tacos)"].firstMatch
        XCTAssertTrue(justTacos.waitForExistence(timeout: 5), "The menu has no Just for \(tacos)")
        XCTAssertTrue(app.buttons["Just for \(bowls)"].exists, "The menu has no Just for \(bowls)")
        XCTAssertTrue(app.buttons["Every Recipe"].exists, "The menu has no Every Recipe")
        XCTAssertFalse(app.buttons["Use the Usual Product"].exists, "The usual product offers to go back to itself")
        snap(app, "Shop › Change Product menu (\(mode))")

        // Just for the tacos: the row splits, each meal with its own product.
        justTacos.tap()
        choose(mild, in: app)
        let note = app.descendants(matching: .any).containing(label: "Just for \(tacos)").firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 20), "The tacos’ row doesn’t say Just for \(tacos)")
        // The small iPhone has room for one meal's rows: the bowls' Salsa row is further down.
        for _ in 0..<4 where !waitFor(options, count: 2, timeout: 3) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(
            waitFor(options, count: 2, timeout: 5), "Salsa isn’t one row under each meal: \(options.count) rows")
        XCTAssertTrue(app.descendants(matching: .any).containing(label: mild).firstMatch.exists, "No row shows \(mild)")
        XCTAssertTrue(
            app.descendants(matching: .any).containing(label: usual).firstMatch.exists,
            "No row shows \(usual) for \(bowls)")
        // Both meals' Salsa rows on screen: the second one is the one that has to show up.
        showWhole(options.element(boundBy: 1), in: app)
        snap(app, "Shop › Salsa just for \(tacos) (\(mode))")
        // The bowls' row keeps the usual product: on a phone it's a screen further down.
        // Only where the bowls' row isn't whole already (a phone). By the bowls' heading: once the
        // tacos' row scrolls away, "the second Salsa row" is gone.
        let bowlsRow = options.element(boundBy: 1)
        let bar = app.buttons["Open in Walmart"].firstMatch
        let clear = bar.exists ? bar.frame.minY - 40 : app.frame.maxY * 0.7
        if !bowlsRow.exists || bowlsRow.frame.minY + 100 > clear {
            bringToTop(app.staticTexts[bowls].firstMatch, in: app, margin: 12)
        }
        snap(app, "Shop › Salsa for \(bowls) (\(mode))")
        for _ in 0..<3 { scrollBack(app) }

        // The tacos' own row can go back, and offers both meals and every recipe again.
        let tacosRow = options.element(boundBy: 0)
        reveal(tacosRow, in: app)
        tacosRow.tap()
        let every = app.buttons["Every Recipe"].firstMatch
        XCTAssertTrue(every.waitForExistence(timeout: 5), "The tacos’ row has no Every Recipe")
        XCTAssertTrue(app.buttons["Use the Usual Product"].exists, "The tacos’ own product can’t go back")
        XCTAssertTrue(app.buttons["Just for \(bowls)"].exists, "The tacos’ row has no Just for \(bowls)")
        snap(app, "Shop › Change Product menu on a meal’s own product (\(mode))")

        // Every Recipe: one product for both meals, one row again.
        every.tap()
        choose(mild, in: app)
        XCTAssertTrue(waitGone(note, timeout: 20), "Just for \(tacos) is still shown after Every Recipe")
        XCTAssertTrue(waitFor(options, count: 1, timeout: 10), "Salsa isn’t one row again: \(options.count) rows")
        XCTAssertFalse(
            app.descendants(matching: .any).containing(label: usual).firstMatch.exists, "\(usual) is still on the list")
        showWhole(options.firstMatch, in: app)
        snap(app, "Shop › Salsa for every recipe (\(mode))")
        app.terminate()
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    /// Picks `product` on the stand-in Walmart page and uses it; the chooser closes on its own.
    @MainActor
    private func choose(_ product: String, in app: XCUIApplication) {
        let pick = app.buttons[product].firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout: 10), "The chooser doesn’t list \(product)")
        pick.tap()
        let use = app.buttons["Use This Product for Salsa"].firstMatch
        XCTAssertTrue(use.waitForExistence(timeout: 5), "No Use This Product")
        let enabled = NSPredicate(format: "isEnabled == true")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: enabled, evaluatedWith: use)], timeout: 5), .completed,
            "Use This Product stayed off on \(product)")
        use.tap()
        XCTAssertTrue(waitGone(use, timeout: 20), "The chooser didn’t close after saving \(product)")
    }

    /// Drags the list up in short steps until `element`'s row clears the Open in Walmart bar and
    /// the fade over it, keeping the first Salsa row whole under the week bar, so the shot shows
    /// every Salsa row whole.
    @MainActor
    private func showWhole(_ element: XCUIElement, in app: XCUIApplication) {
        let first = app.buttons.matching(NSPredicate(format: "label == 'Options for Salsa'")).firstMatch
        let bar = app.buttons["Open in Walmart"].firstMatch
        let week = app.staticTexts["This Week"].firstMatch
        for _ in 0..<12 {
            guard element.exists, first.exists else { return }
            // A row runs about 100 pt below its menu button (name, product, notes, stepper).
            let bottom = bar.exists ? bar.frame.minY - 40 : app.frame.maxY * 0.7
            let top = (week.exists ? week.frame.maxY : app.frame.minY) + 30
            guard element.frame.minY + 100 > bottom, first.frame.minY - 50 > top else { return }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
            sleep(1)
        }
    }

    @MainActor
    private func waitFor(_ query: XCUIElementQuery, count: Int, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if query.count == count { return true }
            sleep(1)
        }
        return query.count == count
    }
}

extension XCUIElementQuery {
    /// Elements whose label contains `text`.
    fileprivate func containing(label text: String) -> XCUIElementQuery {
        matching(NSPredicate(format: "label CONTAINS %@", text))
    }
}
