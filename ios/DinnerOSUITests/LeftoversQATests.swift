import XCTest

/// Keep leftovers or not (Merrill, build 124), in every config: each place the choice is made
/// (Shop's line menu, Put the Groceries Away, marking a meal made, the pantry item, Household >
/// Leftovers and its list) and each choice (Keep in Pantry, Ask me, Don't keep), checked on the
/// server after every tap.
///
/// Every test signs in as a person of its own with a household of its own on the local API, so
/// simulators can run them at once.
final class LeftoversQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    // MARK: - Household > Leftovers

    /// The setting for every item, then the household's own list: change one, remove one.
    @MainActor
    func testHouseholdSettingAndList() throws {
        let own = try ownHousehold("LeftoversQATests household") { own in
            try await Self.choose(own, "Crushed Tomatoes", .dontKeep)
            try await Self.choose(own, "Jasmine Rice", .keep)
        }
        let app = launchSignedIn(as: own)
        openLeftoverSettings(app)

        let every = app.descendants(matching: .any)["leftovers.default"].firstMatch
        XCTAssertTrue(every.waitForExistence(timeout: 10), "No choice for every item")
        let tomatoes = app.descendants(matching: .any)["leftovers.item.crushed tomatoes"].firstMatch
        let rice = app.descendants(matching: .any)["leftovers.item.jasmine rice"].firstMatch
        XCTAssertTrue(tomatoes.waitForExistence(timeout: 10), "Crushed Tomatoes isn’t in the list")
        XCTAssertTrue(rice.exists, "Jasmine Rice isn’t in the list")
        XCTAssertTrue(app.staticTexts["Don’t keep"].exists || tomatoes.label.contains("Don’t keep"))
        snap(app, "Household › Leftovers (\(mode))")

        // Ask me for every item.
        pick("Ask me", from: every, in: app)
        XCTAssertTrue(try waitFor(own) { $0.defaultChoice == "ask" }, "Ask me for every item didn’t save")
        // Don't keep for every item.
        pick("Don’t keep", from: every, in: app)
        XCTAssertTrue(try waitFor(own) { $0.defaultChoice == "dont_keep" }, "Don’t keep for every item didn’t save")
        // And back to Keep in Pantry.
        pick("Keep in Pantry", from: every, in: app)
        XCTAssertTrue(try waitFor(own) { $0.defaultChoice == "keep" }, "Keep in Pantry for every item didn’t save")

        // One item's own choice.
        pick("Ask me", from: rice, in: app)
        XCTAssertTrue(
            try waitFor(own) { $0.choices["jasmine rice"] == "ask" }, "Ask me for Jasmine Rice didn’t save")

        // Remove one: it goes back to the choice for every item.
        tomatoes.swipeLeft()
        let remove = app.buttons["Remove"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "No Remove on a swiped item")
        remove.tap()
        XCTAssertTrue(waitGone(tomatoes, timeout: 10), "Crushed Tomatoes stayed in the list after Remove")
        XCTAssertTrue(
            try waitFor(own) { $0.choices["crushed tomatoes"] == nil }, "Removing Crushed Tomatoes didn’t save")
        // Removing one leaves the others as they were: Jasmine Rice keeps the Ask me set above,
        // on the server and on its own row, and every item keeps Keep in Pantry (Hark's build 136
        // review read the rice's Ask me as a flip caused by the removal).
        XCTAssertEqual(try state(own).choices["jasmine rice"], "ask", "Removing Crushed Tomatoes changed Jasmine Rice")
        XCTAssertTrue(
            rice.label.contains("Ask me") || (rice.value as? String)?.contains("Ask me") == true
                || rice.buttons["Ask me"].exists || rice.staticTexts["Ask me"].exists || app.staticTexts["Ask me"].exists,
            "Jasmine Rice’s row doesn’t show the Ask me it was set to: \(rice.label)")
        XCTAssertTrue(
            every.label.contains("Keep in Pantry") || (every.value as? String)?.contains("Keep in Pantry") == true
                || every.staticTexts["Keep in Pantry"].exists || app.staticTexts["Keep in Pantry"].exists,
            "Every item doesn’t show Keep in Pantry after the removal: \(every.label)")
        snap(
            app,
            "Household › Leftovers › one removed (Jasmine Rice set to Ask me on purpose, then Crushed Tomatoes "
                + "removed) (\(mode))")
    }

    // MARK: - Shop

    /// A Shop line's menu sets the item's choice: each of the three.
    @MainActor
    func testShopLineMenu() throws {
        let own = try ownHousehold("LeftoversQATests shop", recipe: "") { own in
            try await own.shopAtWalmart()
            let soup = try await own.addRecipe(
                "Tomato Basil Soup", ingredients: [("Crushed Tomatoes", "28", "oz"), ("Fresh Basil", "1", "oz")],
                steps: ["Simmer the tomatoes.", "Stir in the basil."], cuisine: "Italian")
            try await own.plan(soup, weeksAhead: 0)
            let items = try await own.groceryItems(weeksAhead: 0)
            let key = try XCTUnwrap(items.first { $0.name == "Crushed Tomatoes" }?.key, "No Crushed Tomatoes to buy")
            try await own.chooseWalmartProduct(
                key: key, productID: "900000011", name: "Crushed Tomatoes", size: "28", unit: "oz")
        }
        let app = launchSignedIn(as: own, environment: ["QA_FAKE_WALMART": "1"])
        app.buttons["Shop"].firstMatch.tap()

        let options = app.buttons.matching(NSPredicate(format: "label == 'Options for Crushed Tomatoes'")).firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 30), "No Crushed Tomatoes row on Shop")
        for (title, value, shot) in [
            ("Don’t keep", "dont_keep", true), ("Ask me", "ask", false), ("Keep in Pantry", "keep", false),
        ] {
            reveal(options, in: app)
            clearOfShopHeader(options, in: app)
            options.tap()
            // Leftovers shares the Pantry row with Always Have It, so a line in two meals fits
            // a small iPhone (build 124).
            let pantry = app.buttons.matching(identifier: "dsMenu.submenu").matching(
                NSPredicate(format: "label == 'Pantry'")
            ).firstMatch
            XCTAssertTrue(pantry.waitForExistence(timeout: 5), "The line’s menu has no Pantry row")
            pantry.tap()
            XCTAssertTrue(app.buttons["Always Have It"].waitForExistence(timeout: 5), "Pantry has no Always Have It")
            XCTAssertTrue(app.staticTexts["Leftovers"].exists, "Pantry has no Leftovers heading")
            let choice = app.buttons[title].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5), "Leftovers has no \(title)")
            // Crushed Tomatoes has no choice of its own yet: a can, so Keep in Pantry for every item
            // still asks about it, and the menu shows Ask me (the footer under Every item says so).
            if shot {
                snap(
                    app,
                    "Shop › Leftovers (Crushed Tomatoes has no choice of its own; a can, so Keep in Pantry asks) "
                        + "(\(mode))")
            }
            choice.tap()
            XCTAssertTrue(
                try waitFor(own) { $0.choices["crushed tomatoes"] == value }, "\(title) from Shop didn’t save")
        }
    }

    // MARK: - Put the Groceries Away and the Pantry tab

    /// "Keep what's left?" while putting the groceries away (Don't keep, this time only), then on
    /// the Pantry tab (Keep, with Remember this).
    @MainActor
    func testKeepWhatsLeft() throws {
        let own = try ownHousehold("LeftoversQATests put away", recipe: "") { own in
            try await own.shopAtWalmart()
            let pork = try await own.addRecipe(
                "Sesame Pork Bowls", ingredients: [("Ground Pork", "10", "oz"), ("Jasmine rice", "1", "cup")],
                steps: ["Brown the pork.", "Serve it over the rice."], cuisine: "Asian")
            try await own.plan(pork, weeksAhead: 0)
            let items = try await own.groceryItems(weeksAhead: 0)
            let porkKey = try XCTUnwrap(items.first { $0.name == "Ground Pork" }?.key, "No Ground Pork to buy")
            try await own.chooseWalmartProduct(
                key: porkKey, productID: "168039751", name: "Ground Pork", size: "3", unit: "lb")
            try await own.sendToWalmart(weeksAhead: 0)
            // Just bought, and not worth keeping on a guess: a can that can't be sealed again.
            try await own.addToPantry("Crushed Tomatoes", quantity: "28", unit: "oz")
            try await own.addToPantry("Coconut Milk", quantity: "14", unit: "floz")
        }
        let app = launchSignedIn(as: own)
        app.buttons["Shop"].firstMatch.tap()
        let start = app.buttons["Start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 30), "No Put the Groceries Away card on Shop")
        reveal(start, in: app)
        start.tap()
        XCTAssertTrue(
            app.navigationBars["Put the Groceries Away"].waitForExistence(timeout: 10),
            "Put the Groceries Away didn’t open")
        let ask = app.staticTexts["Keep what’s left?"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 10), "Put the Groceries Away doesn’t ask Keep what’s left?")
        let tossTomatoes = app.buttons["Don’t keep what’s left of Crushed Tomatoes"].firstMatch
        XCTAssertTrue(tossTomatoes.exists, "No Don’t keep for Crushed Tomatoes")
        XCTAssertTrue(app.buttons["Keep what’s left of Coconut Milk"].exists, "No Keep for Coconut Milk")
        snap(app, "Put the Groceries Away › Keep what’s left? (\(mode))")
        tossTomatoes.tap()
        XCTAssertTrue(waitGone(tossTomatoes, timeout: 10), "Crushed Tomatoes is still asked about")
        let answered = try waitFor(own) { $0.once["crushed tomatoes"] == "toss" }
        XCTAssertTrue(answered, "Don’t keep for Crushed Tomatoes didn’t save")
        XCTAssertNil(try state(own).choices["crushed tomatoes"], "Don’t keep without Remember this was remembered")
        app.buttons["Done"].firstMatch.tap()

        // The Pantry tab asks about the rest.
        app.buttons["Pantry"].firstMatch.tap()
        let keepMilk = app.buttons["Keep what’s left of Coconut Milk"].firstMatch
        XCTAssertTrue(keepMilk.waitForExistence(timeout: 15), "The Pantry tab doesn’t ask about Coconut Milk")
        let remember = app.switches["Remember this for Coconut Milk"].firstMatch
        XCTAssertTrue(remember.exists, "No Remember this for Coconut Milk")
        remember.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        snap(app, "Pantry › Keep what’s left? (\(mode))")
        keepMilk.tap()
        XCTAssertTrue(
            try waitFor(own) { $0.choices["coconut milk"] == "keep" && $0.once["coconut milk"] == "keep" },
            "Keep with Remember this for Coconut Milk didn’t save")
        XCTAssertTrue(waitGone(keepMilk, timeout: 10), "Coconut Milk is still asked about")
    }

    // MARK: - The pantry item

    @MainActor
    func testPantryItem() throws {
        let own = try ownHousehold("LeftoversQATests pantry") { own in
            try await own.addToPantry("Canned Black Beans", quantity: "15", unit: "oz")
        }
        let app = launchSignedIn(as: own)
        app.buttons["Pantry"].firstMatch.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Canned Black Beans'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "Canned Black Beans isn’t in the pantry")
        row.tap()
        let picker = app.descendants(matching: .any)["pantry.leftovers"].firstMatch
        // The form builds its rows as they come near the screen: scroll down to it.
        XCTAssertTrue(
            app.navigationBars["Canned Black Beans"].waitForExistence(timeout: 10), "The pantry item didn’t open")
        for _ in 0..<10 where !picker.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)))
            sleep(1)
        }
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "The pantry item has no Leftovers")
        reveal(picker, in: app)
        let shown = "\(picker.label) \(picker.value as? String ?? "")"
        XCTAssertTrue(
            shown.contains("Ask me") || app.staticTexts["Ask me"].exists, "A can isn’t Ask me to start: \(shown)")
        snap(app, "Pantry › item › Leftovers (\(mode))")
        for (title, value) in [("Don’t keep", "dont_keep"), ("Keep in Pantry", "keep"), ("Ask me", "ask")] {
            pick(title, from: picker, in: app)
            XCTAssertTrue(
                try waitFor(own) { $0.choices["canned black beans"] == value },
                "\(title) on the pantry item didn’t save")
        }
        app.buttons["Cancel"].firstMatch.tap()
    }

    // MARK: - Marking a meal made

    /// I Made It asks about what the meal leaves some of: Toss it for an Ask item, and Save the
    /// rest with Remember this for a Don't keep one.
    @MainActor
    func testMadeAsksWhatsLeft() throws {
        let name = "Tomato Parmesan Soup"
        let own = try ownHousehold("LeftoversQATests made", recipe: "") { own in
            let soup = try await own.addRecipe(
                name, ingredients: [("Crushed Tomatoes", "1", "cup"), ("Parmesan", "1/4", "cup")],
                steps: ["Simmer the tomatoes.", "Stir in the cheese."], cuisine: "Italian")
            try await own.plan(soup, weeksAhead: 0, day: Self.today(own))
            try await own.addToPantry("Crushed Tomatoes", quantity: "28", unit: "oz")
            try await own.addToPantry("Parmesan", quantity: "2", unit: "cup")
            try await Self.choose(own, "Parmesan", .dontKeep)
        }
        let app = launchSignedIn(as: own)
        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MenuQAChecks.cardPrefix))
            .buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(name),")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "\(name)’s card isn’t on the Menu")
        reveal(card, in: app)
        card.press(forDuration: 1.2)
        let made = app.buttons["I Made It"].firstMatch
        XCTAssertTrue(made.waitForExistence(timeout: 5), "No I Made It on the card’s menu")
        made.tap()

        XCTAssertTrue(app.navigationBars["Some Is Left"].waitForExistence(timeout: 15), "Nothing asked what’s left")
        let tomatoes = app.segmentedControls["made.crushed tomatoes"].firstMatch
        let parmesan = app.segmentedControls["made.parmesan"].firstMatch
        XCTAssertTrue(tomatoes.exists, "Crushed Tomatoes isn’t asked about")
        XCTAssertTrue(parmesan.exists, "Parmesan isn’t asked about")
        XCTAssertTrue(parmesan.buttons["Toss it"].isSelected, "Don’t keep Parmesan doesn’t start on Toss it")
        snap(app, "Made › Some is left (\(mode))")
        tomatoes.buttons["Toss it"].tap()
        parmesan.buttons["Save the rest"].tap()
        let remember = app.switches["Remember this for Parmesan"].firstMatch
        remember.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        app.buttons["Done"].firstMatch.tap()

        let pantry = try run { () -> [String] in
            for _ in 0..<20 {
                let names = try await Self.pantryNames(own)
                if !names.contains("Crushed Tomatoes") { return names }
                try await Task.sleep(for: .milliseconds(500))
            }
            return try await Self.pantryNames(own)
        }
        XCTAssertFalse(pantry.contains("Crushed Tomatoes"), "Toss it left Crushed Tomatoes in the pantry: \(pantry)")
        XCTAssertTrue(pantry.contains("Parmesan"), "Save the rest took Parmesan out of the pantry: \(pantry)")
        XCTAssertTrue(
            try waitFor(own) { $0.choices["parmesan"] == "keep" }, "Remember this didn’t make Parmesan Keep in Pantry")
    }

    // MARK: - The app

    @MainActor
    private func openLeftoverSettings(_ app: XCUIApplication) {
        let tab = app.buttons["Household"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "No Household tab")
        tab.tap()
        let row = app.descendants(matching: .any)["household.leftovers"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "No Leftovers row on the Household tab")
        reveal(row, in: app, maxSwipes: 10)
        row.tap()
        XCTAssertTrue(app.navigationBars["Leftovers"].waitForExistence(timeout: 10), "Leftovers didn’t open")
        waitForPushToSettle(app)
    }

    /// Picks `title` from a menu-style picker.
    @MainActor
    private func pick(_ title: String, from picker: XCUIElement, in app: XCUIApplication) {
        reveal(picker, in: app)
        picker.tap()
        let option = app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5), "The picker has no \(title)")
        option.tap()
        sleep(1)
    }

    /// Runs async API work from this synchronous test.
    @MainActor
    private func run<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        let box = QABox<T>()
        let done = expectation(description: "API work")
        Task.detached {
            do { box.value = .success(try await work()) } catch { box.value = .failure(error) }
            done.fulfill()
        }
        wait(for: [done], timeout: 90)
        return try XCTUnwrap(box.value, "The API work didn’t finish in time").get()
    }

    // MARK: - The API

    struct LeftoverState: Sendable {
        var defaultChoice = "keep"
        var choices: [String: String] = [:]
        var once: [String: String] = [:]
    }

    @MainActor
    private func state(_ own: QAOwnHousehold) throws -> LeftoverState {
        try run { try await Self.leftovers(own) }
    }

    /// Whether the server's leftover choices come to satisfy `check` within 10 seconds (a change
    /// is sent in the background).
    @MainActor
    private func waitFor(_ own: QAOwnHousehold, _ check: @escaping @Sendable (LeftoverState) -> Bool) throws -> Bool {
        try run {
            for _ in 0..<20 {
                if check(try await Self.leftovers(own)) { return true }
                try await Task.sleep(for: .milliseconds(500))
            }
            return false
        }
    }

    private static func leftovers(_ own: QAOwnHousehold) async throws -> LeftoverState {
        let body = try await QAOwnHousehold.call(
            "GET", "households/\(own.householdID)/pantry/leftovers", token: own.token)
        var state = LeftoverState(defaultChoice: body["default"] as? String ?? "keep")
        for c in body["choices"] as? [[String: Any]] ?? [] {
            if let key = c["key"] as? String { state.choices[key] = c["choice"] as? String }
        }
        for item in body["items"] as? [[String: Any]] ?? [] {
            if let key = item["key"] as? String, let once = item["once"] as? String { state.once[key] = once }
        }
        return state
    }

    enum Choice: String { case keep, ask, dontKeep = "dont_keep" }

    private static func choose(_ own: QAOwnHousehold, _ name: String, _ choice: Choice) async throws {
        _ = try await QAOwnHousehold.call(
            "PUT", "households/\(own.householdID)/pantry/leftovers/items", token: own.token,
            body: ["name": name, "choice": choice.rawValue])
    }

    private static func pantryNames(_ own: QAOwnHousehold) async throws -> [String] {
        let body = try await QAOwnHousehold.call("GET", "households/\(own.householdID)/pantry", token: own.token)
        return (body["items"] as? [[String: Any]] ?? []).compactMap { $0["displayName"] as? String }
    }

    /// Today in the household's time zone, as a plan day ("mon"): a meal can be marked made on
    /// its day.
    private static func today(_ own: QAOwnHousehold) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: own.timeZone) ?? .current
        let days = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        return days[calendar.component(.weekday, from: .now) - 1]
    }

    /// Shop's week header is pinned over the top of the list: on a small iPhone a row that
    /// `reveal` counts as on screen can still sit under it, and a tap there lands on the header.
    /// Pull the list down until the row is below it.
    @MainActor
    private func clearOfShopHeader(_ element: XCUIElement, in app: XCUIApplication) {
        let header = app.staticTexts["This Week"].firstMatch
        for _ in 0..<4 {
            let bottom = header.exists ? header.frame.maxY + 16 : app.frame.height * 0.22
            guard element.exists, element.frame.minY < bottom else { return }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 120)))
        }
    }
}
