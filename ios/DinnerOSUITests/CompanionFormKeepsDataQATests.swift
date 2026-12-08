import XCTest

/// A new companion keeps what was typed when its Recipes picker closes (Merrill, Dec 6): he typed
/// a name, opened Recipes, swiped down to go back, and the whole form closed with his entries.
/// The form is now pushed in the Companions stack and the picker pushes inside it, so Back (or a
/// swipe down) returns to the form with everything kept, and Save still works.
///
/// A household of the test's own, with one recipe to pick.
final class CompanionFormKeepsDataQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    @MainActor
    func testTheFormKeepsItsDataAfterTheRecipesPicker() throws {
        let run = Int.random(in: 10000...99999)
        let recipe = "Black Bean Tacos \(run)"
        let companion = "Tortilla Chips \(run)"
        let own = try ownHousehold("companionform", recipe: recipe)
        let app = launchSignedIn(as: own)

        app.buttons["Week Menu"].tap()
        let companionsItem = app.buttons["Companions"].firstMatch
        XCTAssertTrue(companionsItem.waitForExistence(timeout: 5), "No Companions in the Week Menu")
        companionsItem.tap()
        XCTAssertTrue(app.navigationBars["Companions"].waitForExistence(timeout: 10), "Companions didn’t open")

        // A name and a cuisine.
        app.buttons["Add a Companion"].firstMatch.tap()
        let name = app.textFields["CompanionName"]
        XCTAssertTrue(name.waitForExistence(timeout: 10), "The companion form didn’t open")
        name.tap()
        name.typeText(companion)
        let cuisine = app.buttons["Mexican"].firstMatch
        reveal(cuisine, in: app)
        XCTAssertTrue(cuisine.waitForExistence(timeout: 10), "No Mexican chip")
        cuisine.tap()

        // Recipes, pick the recipe, then Back.
        openRecipes(app)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", recipe)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "\(recipe) isn’t in the Recipes picker")
        row.tap()
        snap(app, "Companion form › Recipes picked (\(mode))")
        recipesBack(app).tap()
        assertFormKept(app, name: companion, recipe: recipe, after: "Back from Recipes")
        snap(app, "Companion form › Kept after Back (\(mode))")

        // Recipes again, and a swipe down instead of Back: the picker stays (it's pushed, not a
        // sheet), and Back then returns to the same form.
        openRecipes(app)
        // From the title, not the bar's middle: on an iPad the tab bar sits in the middle of the
        // navigation bar, and a swipe there switched to the Pantry tab.
        let bar = app.navigationBars["Recipes"]
        let title = bar.staticTexts["Recipes"]
        (title.exists ? title : bar).swipeDown()
        app.swipeDown()
        sleep(1)
        if app.navigationBars["Recipes"].exists {
            recipesBack(app).tap()
        }
        assertFormKept(app, name: companion, recipe: recipe, after: "a swipe down on Recipes")

        // A swipe down on the form itself doesn't close it either.
        let formBar = app.navigationBars["New Companion"]
        let formTitle = formBar.staticTexts["New Companion"]
        (formTitle.exists ? formTitle : formBar).swipeDown()
        sleep(1)
        assertFormKept(app, name: companion, recipe: recipe, after: "a swipe down on the form")
        XCTAssertFalse(
            app.navigationBars["New Companion"].buttons["Companions"].exists,
            "With unsaved edits the form still has a Back button a swipe can use")
        snap(app, "Companion form › Kept after a swipe down (\(mode))")

        // Save works and the companion is listed.
        app.buttons["CompanionSave"].tap()
        XCTAssertTrue(waitGone(app.buttons["CompanionSave"], timeout: 15), "The companion didn’t save")
        XCTAssertTrue(app.navigationBars["Companions"].waitForExistence(timeout: 10), "Save didn’t go back to the list")
        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", companion)).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10), "\(companion) isn’t in the list after Save")
        snap(app, "Companion form › Saved (\(mode))")
        app.terminate()
    }

    @MainActor
    private func openRecipes(_ app: XCUIApplication) {
        let recipes = app.buttons["CompanionRecipes"].firstMatch
        reveal(recipes, in: app)
        XCTAssertTrue(recipes.waitForExistence(timeout: 10), "No Recipes row on the form")
        recipes.tap()
        XCTAssertTrue(app.navigationBars["Recipes"].waitForExistence(timeout: 10), "The Recipes picker didn’t open")
    }

    @MainActor
    private func assertFormKept(_ app: XCUIApplication, name: String, recipe: String, after step: String) {
        XCTAssertTrue(
            app.navigationBars["New Companion"].waitForExistence(timeout: 10), "The form closed after \(step)")
        let field = app.textFields["CompanionName"]
        // The form scrolled down to Recipes; on a small iPhone the name is a few swipes up.
        // Dragged from a row on the form, not swiped across the app: on a landscape iPad the
        // app-wide swipe landed off the form and never scrolled it.
        for _ in 0..<8 where !field.exists {
            let anchor = app.buttons["CompanionRecipes"].firstMatch
            if anchor.exists, anchor.isHittable {
                let start = anchor.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 320)))
            } else {
                app.swipeDown()
            }
        }
        XCTAssertEqual(field.value as? String, name, "The name was lost after \(step)")
        let recipes = app.buttons["CompanionRecipes"].firstMatch
        reveal(recipes, in: app)
        XCTAssertTrue(recipes.label.contains(recipe), "The picked recipe was lost after \(step): \(recipes.label)")
        let cuisine = app.buttons["Mexican"].firstMatch
        reveal(cuisine, in: app)
        XCTAssertTrue(cuisine.isSelected, "The Mexican chip was unpicked after \(step)")
    }

    /// The picker's Back. Not the bar's first button: on an iPad the tab bar sits in the
    /// navigation bar, and after a swipe its first button can be a tab (Pantry).
    @MainActor
    private func recipesBack(_ app: XCUIApplication) -> XCUIElement {
        let bar = app.navigationBars["Recipes"]
        let back = bar.buttons["BackButton"]
        return back.exists ? back : bar.buttons.firstMatch
    }
}
