import XCTest

/// Build 124: on the iPhone Duo's cover screen the top bar's buttons sit in a column beside the
/// page and only show while the page is at its top, so a long sheet's Save went out of reach
/// once it was scrolled (Write Your Own first). Each long sheet here is opened, scrolled to its
/// end, and its confirm button must still be on screen and tappable. Run on duo-light and
/// duo-dark, and large-light as the control where the bar never moves.
///
/// Each test signs in to a household of its own (QAOwnHousehold), with one typed recipe.
final class CoverScreenConfirmQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    /// The pinned button's identifier on the cover screen (`DSCoverScreenConfirm`).
    static let pinnedID = "CoverConfirm"

    @MainActor
    func testEditRecipeSaveAfterScrolling() async throws {
        let name = "Lemon Rice \(Int.random(in: 100...999))"
        let own = try await QAOwnHousehold.make("cover-edit", recipe: name)
        let app = launchSignedIn(as: own)
        openRecipePage(app, name)
        app.buttons["More"].firstMatch.tap()
        app.buttons["Edit Recipe"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Edit Recipe"].waitForExistence(timeout: 5), "Edit Recipe didn’t open")
        // A change, so Save can act.
        let step = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "(identifier == 'Step 1' OR label == 'Step 1') AND (elementType == %d OR elementType == %d)",
                XCUIElement.ElementType.textView.rawValue, XCUIElement.ElementType.textField.rawValue)
        ).firstMatch
        reveal(step, in: app)
        step.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        step.typeText(" Serve hot.")
        if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
        let save = assertReachableAtTheEnd(app, "Save", screen: "Edit Recipe")
        save?.tap()
        XCTAssertTrue(waitGone(app.navigationBars["Edit Recipe"], timeout: 15), "Edit Recipe didn’t save")
    }

    @MainActor
    func testNutritionSaveAfterScrolling() async throws {
        let name = "Lemon Rice \(Int.random(in: 100...999))"
        let own = try await QAOwnHousehold.make("cover-nutrition", recipe: name)
        let app = launchSignedIn(as: own)
        openRecipePage(app, name)
        let tab = app.descendants(matching: .any)["recipeTab.nutrition"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "No Nutrition tab")
        tab.tap()
        let add = app.buttons["Add Nutrition"].firstMatch
        reveal(add, in: app)
        XCTAssertTrue(add.waitForExistence(timeout: 5), "No Add Nutrition")
        add.tap()
        XCTAssertTrue(app.navigationBars["Nutrition"].waitForExistence(timeout: 5), "Nutrition didn’t open")
        let calories = app.textFields["Calories"]
        if calories.waitForExistence(timeout: 3) {
            calories.tap()
            calories.typeText("320")
            if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
        }
        // Every nutrient, so the sheet is long enough to scroll.
        let more = app.buttons["More Nutrition"].firstMatch
        if more.exists { more.tap() }
        let save = assertReachableAtTheEnd(app, "Save", screen: "Nutrition")
        save?.tap()
        XCTAssertTrue(waitGone(app.navigationBars["Nutrition"], timeout: 15), "Nutrition didn’t save")
    }

    @MainActor
    func testAddToAnotherWeekAfterScrolling() async throws {
        let name = "Lemon Rice \(Int.random(in: 100...999))"
        let own = try await QAOwnHousehold.make("cover-add-week", recipe: name)
        let app = launchSignedIn(as: own)
        openRecipePage(app, name)
        let addToWeek = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Add to Week'")).firstMatch
        XCTAssertTrue(addToWeek.waitForExistence(timeout: 5), "No Add to Week")
        addToWeek.press(forDuration: 1.2)
        let another = app.buttons["Add to Another Week…"].firstMatch
        XCTAssertTrue(another.waitForExistence(timeout: 5), "No Add to Another Week")
        another.tap()
        XCTAssertTrue(app.navigationBars["Add to Week"].waitForExistence(timeout: 5), "Add to Week didn’t open")
        sleep(2)
        let add = assertReachableAtTheEnd(app, "Add", screen: "Add to Week")
        add?.tap()
        XCTAssertTrue(waitGone(app.navigationBars["Add to Week"], timeout: 15), "Add to Week didn’t add")
    }

    @MainActor
    func testEditPlannedMealAfterScrolling() async throws {
        let name = "Lemon Rice \(Int.random(in: 100...999))"
        let own = try await QAOwnHousehold.make("cover-plan-entry", recipe: "")
        let recipeID = try await own.addRecipe(name)
        let entry = try await own.plan(recipeID, weeksAhead: 0, day: "sat")
        let app = launchSignedIn(as: own)
        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MenuQAChecks.cardPrefix + entry.id)).firstMatch
        if !card.waitForExistence(timeout: 10) { reveal(card, in: app) }
        XCTAssertTrue(card.exists, "\(name) isn’t on the Menu")
        card.press(forDuration: 1.2)
        let edit = app.buttons["Edit…"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "No Edit in the meal’s menu")
        edit.tap()
        XCTAssertTrue(app.navigationBars["Edit Recipe"].waitForExistence(timeout: 5), "The meal’s editor didn’t open")
        // Save stays disabled with no change: it must still be on screen.
        assertReachableAtTheEnd(app, "Save", screen: "Planned meal")
        // Nothing changed, so Save can't act: Cancel closes it.
        for _ in 0..<4 { app.swipeDown() }
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(waitGone(app.navigationBars["Edit Recipe"], timeout: 10), "Cancel didn’t close the meal’s editor")
    }

    /// A save that fails leaves Save on screen and tappable, and the next one works. The first
    /// save is failed on purpose (QA_FAIL_ONCE, Debug builds only).
    @MainActor
    func testCompanionSaveAfterScrollingAndAFailedSave() async throws {
        let own = try await QAOwnHousehold.make("cover-companion")
        let app = launchSignedIn(as: own, environment: ["QA_FAIL_ONCE": "/companions"])
        app.buttons["Week Menu"].tap()
        let item = app.buttons["Companions"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "No Companions in the Week Menu")
        item.tap()
        XCTAssertTrue(app.navigationBars["Companions"].waitForExistence(timeout: 10), "Companions didn’t open")
        app.buttons["Add a Companion"].firstMatch.tap()
        let name = app.textFields["CompanionName"]
        XCTAssertTrue(name.waitForExistence(timeout: 10), "The companion editor didn’t open")
        name.tap()
        // Return puts the keyboard away, so the swipes scroll the form.
        name.typeText("Garlic Bread \(Int.random(in: 100...999))\n")

        let save = assertReachableAtTheEnd(app, "Save", screen: "New Companion")
        save?.tap()
        // The forced failure: the editor stays open with its message.
        let failed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'didn’t save'")).firstMatch
        _ = failed.waitForExistence(timeout: 10)
        XCTAssertTrue(app.navigationBars["New Companion"].exists, "The editor closed though the save failed")
        snap(app, "Cover screen › New Companion, save failed (\(mode))", unique: false)

        let again = assertReachableAtTheEnd(app, "Save", screen: "New Companion after a failed save")
        again?.tap()
        XCTAssertTrue(waitGone(app.navigationBars["New Companion"], timeout: 15), "The second save didn’t close it")
    }

    // MARK: - The other long sheets (build 124 follow-up)

    @MainActor
    func testThisWeeksPlansAfterScrolling() async throws {
        let own = try await QAOwnHousehold.make("cover-week-plans")
        let app = launchSignedIn(as: own)
        app.buttons["Week Menu"].tap()
        let autopilot = app.buttons.matching(identifier: MenuFitQAChecks.submenuRowID)
            .matching(NSPredicate(format: "label CONTAINS 'Autopilot'")).firstMatch
        XCTAssertTrue(autopilot.waitForExistence(timeout: 5), "No Autopilot in the Week Menu")
        autopilot.tap()
        let plans = app.buttons["This Week’s Plans…"].firstMatch
        XCTAssertTrue(plans.waitForExistence(timeout: 5), "No This Week’s Plans in Autopilot’s menu")
        plans.tap()
        XCTAssertTrue(
            app.navigationBars["This Week’s Plans"].waitForExistence(timeout: 10), "This Week’s Plans didn’t open")
        sleep(2)
        assertReachableAtTheEnd(app, "Save", screen: "This Week’s Plans")
    }

    @MainActor
    func testAutopilotPreferencesAfterScrolling() async throws {
        let own = try await QAOwnHousehold.make("cover-autopilot")
        let app = launchSignedIn(as: own)
        app.buttons["Household"].firstMatch.tap()
        let planning = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Planning'")).firstMatch
        reveal(planning, in: app)
        XCTAssertTrue(planning.waitForExistence(timeout: 10), "No Planning in Household")
        planning.tap()
        let preferences = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Autopilot Preferences'"))
            .firstMatch
        XCTAssertTrue(preferences.waitForExistence(timeout: 5), "No Autopilot Preferences")
        preferences.tap()
        for section in ["Taste", "Weekday Rules"] {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", section)).firstMatch
            reveal(row, in: app)
            XCTAssertTrue(row.waitForExistence(timeout: 15), "No \(section) in Autopilot Preferences")
            row.tap()
            XCTAssertTrue(app.navigationBars[section].waitForExistence(timeout: 10), "\(section) didn’t open")
            sleep(1)
            assertReachableAtTheEnd(app, "Save", screen: "Autopilot › \(section)")
            for _ in 0..<6 { app.swipeDown() }
            backButton(app).tap()
            _ = waitGone(app.navigationBars[section], timeout: 5)
        }
    }

    @MainActor
    func testNewIngredientAfterScrolling() async throws {
        let name = "Lemon Rice \(Int.random(in: 100...999))"
        let own = try await QAOwnHousehold.make("cover-ingredient", recipe: name)
        let app = launchSignedIn(as: own)
        openRecipePage(app, name)
        app.buttons["More"].firstMatch.tap()
        app.buttons["Edit Recipe"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Edit Recipe"].waitForExistence(timeout: 5), "Edit Recipe didn’t open")
        let add = app.buttons["Add Ingredient"].firstMatch
        reveal(add, in: app)
        add.tap()
        XCTAssertTrue(app.navigationBars["New Ingredient"].waitForExistence(timeout: 5), "New Ingredient didn’t open")
        app.buttons["2"].firstMatch.tap()
        app.buttons["Next"].firstMatch.tap()
        app.typeText("Garlic")
        putKeyboardAway(app)
        assertReachableAtTheEnd(app, "Done", screen: "New Ingredient")
    }

    @MainActor
    func testPantryAddAndEditAfterScrolling() async throws {
        let own = try await QAOwnHousehold.make("cover-pantry")
        try await own.addToPantry("Basmati Rice", quantity: "2", unit: "lb")
        let app = launchSignedIn(as: own)
        app.buttons["Pantry"].firstMatch.tap()

        // Add to Pantry.
        let add = app.buttons["Add Item"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10), "The Pantry has no Add Item")
        add.tap()
        let name = app.textFields["pantry.name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5), "Add to Pantry didn’t open")
        name.typeText("Olive Oil")
        putKeyboardAway(app)
        assertReachableAtTheEnd(app, "Add", screen: "Add to Pantry")
        for _ in 0..<6 { app.swipeDown() }
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(waitGone(app.navigationBars["Add to Pantry"], timeout: 5), "Cancel didn’t close Add to Pantry")

        // An item's editor.
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Basmati Rice'")).firstMatch
        reveal(row, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Basmati Rice isn’t in the Pantry")
        // The row opens the item's editor.
        row.tap()
        XCTAssertTrue(app.navigationBars["Basmati Rice"].waitForExistence(timeout: 5), "The item’s editor didn’t open")
        putKeyboardAway(app)
        assertReachableAtTheEnd(app, "Save", screen: "Pantry item editor")
    }

    @MainActor
    func testStoreSettingsAfterScrolling() async throws {
        let own = try await QAOwnHousehold.make("cover-store", recipe: "")
        try await own.shopAtWalmart()
        let app = launchSignedIn(as: own, environment: ["QA_FAKE_WALMART": "1"])
        app.buttons["Shop"].firstMatch.tap()

        // Store Settings › the Walmart store's form.
        let options = app.buttons["Shop Options"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 10), "No Shop Options")
        options.tap()
        app.buttons["Store Settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Store Settings"].waitForExistence(timeout: 10), "Store Settings didn’t open")
        let walmart = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Walmart'")).firstMatch
        XCTAssertTrue(walmart.waitForExistence(timeout: 10), "No Walmart in Store Settings")
        walmart.tap()
        sleep(2)
        putKeyboardAway(app)
        assertReachableAtTheEnd(app, "Save", screen: "Store Settings › Walmart")
    }

    // MARK: - Helpers

    /// Puts the keyboard away the way a person would: its Done bar when it has one, else a tap
    /// outside the field (every sheet here uses keyboardDismissal, which puts the keyboard away on
    /// a tap that lands outside a text field), else Return.
    ///
    /// On the Duo's cover screen Add to Pantry opens with the keyboard up on Name and no Done bar
    /// (build 124 matrix c124-y-1, both Duo configs; Hark's build 123 shot pantry-add-an-item shows
    /// the same). The old fallbacks failed there: Return only moved on to Amount, and the "title"
    /// it tapped was the Pantry screen's, behind the sheet (hit point {-1, -1}).
    @MainActor
    private func putKeyboardAway(_ app: XCUIApplication) {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.waitForExistence(timeout: 2) else { return }
        // The bar's Done is the lowest Done resting just above the keyboard (the sheet's own Done,
        // if any, is up in its bar), found by its frame and tapped at its middle.
        func doneBar() -> XCUIElement? {
            let top = keyboard.exists ? keyboard.frame.minY : app.frame.maxY
            return app.buttons.matching(NSPredicate(format: "label == 'Done'")).allElementsBoundByIndex
                .filter {
                    let frame = $0.frame
                    return !frame.isEmpty && frame.minY >= top - 100 && frame.maxY <= top + 8
                        && app.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
                }
                .max { $0.frame.minY < $1.frame.minY }
        }
        if let bar = doneBar() {
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if waitGone(keyboard, timeout: 2) { return }
        }
        // No keyboard is already put away: its frame can't be asked for then (build 124: "No
        // matches found for Keyboard" when it left the tree just after the wait gave up).
        guard keyboard.exists else { return }
        print("QA-INFO: no keyboard Done bar that worked; keyboard top \(keyboard.frame.minY)")
        // A tap outside the field: the form's left margin, beside the rows (they start 16 to 20
        // points in), just under the sheet's bar, where nothing else takes the tap.
        let screen = app.frame
        let barBottom = app.navigationBars.allElementsBoundByIndex.map(\.frame)
            .filter { !$0.isEmpty && $0.minY >= screen.minY && $0.minY < screen.minY + screen.height * 0.2 }
            .map(\.maxY).max() ?? screen.minY + screen.height * 0.12
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 6, dy: barBottom + 40))
            .tap()
        if waitGone(keyboard, timeout: 2) || !keyboard.exists { return }
        // Return, then the Done bar the next field may bring (Add to Pantry's Amount has one).
        app.typeText("\n")
        if waitGone(keyboard, timeout: 2) || !keyboard.exists { return }
        doneBar()?.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        _ = waitGone(keyboard, timeout: 2)
    }

    /// Scrolls the sheet to its end, keeps a shot, and finds `title` on screen and tappable: the
    /// pinned button on the cover screen, the bar's anywhere else.
    @MainActor
    @discardableResult
    private func assertReachableAtTheEnd(_ app: XCUIApplication, _ title: String, screen: String) -> XCUIElement? {
        // The keyboard up keeps the form from scrolling: the check would prove nothing.
        XCTAssertFalse(app.keyboards.firstMatch.exists, "\(screen): the keyboard is still up")
        for _ in 0..<8 { app.swipeUp(velocity: .fast) }
        sleep(1)
        snap(app, "Cover screen › \(screen), scrolled to the end (\(mode))", unique: false)
        let pinned = app.buttons[Self.pinnedID].firstMatch
        let candidates =
            [pinned] + app.buttons.matching(NSPredicate(format: "label == %@", title)).allElementsBoundByIndex
        let reachable = candidates.first { button in
            button.exists && button.isHittable && !button.frame.isEmpty && app.frame.contains(button.frame)
        }
        XCTAssertNotNil(reachable, "\(screen): \(title) can’t be reached once the sheet is scrolled to its end")
        return reachable
    }

    /// Opens the recipe's page from the Menu.
    @MainActor
    private func openRecipePage(_ app: XCUIApplication, _ name: String) {
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name))
        if !rows.firstMatch.waitForExistence(timeout: 10) { reveal(rows.firstMatch, in: app) }
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5), "\(name) isn’t on the Menu")
        // The recipe can show twice on a new household's Menu: tap one well on screen, and the
        // next if that didn't open the page.
        let more = app.buttons["More"].firstMatch
        let cooking = app.buttons["Start Cooking"].firstMatch
        let screen = app.frame
        for row in rows.allElementsBoundByIndex where !cooking.exists {
            let frame = row.frame
            guard frame.minY > screen.minY + screen.height * 0.2, frame.maxY < screen.maxY - screen.height * 0.1 else {
                continue
            }
            row.tap()
            _ = cooking.waitForExistence(timeout: 8)
        }
        if !cooking.exists { rows.firstMatch.tap() }
        XCTAssertTrue(cooking.waitForExistence(timeout: 10) && more.exists, "The recipe page didn’t open")
    }
}
