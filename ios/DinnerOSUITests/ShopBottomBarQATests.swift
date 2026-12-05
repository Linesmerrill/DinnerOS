import XCTest

/// Shop at rest with a Walmart store and a planned week: the Open in Walmart bar takes only its
/// own height. Build 124 drew an opaque band about 200 points tall above the bar (black in dark
/// mode) that hid the first meal until you scrolled (Merrill, on his phone).
final class ShopBottomBarQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    /// A week like Merrill's: the first meal and a few more, so the list runs under the bar.
    static let week: [(name: String, items: [(String, String, String?)])] = [
        (
            "Chicken Sausage Spaghetti Bolognese",
            [
                ("Spaghetti", "8", "oz"), ("Chicken sausage", "12", "oz"), ("Marinara sauce", "24", "oz"),
                ("Sour cream", "4", "oz"),
            ]
        ),
        (
            "Lemon Herb Salmon", [("Salmon fillets", "2", nil), ("Lemon", "1", nil), ("Asparagus", "1", "lb")]
        ),
        (
            "Beef Tacos", [("Ground beef", "1", "lb"), ("Taco shells", "8", nil), ("Shredded cheese", "1", "cup")]
        ),
        (
            "Veggie Fried Rice", [("Jasmine rice", "1", "cup"), ("Frozen peas", "1", "cup"), ("Eggs", "3", nil)]
        ),
    ]

    @MainActor
    func testTheBarTakesOnlyItsOwnHeightAtRest() throws {
        let week = Self.week
        let own = try ownHousehold("shopbar", recipe: "") { own in
            try await own.shopAtWalmart()
            for (name, items) in week {
                let id = try await own.addRecipe(
                    name, ingredients: items, steps: ["Prep everything.", "Cook and serve."], cuisine: "American")
                try await own.plan(id, weeksAhead: 0)
            }
            // Every line with a product, as on Merrill's phone: no "Choose Products" section
            // above the first meal, so a small iPhone has room for it whole.
            for (index, item) in try await own.groceryItems(weeksAhead: 0).enumerated() {
                try await own.chooseWalmartProduct(
                    key: item.key, productID: "\(900_000_101 + index)", name: "Great Value \(item.name)", size: "16",
                    unit: "oz")
            }
        }
        let app = launchSignedIn(as: own, environment: ["QA_FAKE_WALMART": "1"])
        app.buttons["Shop"].firstMatch.tap()

        let button = app.buttons["Open in Walmart"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30), "No Open in Walmart on Shop")
        let names = week.map(\.name)
        let headers = app.staticTexts.matching(NSPredicate(format: "label IN %@", names))
        XCTAssertTrue(headers.firstMatch.waitForExistence(timeout: 20), "No meal on Shop")
        sleep(2)

        let screen = "Shop › At rest with Open in Walmart"
        let shot = capture(app)
        // The first meal on the list: its header and its first row, whole and clear of the bar
        // and its fade.
        let header = try XCTUnwrap(
            headers.allElementsBoundByIndex.filter { $0.exists && !$0.frame.isEmpty }.min {
                $0.frame.minY < $1.frame.minY
            },
            "No meal header on the screen")
        var problems = FadeQAChecks.checkClear(
            header, what: "the first meal’s name (\(header.label))", in: app, screen: screen, image: shot.image)
        let cells = app.collectionViews.cells.allElementsBoundByIndex.filter { $0.exists && !$0.frame.isEmpty }
        if let row = cells.filter({ $0.frame.minY >= header.frame.maxY - 2 }).min(by: { $0.frame.minY < $1.frame.minY })
        {
            // Its name and product, the row's first lines. A row with a product is about 150
            // points tall; on an SE its count line rests in the bar's short fade, which is fine.
            problems += FadeQAChecks.checkClear(
                frame: ShopBarQAChecks.firstLines(of: row.frame), what: "the first meal’s first row", in: app,
                screen: screen, image: shot.image)
        } else {
            problems.append("\(screen): no row under \(header.label)")
        }
        // Nothing opaque between the list and the bar: the last content showing sits close above
        // the button.
        let covers = FadeQAChecks.covers(app) ?? []
        let gap = ShopBarQAChecks.gap(
            buttonTop: button.frame.minY, midX: button.frame.midX, cellBottoms: cells.map(\.frame.maxY),
            cellTops: cells.map(\.frame.minY), covers: covers)
        print("QA-NOTE: \(screen): gap above Open in Walmart \(Int(gap)) pt")
        if gap >= ShopBarQAChecks.maxGap {
            problems.append(
                "\(screen): \(Int(gap)) points between the list and Open in Walmart (want under "
                    + "\(Int(ShopBarQAChecks.maxGap)))")
        }
        keep(shot, "\(screen) (\(mode))")
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        app.terminate()
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }
}

/// The room between the Shop list and the pinned Open in Walmart button, at rest.
enum ShopBarQAChecks {
    /// Under this, the bar is only its own padding (and its short fade): no band.
    static let maxGap: CGFloat = 40
    /// How much of a row's top holds its name and product.
    static let firstLinesHeight: CGFloat = 72

