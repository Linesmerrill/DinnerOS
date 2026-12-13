import XCTest

/// A Shop line's ••• menu stays on the screen when its meal has a long name (issue 13). The
/// "Just for" and "Skip in" rows set the card's width, and with a 60-character name the card ran
/// past the left edge: section headers read "hange Product" and the icons were cut in half.
/// The made-up name below is not any household's.
///
/// Run it on a small and a large iPhone, an iPad and the Duo, in light and dark, and again with
/// `QA_TEXT_SIZE=large` for the largest text size (`scripts/qa-matrix.sh` does the configs).
final class ShopLongNameMenuQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    /// 60 characters, made up.
    private let longName = "Slow Roasted Imaginary Vegetable Casserole With Extra Crumbs"
    private let product = "Hot Salsa Verde"

    @MainActor
    func testALongMealNameKeepsTheMenuOnTheScreen() throws {
        let (name, product) = (longName, product)
        XCTAssertEqual(name.count, 60)
        let own = try ownHousehold("longnamemenu", recipe: "") { own in
            try await own.shopAtWalmart()
            let id = try await own.addRecipe(
                name, ingredients: [("Salsa", "8", "oz"), ("Flour tortillas", "6", nil)],
                steps: ["Warm the tortillas.", "Top with salsa."], cuisine: "Mexican")
            try await own.plan(id, weeksAhead: 0)
            let salsa = try await own.groceryItems(weeksAhead: 0).first { $0.name == "Salsa" }
            let key = try XCTUnwrap(salsa?.key, "Salsa isn’t on the grocery list")
            try await own.chooseWalmartProduct(key: key, productID: "900000002", name: product, size: "16", unit: "oz")
        }
        // The largest text size, when asked for: the plain launch is Default.
        let largest = ProcessInfo.processInfo.environment["QA_TEXT_SIZE"] == "large"
        let app = launchSignedIn(
            as: own, environment: ["QA_FAKE_WALMART": "1"],
            arguments: largest
                ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : [])
        app.buttons["Shop"].firstMatch.tap()
        let size = largest ? "largest text" : "default text"

        let options = app.buttons["Options for Salsa"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 30), "No Salsa row on Shop")
        reveal(options, in: app)
        options.tap()
        XCTAssertTrue(
            MenuFitQAChecks.card(in: app).waitForExistence(timeout: 5), "The Salsa menu didn’t open")

        // The card, whole inside the screen: not past the leading edge, nor the trailing one.
        let screen = app.frame
        let card = MenuFitQAChecks.card(in: app).frame
        XCTAssertGreaterThanOrEqual(
            card.minX, screen.minX, "The menu runs off the leading edge: card \(card), screen \(screen)")
        XCTAssertLessThanOrEqual(card.maxX, screen.maxX, "The menu runs off the trailing edge: card \(card)")
        // Every header and row whole, inside the card (an icon or header is never cut).
        let header = app.staticTexts["Change Product"].firstMatch
        XCTAssertTrue(header.exists, "The menu has no Change Product heading")
        let skipHeader = app.staticTexts["Already Have It"].firstMatch
        for element in [header, skipHeader] where element.exists {
            XCTAssertTrue(
                card.insetBy(dx: -1, dy: -1).contains(element.frame),
                "\(element.label) is cut off: \(element.frame) in card \(card)")
        }
        let rows = MenuFitQAChecks.openCard(in: app)?.rows ?? []
        XCTAssertFalse(rows.isEmpty, "The menu has no rows")
        for row in rows {
            XCTAssertGreaterThanOrEqual(row.frame.minX, screen.minX, "\(row.label) starts off the screen: \(row.frame)")
            XCTAssertLessThanOrEqual(row.frame.maxX, screen.maxX, "\(row.label) ends off the screen: \(row.frame)")
        }
        XCTAssertTrue(
            app.buttons["Just for \(name)"].firstMatch.exists, "The menu has no row for the long-named meal")
        assertMenuFits(in: app, menu: "the long-named meal’s menu")
        snap(app, "Shop › Change Product menu, 60-character meal name (\(size), \(mode))")
    }
}
