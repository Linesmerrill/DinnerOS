import XCTest

/// Home Screen quick actions (Merrill, Nov 30): press and hold the app icon for Tonight's Dinner,
/// Add a Recipe or Search Meals.
///
/// XCUITest can't press and hold the icon reliably, so a Debug-only hook hands the app the same
/// shortcut item the system would, through the same code: `QA_QUICK_ACTION` at launch, as if it
/// were in the scene's connection options (a cold launch), and `dinneros://qa-quick-action?type=`
/// after the Home button, the way the system's `performActionFor` does (from the background).
/// Each landing screen is kept for Hark's review from the cold launches; the background and
/// signed-out runs land on the same screens, so they're checked without a second copy.
final class QuickActionQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    static let meal = "Lemon Chicken Orzo"
    /// The rest of a small library, so All Meals fills the page and the Search Meals shot shows
    /// the search the way a household with recipes sees it, chips at the top.
    static let library = [
        ("Turkey Taco Bowls", "Mexican"), ("Miso Glazed Salmon", "Japanese"), ("Chickpea Coconut Curry", "Indian"),
        ("Sheet-Pan Gnocchi", "Italian"), ("Beef and Broccoli", "Chinese"), ("Greek Chicken Pitas", "Greek"),
    ]

    /// Today in the test household's time zone, as the plan names days ("mon"…"sun").
    private func today(_ own: QAOwnHousehold) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: own.timeZone) ?? .current
        let weekday = calendar.component(.weekday, from: .now)
        return ["sun", "mon", "tue", "wed", "thu", "fri", "sat"][weekday - 1]
    }

    // MARK: Cold launch

    @MainActor
    func testEachShortcutFromAColdLaunch() throws {
        let box = QABox<String>()
        let own = try ownHousehold("quickcold", recipe: "") { own in
            box.value = .success(try await own.addRecipe(Self.meal))
            for (name, cuisine) in Self.library {
                try await own.addRecipe(name, cuisine: cuisine)
            }
        }
        let recipeID = try XCTUnwrap(box.value).get()
        // Signed in once, past the welcome; every launch after this one starts cold, signed in.
        let app = launchSignedIn(as: own)

        // Nothing planned tonight: the Menu on this week, offering to plan it.
        launchCold(app, with: "tonight")
        assertMenuWithNothingTonight(app)
        snap(app, "Quick action › Tonight’s Dinner › nothing planned (\(mode))")

        // Tonight's meal planned: its page opens over the Menu.
        try planTonight(recipeID, in: own)
        launchCold(app, with: "tonight")
        assertTonightsMeal(app)
        snap(app, "Quick action › Tonight’s Dinner (\(mode))")

        launchCold(app, with: "add-recipe")
        assertAddARecipe(app)
        snap(app, "Quick action › Add a Recipe (\(mode))")

        launchCold(app, with: "search-meals")
        assertSearchWithKeyboard(app)
        snap(app, "Quick action › Search Meals (\(mode))")
    }

    // MARK: From the background

    @MainActor
    func testEachShortcutFromTheBackground() throws {
        let box = QABox<String>()
        let own = try ownHousehold("quickwarm", recipe: "") { own in
            box.value = .success(try await own.addRecipe(Self.meal))
        }
        let recipeID = try XCTUnwrap(box.value).get()
        try planTonight(recipeID, in: own)
        let app = launchSignedIn(as: own)

        // Mid-flow: the Add a Recipe sheet is up. Tonight's Dinner closes it and opens the meal.
        app.buttons["Week Menu"].firstMatch.tap()
        app.buttons["Add a Recipe"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Add a Recipe"].waitForExistence(timeout: 5), "No Add a Recipe")
        try fromTheBackground(app, with: "tonight")
        XCTAssertTrue(waitGone(app.navigationBars["Add a Recipe"], timeout: 5), "The open sheet stayed up")
        assertTonightsMeal(app)

        // Pressed again (and handed over twice): still one page deep, not a stack of them.
        try fromTheBackground(app, with: "tonight", times: 2)
        assertTonightsMeal(app)
        backButton(app).tap()
        XCTAssertTrue(app.buttons["Week Menu"].waitForExistence(timeout: 10), "Back didn’t go to the Menu")
        XCTAssertFalse(app.buttons["Start Cooking"].exists, "A second recipe page was under the first")

        // From another tab and a recipe page: Search Meals lands on the Menu with the keyboard up.
        app.buttons["Pantry"].firstMatch.tap()
        try fromTheBackground(app, with: "search-meals")
        assertSearchWithKeyboard(app)

        // From the search: Add a Recipe opens its choices once.
        try fromTheBackground(app, with: "add-recipe")
        assertAddARecipe(app)
        try fromTheBackground(app, with: "add-recipe")
        assertAddARecipe(app)
        XCTAssertEqual(app.navigationBars.matching(identifier: "Add a Recipe").count, 1, "Two Add a Recipe sheets")
    }

    // MARK: Signed out

    @MainActor
    func testSignedOutSignsInFirstThenLands() throws {
        let own = try ownHousehold("quicksignedout", recipe: Self.meal)
        let app = launchSignedIn(as: own)
        signOut(app)

        // A cold launch signed out: sign-in comes first, and the choices open after it.
        launchCold(app, with: "add-recipe")
        XCTAssertTrue(app.textFields["Subject"].waitForExistence(timeout: 15), "Sign-in didn’t come first")
        XCTAssertFalse(app.navigationBars["Add a Recipe"].exists, "Add a Recipe opened before sign-in")
        signInAgain(app, as: own)
        assertAddARecipe(app)
        app.navigationBars["Add a Recipe"].buttons["Cancel"].tap()
        XCTAssertTrue(waitGone(app.navigationBars["Add a Recipe"]), "Cancel didn’t close the choices")

        // From the background, signed out: the same.
        signOut(app)
        try fromTheBackground(app, with: "search-meals")
        XCTAssertTrue(app.textFields["Subject"].waitForExistence(timeout: 15), "Sign-in didn’t come first")
        signInAgain(app, as: own)
        assertSearchWithKeyboard(app)
    }

    // MARK: Links

    /// The quick actions gave the window a scene delegate of its own; links must still reach the
    /// app at a cold start, through the same router (tonight) and to the invite screen.
    @MainActor
    func testLinksStillOpenFromAColdLaunch() throws {
        let box = QABox<String>()
        let own = try ownHousehold("quicklinks", recipe: "") { own in
            box.value = .success(try await own.addRecipe(Self.meal))
        }
        try planTonight(try XCTUnwrap(box.value).get(), in: own)
        let app = launchSignedIn(as: own)

        app.terminate()
        try openLink("dinneros://tonight")
        if app.textFields["Subject"].waitForExistence(timeout: 8) { signInAgain(app, as: own) }
        assertTonightsMeal(app)

        // An invite code link, from a cold start: the invite screen with the server's words.
        app.terminate()
        try openLink("dinneros://referral/ZZZZZZZZ")
        let screen = app.descendants(matching: .any)["InviteCodeScreen"].firstMatch
        XCTAssertTrue(screen.waitForExistence(timeout: 30), "A cold start didn’t open the invite screen")
        XCTAssertTrue(
            app.staticTexts["We couldn’t find that code. Check it and try again."].waitForExistence(timeout: 15),
            "The invite screen didn’t check the code")
        screen.buttons["Close"].tap()
        XCTAssertTrue(waitGone(screen, timeout: 15), "Close didn’t close the invite screen")
    }

    /// Opens a link the way tapping one does. iOS may ask to open it.
    @MainActor
    private func openLink(_ link: String) throws {
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: link)))
        let open = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
        if open.waitForExistence(timeout: 3) { open.tap() }
    }

    // MARK: Steps

    /// Plans the recipe for today in the household's own time zone.
    @MainActor
    private func planTonight(_ recipeID: String, in own: QAOwnHousehold) throws {
        let day = today(own)
        let done = expectation(description: "Planned tonight")
        let result = QABox<Void>()
        Task.detached {
            do {
                try await own.plan(recipeID, weeksAhead: 0, day: day)
                result.value = .success(())
            } catch {
                result.value = .failure(error)
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        try XCTUnwrap(result.value, "Tonight wasn’t planned in time").get()
    }

    /// Quits the app and starts it with the quick action, as a press on the icon does when it
    /// isn't running.
    @MainActor
    private func launchCold(_ app: XCUIApplication, with action: String) {
        app.terminate()
        app.launchEnvironment["QA_QUICK_ACTION"] = action
        app.launch()
        // Later launches start without one unless asked.
        app.launchEnvironment["QA_QUICK_ACTION"] = nil
    }

    /// Sends the app to the Home Screen and brings it back with the quick action.
    @MainActor
    private func fromTheBackground(_ app: XCUIApplication, with action: String, times: Int = 1) throws {
        XCUIDevice.shared.press(.home)
        sleep(1)
        let url = try XCTUnwrap(URL(string: "dinneros://qa-quick-action?type=\(action)"))
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<times {
            XCUIDevice.shared.system.open(url)
            // iOS may ask to open it.
            let open = springboard.buttons["Open"]
            if open.waitForExistence(timeout: 3) { open.tap() }
        }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "The app didn’t come back")
    }

    /// Signs in as the household's person. A welcome they haven't seen on this device comes
    /// first, and the quick action waits for it.
    @MainActor
    private func signInAgain(_ app: XCUIApplication, as own: QAOwnHousehold) {
        signIn(app, subject: own.subject)
        if app.buttons["Start Planning"].waitForExistence(timeout: 8) { app.buttons["Start Planning"].tap() }
    }

    @MainActor
    private func assertTonightsMeal(_ app: XCUIApplication) {
        // Start Cooking, not More: Menu cards have a More menu too, so it isn't the recipe page's.
        XCTAssertTrue(
            app.buttons["Start Cooking"].firstMatch.waitForExistence(timeout: 30), "Tonight’s meal didn’t open")
        XCTAssertTrue(
            app.staticTexts[Self.meal].firstMatch.waitForExistence(timeout: 5), "The page isn’t \(Self.meal)")
        XCTAssertFalse(app.buttons["Week Menu"].exists, "Still on the Menu, not tonight’s meal")
    }

    @MainActor
    private func assertMenuWithNothingTonight(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["Week Menu"].waitForExistence(timeout: 30), "The Menu didn’t open")
        let prompt = app.staticTexts["Nothing Planned Yet"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 15), "The Menu doesn’t offer to plan the week")
        XCTAssertTrue(prompt.isHittable, "The plan prompt isn’t on screen")
        XCTAssertFalse(app.buttons["Start Cooking"].exists, "A recipe page opened with nothing planned tonight")
    }

    @MainActor
    private func assertAddARecipe(_ app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["Add a Recipe"].waitForExistence(timeout: 30), "Add a Recipe didn’t open")
        XCTAssertTrue(app.buttons["AddChoice-write"].waitForExistence(timeout: 5), "No choices under Add a Recipe")
    }

    @MainActor
    private func assertSearchWithKeyboard(_ app: XCUIApplication) {
        let field = app.textFields["Search meals"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30), "The meal search didn’t open")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "No keyboard for the search")
        let focused = expectation(
            for: NSPredicate(format: "hasKeyboardFocus == true"), evaluatedWith: field)
        // Finding the field can take seconds on a busy simulator with the keyboard up (seen on
        // an iPad: focused, keyboard up, and the query still out of time at 5 seconds).
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 15), .completed, "The search field isn’t focused")
        XCTAssertTrue(field.isHittable, "The search field isn’t on screen")
        // Done floats above the keyboard, as it does for a search typed on the Menu (Hark's
        // build 136 review, item 3: it never came up from the Home Screen).
        let done = app.buttons[Self.searchDone].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "No Done above the search’s keyboard")
        XCTAssertTrue(done.isHittable, "Done above the search’s keyboard can’t be tapped")
        waitForKeyboardToSettle(app)
        let keyboard = app.keyboards.firstMatch.frame
        if !keyboard.isEmpty {
            XCTAssertLessThanOrEqual(done.frame.maxY, keyboard.minY + 1, "Done is under the keyboard")
        }
    }

    /// The meal search's own Done (`MenuSearchDone.identifier` in the app).
    static let searchDone = "MenuSearchDone"

    /// Waits until the keyboard has stopped moving, so the shot shows it in place and the field's
    /// caret drawn (the shot was once taken mid-rise: Hark's build 136 review, item 3).
    @MainActor
    private func waitForKeyboardToSettle(_ app: XCUIApplication) {
        var last = CGRect.null
        for _ in 0..<20 {
            let frame = app.keyboards.firstMatch.frame
            if !frame.isEmpty, frame == last { break }
            last = frame
            usleep(300_000)
        }
    }
}
