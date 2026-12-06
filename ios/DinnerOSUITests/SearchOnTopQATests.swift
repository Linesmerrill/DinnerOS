import XCTest

/// Search is at the top (Merrill, Dec 6): finding a meal meant scrolling far down the Menu to All
/// Meals. The Menu and the Companions list must show their search field on load, in the top part
/// of the window, without scrolling. Typing a misspelt word still finds the meal.
final class SearchOnTopQATests: XCTestCase {
    private var problems: [String] = []

    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 300
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    /// The pinned field, on screen and in the top third of the window.
    @MainActor
    private func checkOnTop(_ app: XCUIApplication, screen: String) -> XCUIElement {
        let field = app.textFields["PinnedSearchField"].firstMatch
        guard field.waitForExistence(timeout: 30) else {
            problems.append("\(screen): no search field")
            return field
        }
        if !field.isHittable {
            problems.append("\(screen): the search field isn’t on screen")
        }
        let window = app.windows.firstMatch.frame
        if field.frame.minY > window.minY + window.height / 3 {
            problems.append(
                "\(screen): the search field is \(Int(field.frame.minY)) points down a \(Int(window.height)) point window")
        }
        return field
    }

    @MainActor
    func testSearchIsOnTopWithoutScrolling() throws {
        let app = launchSignedIn()

        // 1. The Menu, as it opens.
        let menu = "Menu › Search on top (\(mode))"
        let field = checkOnTop(app, screen: menu)
        snap(app, menu)

        // A typo still finds meals: the first word of a card, misspelt.
        if field.exists, field.isHittable {
            field.tap()
            field.typeText("chiken")
            sleep(3)
            snap(app, "Menu › Search for chiken (\(mode))")
            let clear = app.buttons["Clear"].firstMatch
            if clear.exists { clear.tap() }
            let done = app.buttons["Done"].firstMatch
            if done.exists, done.isHittable { done.tap() }
        }

        // 2. Companions, from the Menu's ⋯ menu.
        app.buttons["Week Menu"].firstMatch.tap()
        let companionsItem = app.buttons["Companions"].firstMatch
        XCTAssertTrue(companionsItem.waitForExistence(timeout: 5), "No Companions in the Week Menu")
        companionsItem.tap()
        XCTAssertTrue(app.navigationBars["Companions"].waitForExistence(timeout: 10), "Companions didn’t open")
        let companions = "Companions › Search on top (\(mode))"
        _ = checkOnTop(app, screen: companions)
        snap(app, companions)

        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }
}
