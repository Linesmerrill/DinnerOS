import XCTest

/// An expired pantry item counts as none at home (Merrill, the 1.0 App Store build): the Pantry
/// showed "Sour Cream, 3.5 oz, Expired" with an In Stock pill, and Shop didn't buy sour cream for
/// a meal that used it. Greek Yogurt showed In Stock beside "Past its best-by date".
///
/// Shop now buys what the week needs and says why ("Your sour cream expired."), the Pantry's
/// pill says Expired, the Out filter has it, and a search hides the freeze card at the top.
final class ExpiredPantryQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    static let sourCreamNote = "Your sour cream expired."

    @MainActor
    func testAnExpiredItemIsBoughtAndSaysExpired() throws {
        let own = try ownHousehold("expired", recipe: "") { own in
            try await own.shopAtWalmart()
            let enchiladas = try await own.addRecipe(
                "Pork Enchiladas",
                ingredients: [("Ground Pork", "10", "oz"), ("Sour Cream", "1/2", "cup"), ("Corn Tortillas", "8", nil)],
                steps: ["Brown the pork.", "Roll it in the tortillas and bake.", "Top with the sour cream."],
                cuisine: "Mexican")
            try await own.plan(enchiladas, weeksAhead: 0)
            try await own.addToPantry(
                "Sour Cream", quantity: "3.5", unit: "oz", expiresOn: own.date(daysFromToday: -3))
            // The rest of the pantry is the sweep's, so every Pantry shot shows one set of items:
            // Greek Yogurt 32 oz and Whole Milk 64 fl oz, both past their date (Hark's build 124
            // review: 16 oz here, 32 oz in the sweep's shots).
            let stocked = try await own.stockSharedPantry()
            for name in ["Greek Yogurt", "Whole Milk"] {
                XCTAssertTrue(stocked.contains(name), "The shared pantry has no \(name): \(stocked)")
            }
            // The grocery list buys sour cream and says why, from the API alone (what 1.0 reads).
            let items = try await own.groceryJSON(weeksAhead: 0)
            let sour = try XCTUnwrap(
                items.first { $0["name"] as? String == "Sour Cream" }, "Sour Cream isn’t on the grocery list")
            XCTAssertEqual(sour["status"] as? String, "toBuy", "Sour Cream isn’t to buy: \(sour)")
            XCTAssertEqual(sour["onHandText"] as? String, Self.sourCreamNote, "Sour Cream doesn’t say it expired")
            // A pack of pork to put away, so the Pantry has its freeze card.
            let porkKey = try XCTUnwrap(
                items.first { $0["name"] as? String == "Ground Pork" }?["ingredientKey"] as? String, "No Ground Pork")
            try await own.chooseWalmartProduct(
                key: porkKey, productID: "168039751", name: "Ground Pork", size: "3/2", unit: "lb")
            try await own.sendToWalmart(weeksAhead: 0)
        }
        let app = launchSignedIn(as: own)

        // Shop: Sour Cream is on the list, saying why.
        app.buttons["Shop"].firstMatch.tap()
        let line = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", Self.sourCreamNote)).firstMatch
        // The row is below the freeze and cost cards, out of a lazy list's reach until scrolled to.
        let shopCard = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Put the groceries away'")).firstMatch
        XCTAssertTrue(shopCard.waitForExistence(timeout: 30), "Shop didn’t open on the week")
        reveal(line, in: app, maxSwipes: 12)
        XCTAssertTrue(line.waitForExistence(timeout: 5), "Shop doesn’t say “\(Self.sourCreamNote)”")
        // A third of the way down, clear of the week bar: brought up under the bar, the row
        // rested behind it on the landscape iPad and the shot showed the end of the list
        // (Hark's build 123 review, round 12).
        placeInView(line, in: app)
        // The note is on Sour Cream's row: in its label, or right under its name.
        if !line.label.contains("Sour Cream") {
            let name = app.staticTexts.matching(NSPredicate(format: "label == 'Sour Cream'")).allElementsBoundByIndex
                .first { abs($0.frame.minX - line.frame.minX) < 4 && line.frame.minY >= $0.frame.maxY - 2 }
            let gap = name.map { line.frame.minY - $0.frame.maxY } ?? .infinity
            XCTAssertLessThan(gap, 24, "The expired note isn’t under Sour Cream’s name: \(line.label)")
        }
        let shop = "Shop › Expired sour cream is on the list"
        let shopShot = capture(app)
        let shopFades = FadeQAChecks.checkClear(
            line, what: "Sour Cream’s row", in: app, screen: shop, image: shopShot.image)
        XCTAssertTrue(shopFades.isEmpty, shopFades.joined(separator: "\n"))
        let shopBars = clearOfTheBars(line, in: app)
        XCTAssertNil(shopBars, "\(shop): Sour Cream’s row \(shopBars ?? "")")
        keep(shopShot, "\(shop) (\(mode))", showing: ["Sour Cream", Self.sourCreamNote])
        // No row says its name twice: Ground Pork's product line repeated "Ground Pork" in the
        // Walmart cart (Hark's build 124 review).
        let repeated = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label MATCHES %@", "^(.+), \\1(,.*)?$")).allElementsBoundByIndex
            .map(\.label)
        XCTAssertTrue(repeated.isEmpty, "\(shop): a row repeats its name: \(repeated)")

        // Pantry: Expired, not In Stock, on both.
        app.buttons["Pantry"].firstMatch.tap()
        let sourRow = row("Sour Cream", in: app)
        XCTAssertTrue(
            app.segmentedControls.buttons["Out"].firstMatch.waitForExistence(timeout: 30), "The Pantry didn’t load")
        reveal(sourRow, in: app)
        XCTAssertTrue(sourRow.waitForExistence(timeout: 10), "No Sour Cream in the Pantry")
        XCTAssertTrue(sourRow.label.contains("Expired"), "Sour Cream doesn’t say Expired: \(sourRow.label)")
        XCTAssertFalse(sourRow.label.contains("In Stock"), "Sour Cream still says In Stock: \(sourRow.label)")
        let yogurtRow = row("Greek Yogurt", in: app)
        reveal(yogurtRow, in: app)
        XCTAssertTrue(yogurtRow.waitForExistence(timeout: 5), "No Greek Yogurt in the Pantry")
        XCTAssertTrue(yogurtRow.label.contains("Expired"), "Greek Yogurt doesn’t say Expired: \(yogurtRow.label)")
        XCTAssertFalse(yogurtRow.label.contains("In Stock"), "Greek Yogurt still says In Stock: \(yogurtRow.label)")
        let milkRow = row("Whole Milk", in: app)
        reveal(milkRow, in: app)
        XCTAssertTrue(milkRow.waitForExistence(timeout: 5), "No Whole Milk in the Pantry")
        XCTAssertTrue(milkRow.label.contains("Expired"), "Whole Milk doesn’t say Expired: \(milkRow.label)")
        // One warning line for both, with its amount and no "~100% left" ring beside the Expired
        // pill (Hark's build 123 review, round 12: a full green ring, and "Past its best-by
        // date" on one row but "Expired" on the other).
        for (name, label, amount) in [
            ("Sour Cream", sourRow.label, "3.5 oz"), ("Greek Yogurt", yogurtRow.label, "32 oz"),
            // An amount on every row: Whole Milk's said nothing (Hark's build 124 review).
            ("Whole Milk", milkRow.label, "64 fl oz"),
        ] {
            XCTAssertTrue(label.contains("Past its date, "), "\(name) doesn’t say “Past its date”: \(label)")
            XCTAssertFalse(label.contains("best-by"), "\(name) still says best-by: \(label)")
            XCTAssertFalse(label.contains("% left"), "\(name) shows how much is left beside Expired: \(label)")
            XCTAssertTrue(label.contains(amount), "\(name) doesn’t show its \(amount): \(label)")
        }

        // The freeze card is at the top before a search.
        pullDown(app)
        pullDown(app)
        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Put the groceries away'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "The Pantry has no freeze card to hide")

        reveal(sourRow, in: app)
        bringWhole(sourRow, in: app)
        let pantry = "Pantry › Expired sour cream says Expired"
        let pantryShot = capture(app)
        let pantryFades = FadeQAChecks.checkClear(
            sourRow, what: "Sour Cream’s row", in: app, screen: pantry, image: pantryShot.image)
        XCTAssertTrue(pantryFades.isEmpty, pantryFades.joined(separator: "\n"))
        keep(pantryShot, "\(pantry) (\(mode))", showing: ["Sour Cream", "Expired", "Past its date"])

        // Out has both; Low has neither.
        let out = app.segmentedControls.buttons["Out"].firstMatch
        scrollToFilter(out, in: app)
        XCTAssertTrue(out.exists && out.isHittable, "The Pantry’s All, Low and Out filter is out of reach")
        out.tap()
        XCTAssertTrue(
            row("Sour Cream", in: app).waitForExistence(timeout: 5), "Out doesn’t show the expired Sour Cream")
        XCTAssertTrue(row("Greek Yogurt", in: app).exists, "Out doesn’t show the Greek Yogurt past its date")
        // The expired Whole Milk too, in the shot (Hark's build 124 review).
        let outMilk = row("Whole Milk", in: app)
        reveal(outMilk, in: app)
        XCTAssertTrue(outMilk.exists, "Out doesn’t show the Whole Milk past its date")
        keep(
            capture(app), "Pantry › Out has the expired items (\(mode))",
            showing: ["Sour Cream", "Greek Yogurt", "Whole Milk"])
        app.segmentedControls.buttons["Low"].firstMatch.tap()
        XCTAssertTrue(
            row("Sour Cream", in: app).waitForNonExistence(timeout: 5), "Low shows the expired Sour Cream")
        app.segmentedControls.buttons["All"].firstMatch.tap()
        // The whole pantry is back, so Sour Cream may be further down the list.
        let allSour = row("Sour Cream", in: app)
        if !allSour.waitForExistence(timeout: 3) { reveal(allSour, in: app) }
        XCTAssertTrue(allSour.waitForExistence(timeout: 5), "All doesn’t show Sour Cream")

        // A search hides the freeze card.
        let search = app.searchFields.firstMatch
        if !search.waitForExistence(timeout: 3) || !search.isHittable {
            // Scrolled away, or folded into a round button (the Duo's cover screen).
            pullDown(app)
            if !search.exists {
                app.buttons.matching(NSPredicate(format: "label == 'Search'")).allElementsBoundByIndex
                    .last { $0.isHittable }?.tap()
            }
        }
        XCTAssertTrue(search.waitForExistence(timeout: 5), "The Pantry has no search")
        search.tap()
        search.typeText("Sour cream")
        XCTAssertTrue(row("Sour Cream", in: app).waitForExistence(timeout: 5), "Search didn’t find Sour Cream")
        XCTAssertTrue(card.waitForNonExistence(timeout: 5), "The freeze card still shows while searching")
        XCTAssertFalse(row("Greek Yogurt", in: app).exists, "Searching sour cream still shows Greek Yogurt")
        keep(
            capture(app), "Pantry › Searching sour cream hides the freeze card (\(mode))", showing: ["Sour Cream"])
        app.terminate()
    }

    /// Drags the list until `element` sits about a third of the way down the screen, as far as
    /// the list goes.
    @MainActor
    private func placeInView(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 {
            guard element.exists else { return }
            let screen = app.frame
            let target = max(topEdge(app) + 24, screen.minY + screen.height * 0.33)
            let before = element.frame.minY
            let distance = before - target
            guard abs(distance) > 24 else { break }
            MenuQAChecks.dragList(app, by: max(min(distance, screen.height * 0.4), -screen.height * 0.4))
            sleep(1)
            if !element.exists || abs(element.frame.minY - before) < 2 { break }
        }
        let covers = (FadeQAChecks.covers(app) ?? []).map(\.frame)
        let placed = element.exists ? element.frame : .null
        print("QA-INFO: placed at \(placed), top edge \(topEdge(app)), covers \(covers)")
    }

    /// Where the list starts to show under what's pinned at the top: the bars the app reports,
    /// the navigation bar, or Shop's week bar ("This Week" and its arrows), whichever reaches
    /// lower.
    @MainActor
    private func topEdge(_ app: XCUIApplication) -> CGFloat {
        let screen = app.frame
        var edges = (FadeQAChecks.covers(app) ?? []).filter { $0.frame.midY < screen.midY }.map(\.frame.maxY)
        let nav = app.navigationBars.firstMatch
        if nav.exists, !nav.frame.isEmpty { edges.append(nav.frame.maxY) }
        let week = app.staticTexts["This Week"].firstMatch
        if week.exists, !week.frame.isEmpty, week.frame.midY < screen.midY { edges.append(week.frame.maxY) }
        return edges.max() ?? screen.minY
    }

    /// Why `element` isn't resting whole between the top bars and the bottom ones, or nil.
    @MainActor
    private func clearOfTheBars(_ element: XCUIElement, in app: XCUIApplication) -> String? {
        guard element.exists, !element.frame.isEmpty else { return "isn’t on the screen" }
        let frame = element.frame
        let screen = app.frame
        let top = topEdge(app)
        let bottoms = (FadeQAChecks.covers(app) ?? []).filter { $0.frame.midY >= screen.midY }.map(\.frame.minY)
        let bottom = bottoms.min() ?? screen.maxY
        if frame.minY < top - 1 { return "is under the top bar: \(frame), bar ends at \(top)" }
        if frame.maxY > bottom + 1 { return "is under the bottom bar or its fade: \(frame), it starts at \(bottom)" }
        return nil
    }

    /// Scrolls the Pantry back to its top, where the All, Low and Out filter sits. The test's
    /// pantry is the shared household's, long enough that `reveal`'s few swipes (half of them
    /// spent looking down) ran out short of it on an SE. Stops once the filter can be tapped, or
    /// when the page stops moving (it's at the top).
    @MainActor
    private func scrollToFilter(_ filter: XCUIElement, in app: XCUIApplication) {
        let anchor = app.buttons.matching(NSPredicate(format: "label CONTAINS ','")).firstMatch
        for _ in 0..<20 {
            if filter.exists, filter.isHittable { return }
            let before = anchor.exists ? anchor.label + "\(anchor.frame.minY)" : ""
            scrollBack(app)
            sleep(1)
            let after = anchor.exists ? anchor.label + "\(anchor.frame.minY)" : ""
            if !filter.exists, before == after, !before.isEmpty { break }
        }
        print("QA-INFO: filter at \(filter.exists ? filter.frame : .null), top edge \(topEdge(app))")
    }

    /// A Pantry row: a button whose label starts with the item's name.
    @MainActor
    private func row(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + ",")).firstMatch
    }
}
