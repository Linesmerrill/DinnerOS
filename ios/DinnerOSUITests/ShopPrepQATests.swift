import XCTest

/// The freeze card on Shop counts whole dinners (Merrill, Nov 22: "Why does this say 12 bags to
/// freeze?"). The pantry had 9 oz of Ground Pork for a 10 oz dinner, so the list bought a 1.5 lb
/// pack to top up 1 oz. The card cut the rest into 1 oz "dinners" and capped them at 12 bags.
/// A dinner is the meal's whole 10 oz: two bags, and a little extra.
final class ShopPrepQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    @MainActor
    func testATopUpPackFreezesWholeDinners() throws {
        let own = try ownHousehold("prep") { own in
            try await own.shopAtWalmart()
            let pork = try await own.addRecipe(
                "Sesame Pork Bowls", ingredients: [("Ground Pork", "10", "oz"), ("Jasmine rice", "1", "cup")],
                steps: ["Brown the pork.", "Serve it over the rice."], cuisine: "Asian")
            let beef = try await own.addRecipe(
                "Beef Tacos", ingredients: [("Ground Beef", "10", "oz"), ("Flour Tortillas", "6", nil)],
                steps: ["Brown the beef.", "Fill the tortillas."], cuisine: "Mexican")
            try await own.plan(pork, weeksAhead: 0)
            try await own.plan(beef, weeksAhead: 0)
            try await own.addToPantry("Ground Pork", quantity: "9", unit: "oz")
            let items = try await own.groceryItems(weeksAhead: 0)
            let porkKey = try XCTUnwrap(items.first { $0.name == "Ground Pork" }?.key, "No Ground Pork to buy")
            let beefKey = try XCTUnwrap(items.first { $0.name == "Ground Beef" }?.key, "No Ground Beef to buy")
            try await own.chooseWalmartProduct(
                key: porkKey, productID: "168039751", name: "Ground Pork", size: "3/2", unit: "lb")
            try await own.chooseWalmartProduct(
                key: beefKey, productID: "824841960", name: "Ground Beef", size: "16", unit: "oz")
            try await own.sendToWalmart(weeksAhead: 0)
        }
        let app = launchSignedIn(as: own)
        app.buttons["Shop"].firstMatch.tap()

        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Put the groceries away' AND label CONTAINS 'to freeze'"))
            .firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "No freeze card on Shop")
        XCTAssertTrue(card.label.contains("2 bags to freeze"), "The freeze card doesn’t say 2 bags: \(card.label)")
        XCTAssertFalse(card.label.contains("12 bags"), "The freeze card counts 1 oz bags: \(card.label)")
        XCTAssertTrue(card.label.contains("Ground Beef"), "Ground Beef’s extra isn’t on the card: \(card.label)")
        // The row says what's left after the week and how it splits, so the math checks out:
        // 24 oz bought, 1 oz kept out with the 9 oz on hand, 23 oz = 2 bags of 10 oz + 3 oz
        // (Hark, build 122 round 5).
        XCTAssertTrue(
            card.label.contains(
                "Ground Pork, 23 ounces left after this week. Freeze 2 bags of 10 ounces, 3 ounces extra"),
            "The pork row doesn’t say what’s left and how it splits: \(card.label)")
        XCTAssertFalse(card.label.contains("9 ounces"), "The pork row still says what was on hand: \(card.label)")
        // "Too little to freeze" comes after Ground Beef, the item it's about.
        XCTAssertTrue(
            card.label.contains("Ground Beef, 6 ounces extra. Too little to freeze"),
            "The note isn’t under Ground Beef: \(card.label)")
        XCTAssertTrue(
            app.staticTexts["23 oz left after this week"].exists
                || card.label.contains("23 ounces left after this week"))
        sleep(1)
        let opened = capture(app)
        // Only kept when the freeze card is on screen: its title says the bags.
        keep(opened, "Shop › Freeze card (\(mode))", showing: ["bags to freeze"])
        // What sits under the Walmart note's fade as Shop opens is seen whole in shots of its
        // own: Did You Order These?, then This Week's Cost down to Add Prices, each card brought
        // up under the week bar (Hark's review, build 121 round 2). Two cards don't fit above the
        // note together on an SE, so one shot each, on every phone.
        print("QA-INFO: \(FadeQAChecks.checkRest(app, screen: "Shop, as it opens", edges: .bottom))")
        var fades: [String] = []
        let cards: [(shot: String, top: XCUIElement, rows: [(String, XCUIElement)])] = [
            (
                "order", app.staticTexts["Did You Order These?"].firstMatch,
                [
                    ("Did You Order These?", app.staticTexts["Did You Order These?"].firstMatch),
                    ("Review Order", app.buttons["Review Order"].firstMatch),
                ]
            ),
            (
                "this week’s cost", app.staticTexts["This Week’s Cost"].firstMatch,
                [
                    ("This Week’s Cost", app.staticTexts["This Week’s Cost"].firstMatch),
                    ("Add Prices", app.buttons["Add Prices"].firstMatch),
                ]
            ),
        ]
        // Where the freeze card and the card fit on the screen together (the iPads, a large
        // iPhone's first card), the freeze card's top goes just under the week bar, so the shot
        // shows both whole (Hark's build 123 review, round 2, item 9: the upright iPad's shots
        // had scrolled the freeze card away). Where they can't both fit, the card comes up under
        // the week bar on its own.
        // A card the last kept shot already shows whole, clear of the week bar and the Walmart
        // note's fade, gets no shot of its own: it would repeat that shot (Hark's build 123
        // review, round 10, item 7: on the upright iPad all three shots were one screen). The
        // publisher lets it be left out beside that shot (qa-screenshots.py SHOWN_IN).
        // The freeze card's title ("2 bags to freeze"): the card's own element starts below it.
        let title = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' to freeze'")).firstMatch
        let importPrices = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Import Prices'")).firstMatch
        var shown = "Shop › Freeze card"
        for next in cards {
            let screen = "Shop › Freeze card › \(next.shot)"
            guard next.top.exists, let last = next.rows.last?.1 else {
                fades.append("\(screen): it isn’t on the Shop screen")
                continue
            }
            // The whole card, down to its last row.
            let end = next.shot == "order" || !importPrices.exists ? last : importPrices
            let whole = [next.top, end] + next.rows.map(\.1)
            if Self.allClear(whole, in: app, screen: screen) {
                print("QA-SKIP: “\(screen)” left out: “\(shown)” already shows the card whole")
                let still = capture(app)
                for (what, row) in next.rows {
                    fades += FadeQAChecks.checkClear(row, what: what, in: app, screen: shown, image: still.image)
                }
                continue
            }
            if Self.fitsWith(title, through: end, in: app) {
                Self.bringJustUnderTopBars(title, in: app)
                print("QA-INFO: \(screen): the freeze card and the card fit together")
            } else {
                FadeQAChecks.bringUnderTopBars(next.top, in: app)
                print("QA-INFO: \(screen): the freeze card and the card don’t fit together")
            }
            let shot = capture(app)
            if Self.fitsWith(title, through: end, in: app) {
                fades += FadeQAChecks.checkClear(
                    title, what: "the freeze card’s title", in: app, screen: screen, image: shot.image)
                fades += FadeQAChecks.checkClear(
                    card, what: "the freeze card", in: app, screen: screen, image: shot.image)
            }
            for (what, row) in next.rows {
                fades += FadeQAChecks.checkClear(row, what: what, in: app, screen: screen, image: shot.image)
            }
            keep(shot, "\(screen) (\(mode))")
            shown = screen
        }
        // The end of the list: its last rows rest whole above the Walmart note, not ghosted in
        // its fade (Add Prices on a large iPhone).
        FadeQAChecks.scrollToEnd(app) { capture(app, settle: false) }
        // The known Shop fade issue (a footer beside a row: "Don’t See Your Store?" on the Duo),
        // reported as `keep` reports it for every Shop shot, not as a hard failure.
        let atEnd = FadeQAChecks.checkRest(app, screen: "Shop, scrolled to the end", edges: .bottom)
        XCTAssertTrue(fades.isEmpty, fades.joined(separator: "\n"))
        expectKnownShopFade(atEnd)
        app.terminate()
    }

    /// Whether every one of `elements` rests whole on the screen, clear of the bars and fades.
    /// From the layout alone, never the pixels, so light and dark decide alike.
    @MainActor
    static func allClear(_ elements: [XCUIElement], in app: XCUIApplication, screen: String) -> Bool {
        elements.allSatisfy {
            $0.exists && FadeQAChecks.checkClear($0, what: "a row", in: app, screen: screen).isEmpty
        }
    }

    /// The room a card leaves above its title and below its last row, with a little to spare.
    static let cardPadding: CGFloat = 36

    /// Drags the list, up or back down, until the card titled `element` rests 8 points under
    /// what covers the top of the screen. A short drag can carry the list on past it (the iPad
    /// in landscape once left the freeze card under the week bar), so it checks and comes back.
    @MainActor
    static func bringJustUnderTopBars(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 {
            guard element.exists else { return }
            let screen = app.frame
            let covers = FadeQAChecks.covers(app) ?? []
            let top = covers.filter { $0.frame.midY < screen.midY }.map(\.frame.maxY).max() ?? screen.minY
            let distance = element.frame.minY - (top + 8 + cardPadding)
            guard abs(distance) > 6 else { return }
            let before = element.frame.minY
            MenuQAChecks.dragList(app, by: max(min(distance, 300), -300))
            sleep(1)
            // The list is at its top or its end.
            if abs(element.frame.minY - before) < 2 { return }
        }
    }

    /// Whether the card titled `first`, down to `last`'s bottom, fits between what covers the top
    /// of the screen (the week bar) and what covers the bottom (the Walmart note, its fade).
    @MainActor
    static func fitsWith(_ first: XCUIElement, through last: XCUIElement, in app: XCUIApplication) -> Bool {
        guard first.exists, last.exists, !first.frame.isEmpty, !last.frame.isEmpty else { return false }
        let screen = app.frame
        let covers = FadeQAChecks.covers(app) ?? []
        let top = covers.filter { $0.frame.midY < screen.midY }.map(\.frame.maxY).max() ?? screen.minY
        let bottom = covers.filter { $0.frame.midY >= screen.midY }.map(\.frame.minY).min() ?? screen.maxY
        return last.frame.maxY - first.frame.minY + 2 * cardPadding + 8 + 16 <= bottom - top
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }
}
