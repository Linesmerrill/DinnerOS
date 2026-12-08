import XCTest

/// Build 135: a bare count above one makes the ingredient's name plural on the recipe page
/// ("2" over "Red Onions", not "Red Onion"; Hark's recipe proofread, 637 lines). One or less,
/// an amount with a unit, and a name a count doesn't change keep the name as written.
final class PluralNamesQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    @MainActor
    func testACountAboveOneShowsThePluralName() async throws {
        let name = "Onion Tacos \(Int.random(in: 100...999))"
        let own = try await QAOwnHousehold.make("plural", recipe: "")
        let id = try await own.addRecipe(
            name,
            ingredients: [
                ("Red Onion", "2", nil), ("Lime", "3", nil), ("Red Bell Pepper", "2", nil), ("Lemon", "1", nil),
                ("Black Beans", "1", "can"), ("Broccoli", "2", nil),
            ],
            steps: ["Slice the onions and peppers.", "Warm the beans.", "Serve with lime and lemon."])
        try await own.plan(id, weeksAhead: 0)
        let app = launchSignedIn(as: own)
        openRecipePage(app, name)
        let tab = app.descendants(matching: .any)["recipeTab.ingredients"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "No Ingredients tab")
        tab.tap()
        sleep(1)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Recipe page › plural names (\(mode))"
        shot.lifetime = .keepAlways
        add(shot)
        for shown in ["Red Onions", "Limes", "Red Bell Peppers", "Lemon", "Broccoli", "Black Beans"] {
            let text = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", shown)).firstMatch
            if !text.exists { reveal(text, in: app) }
            XCTAssertTrue(text.exists, "No “\(shown)” on the recipe page")
        }
        for wrong in ["Red Onion", "Lime", "Red Bell Pepper", "Lemons", "Broccolis"] {
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label == %@", wrong)).firstMatch.exists, "“\(wrong)” shows on the recipe page")
        }
    }

    /// Opens the recipe's page from the Menu.
    @MainActor
    private func openRecipePage(_ app: XCUIApplication, _ name: String) {
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name))
        if !rows.firstMatch.waitForExistence(timeout: 10) { reveal(rows.firstMatch, in: app) }
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5), "\(name) isn’t on the Menu")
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
        XCTAssertTrue(cooking.waitForExistence(timeout: 10), "The recipe page didn’t open")
        sleep(2)
    }
}
