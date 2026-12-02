import XCTest

/// Change Product on Shop offers the meals its skip rows do (Merrill, Nov 29): "Just for" each meal
/// that uses the item, or "Every Recipe". Salsa is in two planned meals; a product just for the
/// tacos splits the row, one under each meal with the product it buys, and Every Recipe brings it
/// back to one product for both. Products come from the app's stand-in for Walmart
/// (`QA_FAKE_WALMART`), so nothing reaches Walmart.
///
/// Hark's build 123 review: each line's menu offers only the meals it's bought for and checks the
/// choice in effect; the menu is an opaque card that fits or scrolls on every screen; and each
/// Salsa shot is about its own row, just under the week bar and whole (three more dinners after
/// the bowls give even an upright iPad's list room to scroll that far).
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
            // The rest of a real week, after the bowls, so the bowls' row can scroll to the top.
            for (name, items) in Self.restOfTheWeek {
                let id = try await own.addRecipe(
                    name, ingredients: items, steps: ["Prep everything.", "Cook and serve."], cuisine: "American")
                try await own.plan(id, weeksAhead: 0)
            }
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
        // The skip rows offer the same meals as Change Product (Hark's build 123 review), and say
        // "Skip in", so no title shows twice in the menu (round 9: two "Every Recipe" rows).
        for title in ["Just for \(tacos)", "Just for \(bowls)", "Every Recipe"] {
            XCTAssertEqual(
                app.buttons.matching(NSPredicate(format: "label == %@", title)).count, 1,
                "The menu shows \(title) twice")
        }
        for meal in [tacos, bowls, "Every Recipe"] {
            XCTAssertTrue(app.buttons["Skip in \(meal)"].exists, "The menu has no Skip in \(meal)")
        }
        XCTAssertFalse(
            app.staticTexts["Skip It in the Recipe"].exists, "The menu still says Skip It in the Recipe")
        // The usual product is every recipe's: that row is checked, and no meal's is.
        XCTAssertEqual(checked("Every Recipe", in: app).count, 1, "Every Recipe isn’t checked on the usual product")
        XCTAssertEqual(checked("Just for \(tacos)", in: app).count, 0, "Just for \(tacos) is checked on the usual")
        XCTAssertEqual(checked("Just for \(bowls)", in: app).count, 0, "Just for \(bowls) is checked on the usual")
        // Its first row, Same As Another Item… and its last row all whole, above the tab bar
        // with room to spare (Hark's build 123 review, round 8), in the shared check every menu
        // gets (`MenusFitQATests`).
        assertMenuFits(
            in: app, menu: "the usual product’s menu",
            rows: [("Same As Another Item…", app.buttons["Same As Another Item…"].firstMatch)])
        snap(app, "Shop › Change Product menu (\(mode))")

        // Just for the tacos: the row splits, each meal with its own product.
        tapInMenu(justTacos, in: app)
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
        // Each meal's shot is about its own row: just under the week bar, whole, saying what it
        // buys (Hark's build 123 review: the two shots were one picture on a large iPhone and an
        // iPad, with the tacos' row under the week bar).
        var fades: [String] = []
        for _ in 0..<6 { scrollBack(app) }
        for (product, meal) in [(mild, tacos), (usual, bowls)] {
            let row = salsaRow(buying: product, in: app)
            let screen = "Shop › Salsa \(meal == tacos ? "just for \(tacos)" : "for \(bowls)")"
            reveal(row, in: app, maxSwipes: 10)
            // Its meal's header just under the week bar, then the row whole under it, so the shot
            // says whose row it is (Hark's build 123 review, round 8).
            if let header = header(of: meal, above: row, in: app) {
                bringToTop(header, in: app, margin: 8)
                bringWhole(header, in: app)
            } else {
                bringToTop(row, in: app, margin: 12)
            }
            // A drag can carry it past the week bar (the iPad on its side): back down, whole.
            bringWhole(row, in: app)

            XCTAssertTrue(row.exists, "\(screen): its Salsa row left the screen")
            if meal == tacos {
                XCTAssertTrue(row.label.contains("Just for \(tacos)"), "The tacos’ row: \(row.label)")
            } else {
                XCTAssertFalse(row.label.contains("Just for"), "The bowls’ row says it’s just for a meal: \(row.label)")
                // The usual product, not "Every Recipe": the tacos have their own (Hark's round 9).
                XCTAssertTrue(
                    row.label.contains("Usual Product"), "The bowls’ row doesn’t say Usual Product: \(row.label)")
                XCTAssertFalse(row.label.contains("Every Recipe"), "The bowls’ row says Every Recipe: \(row.label)")
            }
            let shot = capture(app)
            fades += FadeQAChecks.checkClear(
                row, what: "\(meal)’s Salsa row", in: app, screen: screen, image: shot.image)
            if let header = header(of: meal, above: row, in: app) {
                fades += FadeQAChecks.checkClear(
                    header, what: "\(meal)’s header", in: app, screen: screen, image: shot.image)
            } else {
                fades.append("\(screen): \(meal)’s header isn’t above its Salsa row")
            }
            if let stepper = stepper(under: row, in: app) {
                fades += FadeQAChecks.checkClear(
                    stepper, what: "\(meal)’s Salsa count", in: app, screen: screen, image: shot.image)
            } else {
                fades.append("\(screen): no count under \(meal)’s Salsa row")
            }
            // Its own row is the first Salsa row on the screen, so this shot isn't the other's.
            // Below the week bar: a row scrolled up under it isn't in the picture.
            let top =
                (FadeQAChecks.covers(app) ?? []).filter { $0.frame.midY < app.frame.midY }.map(\.frame.maxY).max()
                ?? app.frame.minY
            let salsaRows = app.descendants(matching: .any).matching(
                NSPredicate(format: "label BEGINSWITH 'Salsa,'")
            ).allElementsBoundByIndex.filter {
                $0.exists && !$0.frame.isEmpty && $0.label != row.label && $0.frame.maxY > top + 4
                    && $0.frame.minY < row.frame.minY
            }
            XCTAssertTrue(
                salsaRows.isEmpty, "\(screen): another Salsa row is above \(meal)’s: \(salsaRows.map(\.label))")
            keep(shot, "\(screen) (\(mode))")
        }
        // A tall row resting half under the fade above Open in Walmart is the known Shop issue
        // (`expectKnownShopFade`, build 125): an SE rested the bowls' count under it (build 124).
        // Under a bar, or anything else, still fails.
        let underFade = fades.filter { $0.contains("rests under a fade") }
        let otherFades = fades.filter { !$0.contains("rests under a fade") }
        XCTAssertTrue(otherFades.isEmpty, otherFades.joined(separator: "\n"))
        expectKnownShopFade(underFade)
        for _ in 0..<6 { scrollBack(app) }
        // The iPhone Duo's cover screen is short: six drags left the tacos' row above the screen
        // and the bowls' row first (build 124). Back until the tacos' row is there.
        for _ in 0..<10 where !salsaRow(buying: mild, in: app).exists { scrollBack(app) }

        // The tacos' own row: just for the tacos (checked) or every recipe, never the bowls,
        // which have a row of their own; and it can go back to the usual product.
        let tacosOptions = showTacosRow(options, in: app)
        XCTAssertTrue(
            salsaRow(buying: mild, in: app).frame.minY < bowlsRowTop(in: app),
            "The first Salsa row isn’t the tacos’")
        tacosOptions.tap()
        let every = app.buttons["Every Recipe"].firstMatch
        XCTAssertTrue(every.waitForExistence(timeout: 5), "The tacos’ row has no Every Recipe")
        XCTAssertTrue(app.buttons["Use the Usual Product"].exists, "The tacos’ own product can’t go back")
        XCTAssertFalse(
            app.buttons["Just for \(bowls)"].exists, "The tacos’ row offers Just for \(bowls), which has its own row")
        XCTAssertEqual(
            checked("Just for \(tacos)", in: app).count, 1, "Just for \(tacos) isn’t checked on the tacos’ own product")
        XCTAssertEqual(checked("Every Recipe", in: app).count, 0, "Every Recipe is checked on the tacos’ own product")
        assertMenuFits(
            in: app, menu: "the tacos’ own menu",
            rows: [("Same As Another Item…", app.buttons["Same As Another Item…"].firstMatch)])
        snap(app, "Shop › Change Product menu on a meal’s own product (\(mode))")

        // Every Recipe: one product for both meals, one row again.
        tapInMenu(every, in: app)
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

    /// Three more dinners after the bowls, none with Salsa.
    private static let restOfTheWeek: [(String, [(String, String, String?)])] = [
        (
            "Sheet Pan Sausage and Peppers",
            [
                ("Italian sausage", "1", "lb"), ("Bell peppers", "3", nil), ("Yellow onion", "1", nil),
                ("Olive oil", "2", "tbsp"),
            ]
        ),
        (
            "Lemon Garlic Salmon",
            [("Salmon fillets", "4", nil), ("Lemon", "1", nil), ("Garlic", "3", "clove"), ("Asparagus", "1", "lb")]
        ),
        (
            "Mushroom Risotto",
            [
                ("Arborio rice", "1", "cup"), ("Cremini mushrooms", "8", "oz"), ("Parmesan", "2", "oz"),
                ("Vegetable broth", "4", "cup"),
            ]
        ),
    ]

    /// The Salsa row that buys `product`: its name, product and notes, read as one.
    @MainActor
    private func salsaRow(buying product: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH 'Salsa,' AND label CONTAINS %@", product)
        ).firstMatch
    }

    /// Brings the tacos' own Salsa row into the upper half of the screen, clear of the bar over
    /// the top, in short drags, and returns its Options button. On the Duo's cover screen the
    /// row rested low, a swipe carried it past the top, and `options.firstMatch` was then the
    /// bowls' row: the check read the wrong row (build 124).
    @MainActor
    private func showTacosRow(_ options: XCUIElementQuery, in app: XCUIApplication) -> XCUIElement {
        let screen = app.frame
        for _ in 0..<8 {
            let row = salsaRow(buying: mild, in: app)
            guard row.exists, !row.frame.isEmpty else {
                // Past it when the bowls' row (further down) is there; else it's further down.
                if salsaRow(buying: usual, in: app).exists {
                    scrollBack(app)
                } else {
                    MenuQAChecks.dragList(app, by: screen.height * 0.3)
                }
                sleep(1)
                continue
            }
            let top =
                (FadeQAChecks.covers(app) ?? []).filter { $0.frame.midY < screen.midY }.map(\.frame.maxY).max()
                ?? screen.minY
            let low = screen.minY + screen.height * 0.55
            if row.frame.minY < top + 8 {
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
                let distance = min(top + 40 - row.frame.minY, screen.height * 0.3)
                from.press(
                    forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .slow,
                    thenHoldForDuration: 0.4)
            } else if row.frame.minY > low {
                MenuQAChecks.dragList(app, by: min(row.frame.minY - (top + 40), screen.height * 0.3))
            } else {
                break
            }
            sleep(1)
        }
        let row = salsaRow(buying: mild, in: app)
        guard row.exists else { return options.firstMatch }
        // Its own Options button: the one level with its top.
        return options.allElementsBoundByIndex.filter { $0.exists }
            .min { abs($0.frame.minY - row.frame.minY) < abs($1.frame.minY - row.frame.minY) } ?? options.firstMatch
    }

    /// Where the bowls' Salsa row starts, or the bottom of the screen when it's further down.
    @MainActor
    private func bowlsRowTop(in app: XCUIApplication) -> CGFloat {
        let row = salsaRow(buying: usual, in: app)
        return row.exists ? row.frame.minY : app.frame.maxY
    }

    /// The package count under a row's text.
    @MainActor
    private func stepper(under row: XCUIElement, in app: XCUIApplication) -> XCUIElement? {
        let bottom = row.frame.maxY
        return app.steppers.allElementsBoundByIndex.first {
            $0.exists && $0.frame.minY > bottom - 8 && $0.frame.minY < bottom + 60
        }
    }

    /// The menu's rows titled `title` that are checked.
    @MainActor
    private func checked(_ title: String, in app: XCUIApplication) -> [XCUIElement] {
        app.buttons.matching(NSPredicate(format: "label == %@ AND selected == true", title)).allElementsBoundByIndex
    }

    /// The header of `meal`'s section nearest above `row`.
    @MainActor
    private func header(of meal: String, above row: XCUIElement, in app: XCUIApplication) -> XCUIElement? {
        guard row.exists else { return nil }
        return app.staticTexts.matching(NSPredicate(format: "label == %@", meal)).allElementsBoundByIndex
            .filter { $0.exists && !$0.frame.isEmpty && $0.frame.maxY <= row.frame.minY + 2 }
            .max { $0.frame.minY < $1.frame.minY }
    }

    /// Taps a menu row where it is drawn, once it shows inside the card
    /// (`MenuFitQAChecks.reachable`): a row scrolled out of a card keeps a frame on the screen while
    /// whatever is drawn there takes the tap.
    @MainActor
    private func tapInMenu(_ row: XCUIElement, in app: XCUIApplication) {
        if !MenuFitQAChecks.reachable(row, in: app) {
            let holders = MenuFitQAChecks.openCard(in: app).map { "\($0.viewport)" } ?? "none"
            let picture = XCTAttachment(screenshot: app.screenshot())
            picture.name = "\(row.label) not reachable"
            picture.lifetime = .keepAlways
            add(picture)
            XCTFail(
                "\(row.label) isn’t where a finger can reach it: exists \(row.exists), at \(row.frame), screen \(app.frame), menu shows \(holders)"
            )
        }
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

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
