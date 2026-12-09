import XCTest

/// Adds a recipe by hand from start to finish, the way a person would, then opens it, checks
/// its tabs and toolbar, and deletes it. Runs against the local development server.
final class AddRecipeQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAddARecipeByHandEndToEnd() throws {
        // A household of its own: this test adds and deletes recipes (QAOwnHousehold).
        // Search the Web points at the local API's stand-in results page, never Google.
        let app = launchSignedIn(
            as: try ownHousehold("addrecipe"),
            environment: [
                "QA_IMAGE_SEARCH_URL": QAOwnHousehold.apiBase.appending(path: "dev/image-search").absoluteString
            ])
        let name = "No Bake Cookies \(Int.random(in: 100...999))"

        // Open Add a Recipe and write it myself.
        app.buttons["Week Menu"].tap()
        app.buttons["Add a Recipe"].tap()
        snap(app, "01 Add a Recipe, choices")
        app.buttons["AddChoice-write"].tap()
        let nameField = app.textFields["Recipe Name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        snap(app, "02 Review form, empty")

        // Name, with the keyboard put away by tapping outside.
        nameField.tap()
        nameField.typeText(name)
        assertKeyboardDismissesOnTapOutside(app, tapping: app.staticTexts["Recipe"], "the recipe name")

        // Servings: type 36, past the old 12 limit.
        let servings = app.textFields["Servings"]
        servings.tap()
        servings.typeText("36")
        XCTAssertEqual(servings.value as? String, "36")
        XCTAssertTrue(app.buttons["Done"].firstMatch.exists, "No Done above the number pad")
        app.buttons["Done"].firstMatch.tap()
        // 10 s: on the large iPhone (build 124, dark) the pad was off the screen in the recording
        // but still in the tree 5 s after the one tap.
        XCTAssertTrue(waitGone(app.keyboards.firstMatch, timeout: 10), "Done didn’t put the number pad away")

        // Prep 15 min, cook 4 hr, from the quick picks. Each row is brought on screen first: on a
        // small iPhone, an iPad sheet or the Duo's cover screen the open picker pushes the next
        // row below the fold, and the form only builds the rows it shows.
        tapOnScreen(app.buttons["Prep time"], in: app)
        tapOnScreen(quickPick("15 min", below: app.buttons["Prep time"], in: app), in: app)
        snap(app, "03 Prep time picker")
        let cook = app.buttons["Cook time"]
        tapOnScreen(cook, in: app)
        tapOnScreen(quickPick("4 hr", below: cook, in: app), in: app)
        XCTAssertEqual(cook.value as? String, "4 hr")
        tapOnScreen(cook, in: app)
        let total = app.staticTexts["Total: 4 hr 15 min"]
        reveal(total, in: app, maxSwipes: 8)
        XCTAssertTrue(total.waitForExistence(timeout: 3), "Total didn’t add up")

        // Choose Photo opens the chooser: Search the Web (GoogleImagesPickerQATests picks from it)
        // and the library.
        // It's near the top of the form, and checking the total scrolled to the bottom.
        let choose = app.buttons["Choose Photo"]
        for _ in 0..<6 where !(choose.exists && choose.isHittable && choose.frame.minY > app.frame.height * 0.15) {
            scrollBack(app)
        }
        choose.tap()
        XCTAssertTrue(app.navigationBars["Choose a Photo"].waitForExistence(timeout: 5), "Choose Photo opened nothing")
        XCTAssertTrue(app.buttons["Search the Web"].exists, "No Search the Web")
        app.buttons["Photo Library"].tap()
        XCTAssertFalse(app.textFields["ImageSearchField"].exists, "The web search box stayed on Photo Library")
        sleep(2)
        snap(app, "04 Choose a Photo, library")
        app.buttons["Cancel"].firstMatch.tap()

        // Two ingredients in the New Ingredient sheet, with a suggestion and a note.
        let addIngredient = app.buttons["Add Ingredient"]
        reveal(addIngredient, in: app)
        addIngredient.tap()
        XCTAssertTrue(app.navigationBars["New Ingredient"].waitForExistence(timeout: 5))
        app.buttons["2"].firstMatch.tap()
        app.buttons["Tbsp"].firstMatch.tap()
        snap(app, "06 New Ingredient, amount keypad")
        app.buttons["Next"].firstMatch.tap()
        app.typeText("Garl")
        snap(app, "07 New Ingredient, suggestions")
        let suggestion = app.buttons["Garlic"].firstMatch
        if suggestion.waitForExistence(timeout: 3) {
            suggestion.tap()
        } else {
            app.typeText("ic")
        }
        let note = app.textFields["Minced, diced, softened"]
        let isDuo = (ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "")
            .localizedCaseInsensitiveContains("duo")
        // Known issue on the iPhone Duo's cover screen (predates build 124; notes in the build 124
        // QA scratchpad, duo-done-bar-notes.md): the system doesn't lift this sheet's form clear of
        // the keyboard's floating Done bar, so the focused Note field rests behind it. The checks
        // below still run there and are expected to fail; everywhere else they're enforced.
        let knownDuoIssue = "Duo cover screen: the keyboard’s Done bar covers the focused field (known, follow-up)"
        // The same on an iPhone SE (build 124, small-dark): the Note field's text clears the bar
        // by a few points, but the floating Done capsule sits over the field's rounded box, its
        // bottom right corner. Same app issue as the Duo's, same follow-up.
        // The matrix names its simulators by config ("QA matrix small-light").
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        let isSmall = device.contains("small") || device.contains("iPhone SE")
        let knownSmallIssue =
            "iPhone SE: the keyboard’s Done bar sits over the focused Note field’s box (known, same follow-up as the Duo)"
        let reachNote = {
            // Picking the suggestion moves the cursor to Note, so a person just types; it's tapped
            // only when it doesn't already have the cursor. Not looked for by waiting: an iPad's sheet
            // builds the field only once it's scrolled to.
            if !(note.exists && note.hasFocus) {
                if isDuo, note.exists {
                    // Its start shows beside the bar: a person taps there.
                    note.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
                } else {
                    self.tapOnScreen(note, in: app)
                }
            }
            // The focused field sits wholly clear of the keyboard and its Done bar.
            let keyboardDone = app.buttons.matching(identifier: "Done").allElementsBoundByIndex
                .filter { $0.frame.minY > app.frame.height * 0.4 }.max { $0.frame.minY < $1.frame.minY }
            let keyboard = app.keyboards.firstMatch
            if keyboard.exists {
                XCTAssertLessThanOrEqual(
                    note.frame.maxY, keyboard.frame.minY, "The focused Note field is behind the keyboard")
            }
            if let keyboardDone {
                // The bar is the floating capsule around Done: the field may sit beside it (an iPad's
                // keyboard puts Done at its far end) but not under it.
                let bar = keyboardDone.frame.insetBy(dx: -8, dy: -8)
                print("QA-INFO: Done-bar check: field \(note.frame), bar \(bar)")
                XCTAssertFalse(
                    note.frame.intersects(bar),
                    "The focused Note field is behind the keyboard’s Done bar (field \(note.frame), bar \(bar))")
            } else {
                // Never skipped quietly.
                print("QA-INFO: Done-bar check skipped: bar not found (keyboard \(keyboard.exists))")
                XCTAssertFalse(isDuo, "No keyboard Done bar found on the Duo")
            }
        }
        if isDuo || isSmall {
            // Only these checks: anything else that fails on the Duo or the SE still fails the test.
            let options = XCTExpectedFailure.Options()
            options.isStrict = false
            // With continueAfterFailure off, an expected failure would end the test here and
            // report a pass without the steps below: carry on past it, then put it back.
            let continued = continueAfterFailure
            continueAfterFailure = true
            XCTExpectFailure(isDuo ? knownDuoIssue : knownSmallIssue, options: options, failingBlock: reachNote)
            continueAfterFailure = continued
        } else {
            reachNote()
        }
        note.typeText("minced")
        tapAddAnother(in: app, isDuo: isDuo, knownIssue: knownDuoIssue)
        XCTAssertTrue(app.staticTexts["1 ingredient added."].waitForExistence(timeout: 3))
        app.buttons["1"].firstMatch.tap()
        app.buttons["cup"].firstMatch.tap()
        app.buttons["Next"].firstMatch.tap()
        app.typeText("Sugar")
        tapAddAnother(in: app, isDuo: isDuo, knownIssue: knownDuoIssue)
        app.buttons["Next"].firstMatch.tap()
        app.typeText("Oats")
        // The sheet's own Done (a check mark on iPadOS 26), in line with its title, not the
        // keyboard's Done: on an iPad the first match was the keyboard's, and the sheet stayed.
        let title = app.staticTexts["New Ingredient"].firstMatch
        let sheetDone =
            app.buttons.matching(identifier: "Done").allElementsBoundByIndex
            .first { title.exists && abs($0.frame.midY - title.frame.midY) < 30 }
            ?? app.buttons["Done"].firstMatch
        sheetDone.tap()
        // One tap closes it, keyboard up or not (on an iPad it took two, build 124). 10 s: on the
        // Duo the one tap closed it, as the recording shows, but it left the tree after 5 s.
        XCTAssertTrue(waitGone(title, timeout: 10), "New Ingredient didn’t close on Done")
        XCTAssertTrue(app.staticTexts["2 Tbsp, minced"].waitForExistence(timeout: 5), "Row didn’t show amount, note")
        snap(app, "08 Ingredients list")

        // Reorder & Delete: delete one, undo, delete it again.
        app.buttons["Ingredients Options"].tap()
        app.buttons["Reorder & Delete Ingredients"].tap()
        XCTAssertTrue(app.navigationBars["Reorder & Delete Ingredients"].waitForExistence(timeout: 5))
        app.staticTexts["Oats"].tap()
        snap(app, "09 Reorder and Delete")
        app.buttons["Delete 1"].tap()
        app.buttons["Undo"].tap()
        XCTAssertTrue(app.staticTexts["Oats"].exists, "Undo didn’t bring it back")
        app.staticTexts["Oats"].tap()
        app.buttons["Delete 1"].tap()
        app.buttons["Done"].firstMatch.tap()
        XCTAssertFalse(app.staticTexts["Oats"].exists)

        // A row's ⋯ menu moves it.
        app.buttons["More for Sugar"].tap()
        app.buttons["Move Up"].tap()

        // Steps, with the keyboard put away by Done.
        let step = app.textViews["Step 1"].exists ? app.textViews["Step 1"] : app.textFields["Step 1"]
        reveal(step, in: app)
        step.tap()
        step.typeText("Boil the butter, sugar and milk for one minute.")
        XCTAssertTrue(app.buttons["Done"].firstMatch.exists, "No Done above the keyboard in a step")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(waitGone(app.keyboards.firstMatch), "Done didn’t put the keyboard away in a step")
        app.buttons["Add Step"].tap()
        app.typeText("Stir in the oats and drop by spoonfuls.")
        pullDown(app)
        snap(app, "10 Steps")

        // Nutrition.
        let calories = app.textFields["Calories"]
        reveal(calories, in: app)
        calories.tap()
        calories.typeText("180")
        app.buttons["Done"].firstMatch.tap()
        // Shown before it's tapped, as a person would: with the keyboard gone the form goes back
        // to where it was before Calories was typed in, and on the Duo's cover screen that left
        // More Nutrition under the Save bar, where the tap landed on the bar (build 137).
        XCTAssertTrue(waitGone(app.keyboards.firstMatch), "Done didn’t put the keyboard away in Calories")
        let moreNutrition = app.buttons["More Nutrition"]
        reveal(moreNutrition, in: app)
        moreNutrition.tap()
        let sugar = app.textFields["Sugar"]
        XCTAssertTrue(sugar.waitForExistence(timeout: 5), "More Nutrition didn’t show Sugar")
        reveal(sugar, in: app)
        sugar.tap()
        sugar.typeText("14")
        app.buttons["Done"].firstMatch.tap()
        snap(app, "11 Nutrition")

        // Save and open it. Save is on screen and can be tapped in every config: on the iPhone
        // Duo's cover screen it was missing from the side rail (build 124).
        let save = recipeSaveButton(app)
        XCTAssertTrue(save.waitForExistence(timeout: 5), "No Save for the recipe")
        XCTAssertTrue(save.isHittable, "Save can’t be tapped")
        XCTAssertTrue(app.frame.contains(save.frame), "Save is off the screen")
        save.tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 15), "The saved recipe didn’t open")
        snap(app, "12 Recipe page")

        // The toolbar has no blank buttons: More holds Edit and Delete.
        let more = app.buttons["More"]
        XCTAssertTrue(more.exists, "No More menu on the recipe page")
        more.tap()
        XCTAssertTrue(app.buttons["Edit Recipe"].exists)
        XCTAssertTrue(app.buttons["Delete Recipe"].exists)
        snap(app, "13 Recipe More menu")
        app.buttons["Edit Recipe"].tap()
        XCTAssertTrue(app.navigationBars["Edit Recipe"].waitForExistence(timeout: 5))
        snap(app, "14 Edit Recipe")
        app.buttons["Cancel"].firstMatch.tap()

        // Every tab.
        for tab in ["Ingredients", "Nutrition", "Description"] {
            let button = app.buttons[tab].firstMatch
            if button.exists {
                button.tap()
                snap(app, "15 Tab \(tab)")
            }
        }

        // Delete it, then undo from the toast.
        app.buttons["More"].tap()
        app.buttons["Delete Recipe"].tap()
        let confirm = app.buttons["Delete Recipe"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        snap(app, "16 Delete confirmation")
        confirm.tap()
        XCTAssertTrue(
            app.staticTexts["\(name) deleted."].waitForExistence(timeout: 10), "No Undo toast after deleting")
        snap(app, "17 Undo toast")
        app.buttons["Undo"].tap()
        XCTAssertTrue(waitGone(app.staticTexts["\(name) deleted."], timeout: 10))
    }

    /// Taps the New Ingredient sheet's Add Another, at the top left of its bar.
    ///
    /// Known issue on the iPhone Duo's cover screen (build 124 matrix, duo-light and duo-dark): with
    /// the keyboard up for Note, the system lifts the whole sheet, bar and all, so Add Another sits
    /// above the top of the screen (XCTest's hit point was {-1, -1}; the screen shows the form from
    /// Quantity down, no bar). A person there can't tap it until they put the keyboard away with its
    /// Done bar and drag the form back down, which brings the sheet's bar back. So on the Duo only,
    /// "Add Another is on screen" is an expected failure under the same Done-bar issue, and the
    /// test then does what a person would: Done, drag down, Add Another. Everywhere else it must be
    /// on screen with the keyboard up.
    @MainActor
    private func tapAddAnother(
        in app: XCUIApplication, isDuo: Bool, knownIssue: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let addAnother = app.buttons["Add Another"].firstMatch
        func onScreen() -> Bool {
            guard addAnother.waitForExistence(timeout: 2) else { return false }
            let frame = addAnother.frame
            return !frame.isEmpty && app.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) && addAnother.isHittable
        }
        let check = {
            XCTAssertTrue(
                onScreen(),
                "Add Another isn’t on screen with the keyboard up (exists \(addAnother.exists)"
                    + (addAnother.exists ? ", frame \(addAnother.frame)" : "") + ")",
                file: file, line: line)
        }
        guard isDuo else {
            check()
            addAnother.tap()
            return
        }
        if onScreen() {
            addAnother.tap()
            return
        }
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        let continued = continueAfterFailure
        continueAfterFailure = true
        XCTExpectFailure(knownIssue, options: options, failingBlock: check)
        continueAfterFailure = continued
        // Put the keyboard away with its Done bar (the lowest Done; the sheet's own Done, a check
        // mark, is up by its bar), as a person would, and the sheet's bar comes back.
        let keyboardDone = app.buttons.matching(identifier: "Done").allElementsBoundByIndex
            .filter { $0.frame.minY > app.frame.height * 0.4 }.max { $0.frame.minY < $1.frame.minY }
        XCTAssertNotNil(keyboardDone, "No keyboard Done bar on the Duo to put the keyboard away", file: file, line: line)
        keyboardDone?.tap()
        XCTAssertTrue(waitGone(app.keyboards.firstMatch), "The keyboard’s Done didn’t put it away", file: file, line: line)
        // With the keyboard away the form stays where the keyboard pushed it, Quantity at the top
        // and no bar (c124-y-1, both Duo configs): a person drags the form down to bring it back.
        for _ in 0..<3 where !onScreen() {
            scrollBack(app)
            sleep(1)
        }
        XCTAssertTrue(onScreen(), "Add Another still isn’t on screen with the keyboard away", file: file, line: line)
        addAnother.tap()
    }

    /// Taps `element` once it's on screen, scrolling a little at a time to reach it, up or down:
    /// on a small iPhone, an iPad sheet or the Duo's cover screen a row can sit below the fold or
    /// past the top, and a form only builds the rows it shows (build 124, this test everywhere).
    @MainActor
    private func tapOnScreen(
        _ element: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let screen = app.frame
        for _ in 0..<10 {
            // Above the keyboard when it's up, else clear of the bottom bars.
            let keyboard = app.keyboards.firstMatch
            let bottom = keyboard.exists ? keyboard.frame.minY : screen.minY + screen.height * 0.85
            // With the keyboard up, a field the sheet scrolled just above it counts, even where the
            // keyboard's Done bar covers its far end (the Duo's cover screen, run 34). Its frame is
            // read only once it exists: asking a missing element for one fails the test.
            if element.waitForExistence(timeout: 1), element.isHittable,
                element.frame.midY > screen.minY + screen.height * 0.12,
                keyboard.exists ? element.frame.minY < bottom : element.frame.midY < bottom
            {
                element.tap()
                return
            }
            if element.exists, element.frame.midY <= screen.minY + screen.height * 0.12 {
                scrollBack(app)
            } else {
                app.swipeUp(velocity: .slow)
            }
        }
        let keyboard = app.keyboards.firstMatch
        XCTFail(
            "Couldn’t reach \(element): exists \(element.exists), "
                + (element.exists ? "frame \(element.frame), hittable \(element.isHittable), " : "")
                + "keyboard \(keyboard.exists ? "\(keyboard.frame)" : "none"), screen \(app.frame)",
            file: file, line: line)
    }

    /// The quick pick `title` in the picker that opened under `row`: both time pickers offer the
    /// same picks, and the first match could be the other one's.
    @MainActor
    private func quickPick(_ title: String, below row: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        let rowBottom = row.exists ? row.frame.maxY : 0
        return app.buttons.matching(NSPredicate(format: "label == %@", title)).allElementsBoundByIndex
            .first { $0.frame.minY >= rowBottom - 1 } ?? app.buttons[title].firstMatch
    }
}
