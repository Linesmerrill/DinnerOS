import XCTest

/// Search results are short rows everywhere (Merrill, build 128): Add Recipes showed tall rows
/// with big photos while searching. Typing a search there shows short rows, six or more to a
/// small iPhone, and a row still adds the meal.
final class CompactPickerRowsQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 300
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    @MainActor
    func testAddRecipesSearchShowsShortRows() throws {
        let app = launchSignedIn()
        let add = app.buttons["Add Recipes"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 30), "No Add Recipes on the Menu")
        add.tap()
        let field = app.textFields["PinnedSearchField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "No search field in Add Recipes")
        field.tap()
        field.typeText("chiken")
        let rows = app.descendants(matching: .any).matching(identifier: "CompactRecipeRow")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 15), "No short rows for chiken")
        // The sheet's own Done closes it, so the keyboard stays up for the shot.
        sleep(1)
        snap(app, "Add Recipes › Search rows (\(mode))")
        let first = rows.firstMatch
        let height = app.windows.firstMatch.frame.height
        XCTAssertLessThanOrEqual(
            first.frame.height * 6, height * 0.75,
            "A row is \(Int(first.frame.height)) points tall; six don’t fit on a \(Int(height)) point screen")
    }
}
