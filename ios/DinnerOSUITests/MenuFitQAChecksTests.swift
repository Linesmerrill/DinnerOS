import XCTest

/// The menu fit check's own logic, with no app: a row is fine only whole on the screen, above
/// the tab bar with room to spare, and inside the part of the menu that shows.
final class MenuFitQAChecksTests: XCTestCase {
    /// An iPhone SE: 375 by 667, the tab bar's top at 585.
    private let screen = CGRect(x: 0, y: 0, width: 375, height: 667)
    private let bottom: CGFloat = 585

    private func problems(_ frame: CGRect?, viewport: CGRect? = nil) -> [String] {
        MenuFitQAChecks.problems(
            "its last row", frame: frame, screen: screen, bottom: bottom, viewport: viewport, menu: "Menu › ⋯")
    }

    func testARowWholeAboveTheTabBarFits() {
        XCTAssertEqual(problems(CGRect(x: 100, y: 400, width: 250, height: 44)), [])
        // Its bottom 4 points above the tab bar is still clear of it.
        XCTAssertEqual(problems(CGRect(x: 100, y: 537, width: 250, height: 44)), [])
    }

    func testARowFlushWithOrUnderTheTabBarDoesnt() {
        XCTAssertEqual(problems(CGRect(x: 100, y: 540, width: 250, height: 44)).count, 1)
        XCTAssertEqual(problems(CGRect(x: 100, y: 620, width: 250, height: 44)).count, 1)
        // Past the bottom of the screen.
        XCTAssertEqual(problems(CGRect(x: 100, y: 700, width: 250, height: 44)).count, 1)
    }

    func testARowScrolledOutOfTheMenuDoesnt() {
        // The card shows 100 to 500; the row is drawn below that, inside the card's scroll view.
        let viewport = CGRect(x: 100, y: 100, width: 250, height: 400)
        let shown = problems(CGRect(x: 100, y: 520, width: 250, height: 44), viewport: viewport)
        XCTAssertEqual(shown.count, 1)
        XCTAssertTrue(shown[0].contains("scrolled out"))
        XCTAssertEqual(problems(CGRect(x: 100, y: 450, width: 250, height: 44), viewport: viewport), [])
    }

    func testAMissingRowIsAProblem() {
        XCTAssertEqual(problems(nil), ["Menu › ⋯: its last row isn’t there"])
        XCTAssertEqual(problems(.zero), ["Menu › ⋯: its last row isn’t there"])
    }

    func testRowsAreToldApartByLabelAndPlace() {
        let a = MenuFitQAChecks.key("Remove", CGRect(x: 10.2, y: 20.4, width: 50, height: 44))
        let b = MenuFitQAChecks.key("Remove", CGRect(x: 10, y: 300, width: 50, height: 44))
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a, MenuFitQAChecks.key("Remove", CGRect(x: 10, y: 20, width: 80, height: 44)))
    }
}
