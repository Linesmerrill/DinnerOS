import XCTest

/// Buy or make one sauce (Merrill, Dec 6): the app told him to make Szechuan sauce from parts.
/// A sauce on a meal's ingredients shows Buy by default; Make It Yourself flips that one sauce,
/// and Buy It flips it back.
final class BuyOrMakeQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 300
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    @MainActor
    func testASauceIsBoughtAndCanBeMadeInstead() throws {
        let app = launchSignedIn()
        let field = app.textFields["PinnedSearchField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30), "No search field on the Menu")
        field.tap()
        field.typeText("szechuan lo mein")
        let done = app.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 3), done.isHittable { done.tap() }
        let row = app.otherElements.matching(identifier: "SearchResultRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "No result for szechuan lo mein")
        row.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["Start Cooking"].firstMatch.waitForExistence(timeout: 10), "The recipe didn’t open")

        // The page opens on its Description tab.
        // Let the page settle first: tapped while it lays out, the tab moves under the tap.
        let tab = app.buttons["recipeTab.ingredients"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "No Ingredients tab")
        // On a small iPhone the tabs sit under the photo, below the bar: bring them up first.
        for _ in 0..<4 where !tab.isHittable {
            app.scrollViews.firstMatch.swipeUp(velocity: .slow)
        }
        for _ in 0..<3 where !tab.isSelected {
            sleep(1)
            if tab.isHittable { tab.tap() }
        }
        let control = app.descendants(matching: .any).matching(identifier: "BuyOrMake").firstMatch
        let sauce = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Szechuan Paste'")).firstMatch
        // Drag the list until the sauce sits mid-screen, clear of the bottom bar.
        let window = app.windows.firstMatch
        for _ in 0..<12 where !(control.exists && control.frame.maxY < window.frame.height * 0.6) {
            let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
            start.press(
                forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)))
        }
        snap(app, "Recipe › Ingredients (\(mode))")
        if !control.exists {
            let rows = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS[c] 'szechuan'")).allElementsBoundByIndex
                .map { "\($0.elementType.rawValue) \($0.identifier) \($0.label)" }
            XCTFail("No Buy or Make on the sauce. Sauce row shown: \(sauce.exists). Szechuan elements: \(rows)")
            return
        }
        XCTAssertTrue(control.label.contains("you buy it"), "The sauce isn’t bought by default: \(control.label)")
        snap(app, "Recipe › Sauce bought (\(mode))")

        control.tap()
        let make = app.buttons["Make It Yourself"].firstMatch
        XCTAssertTrue(make.waitForExistence(timeout: 5), "No Make It Yourself")
        make.tap()
        let made = NSPredicate(format: "label CONTAINS 'you make it'")
        expectation(for: made, evaluatedWith: control)
        waitForExpectations(timeout: 15)
        snap(app, "Recipe › Sauce made (\(mode))")

        control.tap()
        let buy = app.buttons["Buy It"].firstMatch
        XCTAssertTrue(buy.waitForExistence(timeout: 5), "No Buy It")
        buy.tap()
        expectation(for: NSPredicate(format: "label CONTAINS 'you buy it'"), evaluatedWith: control)
        waitForExpectations(timeout: 15)
    }
}