    /// The top of a row, where its name and product are.
    static func firstLines(of row: CGRect) -> CGRect {
        CGRect(x: row.minX, y: row.minY, width: row.width, height: min(row.height, firstLinesHeight))
    }

    /// Where the list stops showing above the button: the top of the bars and solid fades that
    /// reach down to it, stacked (`covers`, across `midX`). Plain fades don't hide the list.
    static func blockedTop(buttonTop: CGFloat, midX: CGFloat, covers: [FadeQAChecks.Cover]) -> CGFloat {
        var top = buttonTop
        var changed = true
        while changed {
            changed = false
            for cover in covers where !cover.isFade || cover.isSolid {
                let frame = cover.frame
                guard frame.minX <= midX, frame.maxX >= midX, frame.minY < top - 0.5,
                    frame.maxY >= top - FadeQAChecks.slack
                else { continue }
                top = frame.minY
                changed = true
            }
        }
        return top
    }

    /// The gap from the last list content showing to the button's top: the list's rows (by their
    /// tops and bottoms) end where they end, or where a bar or solid fade starts hiding them.
    static func gap(
        buttonTop: CGFloat, midX: CGFloat, cellBottoms: [CGFloat], cellTops: [CGFloat],
        covers: [FadeQAChecks.Cover]
    ) -> CGFloat {
        let blocked = blockedTop(buttonTop: buttonTop, midX: midX, covers: covers)
        let showing = zip(cellTops, cellBottoms).filter { $0.0 < blocked }.map { min($0.1, blocked) }
        guard let last = showing.max() else { return buttonTop }
        return max(buttonTop - last, 0)
    }
}

/// `ShopBarQAChecks`' math, with no app.
final class ShopBarQAChecksTests: XCTestCase {
    private let bar = FadeQAChecks.Cover(isFade: false, frame: CGRect(x: 0, y: 684, width: 390, height: 110))

    func testAListRunningUnderTheBarLeavesOnlyTheBarsPadding() {
        let fade = FadeQAChecks.Cover(isFade: true, frame: CGRect(x: 0, y: 652, width: 390, height: 32))
        let gap = ShopBarQAChecks.gap(
            buttonTop: 700, midX: 195, cellBottoms: [600, 660, 720], cellTops: [550, 600, 660], covers: [bar, fade])
        XCTAssertEqual(gap, 16)
        XCTAssertLessThan(gap, ShopBarQAChecks.maxGap)
    }

    func testASolidFadeAboveTheBarIsABand() {
        // Build 124: 112 points of the fade solid, over the first meal.
        let solid = FadeQAChecks.Cover(
            isFade: true, frame: CGRect(x: 0, y: 572, width: 390, height: 112), isSolid: true)
        let ramp = FadeQAChecks.Cover(isFade: true, frame: CGRect(x: 0, y: 540, width: 390, height: 32))
        XCTAssertEqual(ShopBarQAChecks.blockedTop(buttonTop: 700, midX: 195, covers: [bar, solid, ramp]), 572)
        let gap = ShopBarQAChecks.gap(
            buttonTop: 700, midX: 195, cellBottoms: [560, 620, 700], cellTops: [500, 560, 620],
            covers: [bar, solid, ramp])
        XCTAssertEqual(gap, 128)
        XCTAssertGreaterThanOrEqual(gap, ShopBarQAChecks.maxGap)
    }

    func testAShortListEndingHighIsMeasuredFromItsLastRow() {
        let gap = ShopBarQAChecks.gap(
            buttonTop: 700, midX: 195, cellBottoms: [300], cellTops: [250], covers: [bar])
        XCTAssertEqual(gap, 400)
    }

    func testACoverOffToTheSideOrAboveDoesntCount() {
        let side = FadeQAChecks.Cover(isFade: false, frame: CGRect(x: 0, y: 500, width: 100, height: 184))
        let above = FadeQAChecks.Cover(isFade: false, frame: CGRect(x: 0, y: 100, width: 390, height: 50))
        XCTAssertEqual(ShopBarQAChecks.blockedTop(buttonTop: 700, midX: 195, covers: [bar, side, above]), 684)
    }

    func testARowsFirstLinesAreItsTop() {
        XCTAssertEqual(
            ShopBarQAChecks.firstLines(of: CGRect(x: 16, y: 316, width: 343, height: 149)),
            CGRect(x: 16, y: 316, width: 343, height: 72))
        XCTAssertEqual(
            ShopBarQAChecks.firstLines(of: CGRect(x: 16, y: 316, width: 343, height: 44)),
            CGRect(x: 16, y: 316, width: 343, height: 44))
    }

    func testNoRowsAtAllIsTheWholeHeight() {
        XCTAssertEqual(
            ShopBarQAChecks.gap(buttonTop: 700, midX: 195, cellBottoms: [], cellTops: [], covers: [bar]), 700)
    }
}
