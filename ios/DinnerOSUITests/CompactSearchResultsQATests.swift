import XCTest

/// Search results are short rows (Merrill, build 128): "one pot italian" showed full Menu cards,
/// one result per screen, under the rows above All Meals. While a search is typed, nothing above
/// the results shows, each result is a short row, and six or more fit on a small iPhone.
/// Clearing the search brings the Menu back.
final class CompactSearchResultsQATests: XCTestCase {
    private var problems: [String] = []

    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 300
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    @MainActor
    func testSearchResultsAreCompactRows() throws {
        let app = launchSignedIn()
        let field = app.textFields["PinnedSearchField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30), "No search field on the Menu")
        let sectionsBefore = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'menu.section.'")).count

        field.tap()
        field.typeText("chiken")
        let done = app.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 3), done.isHittable { done.tap() }

        let rows = app.otherElements.matching(identifier: "SearchResultRow")
        if !rows.firstMatch.waitForExistence(timeout: 15) {
            problems.append("No result rows for chiken")
        }
        snap(app, "Menu › Compact search results (\(mode))")

        // Nothing above the results.
        let sections = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'menu.section.'"))
        for index in 0..<sections.count where sections.element(boundBy: index).isHittable {
            problems.append("A Menu section shows above the results: \(sections.element(boundBy: index).identifier)")
        }
        if let first = rows.allElementsBoundByIndex.first, first.exists {
            let gap = first.frame.minY - field.frame.maxY
            if gap > 80 {
                problems.append("The first result is \(Int(gap)) points below the search field")
            }
            // Six rows fit between the field and the bottom of the window.
            let window = app.windows.firstMatch.frame
            let room = window.maxY - field.frame.maxY - 100
            if first.frame.height * 6 > room {
                problems.append(
                    "A row is \(Int(first.frame.height)) points tall; six need \(Int(first.frame.height * 6)) of \(Int(room))"
                )
            }
            // Each row adds to the week or says it's there.
            if first.buttons.count == 0 {
                problems.append("The first row has no Add button")
            }
        }

        // Clearing the search brings the Menu back.
        field.tap()
        let clear = app.buttons["Clear"].firstMatch
        if clear.waitForExistence(timeout: 3) { clear.tap() }
        if done.waitForExistence(timeout: 3), done.isHittable { done.tap() }
        sleep(2)
        let sectionsAfter = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'menu.section.'")).count
        if sectionsBefore > 0, sectionsAfter == 0 {
            problems.append("The Menu sections didn’t come back after clearing the search")
        }
        snap(app, "Menu › Search cleared (\(mode))")

        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }
}
