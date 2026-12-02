import XCTest

/// Same As… offers past weeks' items too (Merrill, Nov 29): White Wine Vinegar on this week's
/// list can be the same as the Rice Wine Vinegar an earlier week's list had. The picker shows
/// this week's items, past weeks' and the pantry's, each saying where it's from; search finds the
/// past week's item; picking it makes this week's line that item, and later weeks buy it too.
///
/// Hark's build 123 review: the merged line says it "Also covers" the other name (they aren't
/// one product by two names), a past week's item names its week, the menu row and the picker's
/// title say the same thing, and the merged line's shot shows the whole row on every screen.
final class ShopSameAsQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    /// The least brightness range across the search field's inside: about 200 drawn normally,
    /// under 30 faded out.
    static let searchFieldContrast = 60

    @MainActor
    func testSameAsOffersAPastWeeksItem() throws {
        let own = try ownHousehold("same-as") { own in
            try await own.shopAtWalmart()
            let noodles = try await own.addRecipe(
                "Sesame Noodles",
                ingredients: [
                    ("Rice Wine Vinegar", "2", "tbsp"), ("Udon Noodles", "8", "oz"), ("Scallions", "3", nil),
                ],
                steps: ["Boil the noodles.", "Whisk the vinegar with the sesame oil.", "Toss with the scallions."],
                cuisine: "Japanese")
            try await own.plan(noodles, weeksAhead: -1)
            let salad = try await own.addRecipe(
                "Shallot Herb Salad",
                ingredients: [("White Wine Vinegar", "2", "tbsp"), ("Shallot", "1", nil), ("Mixed Greens", "5", "oz")],
                steps: ["Mince the shallot into the vinegar.", "Toss the greens in the dressing."])
            try await own.plan(salad, weeksAhead: 0)
            try await own.plan(salad, weeksAhead: 1)
            try await own.addToPantry("Fish Sauce", quantity: "8", unit: "oz")
            let thisWeek = try await own.groceryItems(weeksAhead: 0).map(\.name)
            XCTAssertFalse(
                thisWeek.contains("Rice Wine Vinegar"), "Rice Wine Vinegar is on this week’s list: \(thisWeek)")
        }
        let app = launchSignedIn(as: own)
        app.buttons["Shop"].firstMatch.tap()

        let options = app.buttons["Remove White Wine Vinegar"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 30), "No White Wine Vinegar on Shop")
        reveal(options, in: app)
        options.tap()
        let sameAs = app.buttons["Same As Another Item…"].firstMatch
        XCTAssertTrue(sameAs.waitForExistence(timeout: 5), "No Same As Another Item… for White Wine Vinegar")
        sameAs.tap()
        XCTAssertTrue(
            app.navigationBars["Same As Another Item"].firstMatch.waitForExistence(timeout: 10)
                || app.staticTexts["Same As Another Item"].firstMatch.exists,
            "The picker’s title isn’t Same As Another Item")

        // Every kind of choice, each saying where it's from: a past week's names its week.
        let past = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", Self.pastWeekPattern)).firstMatch
        XCTAssertTrue(past.waitForExistence(timeout: 20), "The picker shows nothing from a past week, by its week")
        XCTAssertFalse(app.staticTexts["From a past week"].exists, "A past week’s item doesn’t name its week")
        XCTAssertTrue(
            app.staticTexts["Pick what White Wine Vinegar is the same as. From now on, they count as one item."]
                .firstMatch.exists,
            "The picker’s footer isn’t true for every kind of choice")
        XCTAssertTrue(
            app.staticTexts["On this week’s list"].firstMatch.exists, "The picker shows nothing from this week")
        let pantry = app.staticTexts["In your pantry"].firstMatch
        XCTAssertTrue(pantry.exists, "The picker shows nothing from the pantry")
        XCTAssertFalse(
            choice("White Wine Vinegar", in: app).exists, "The picker offers White Wine Vinegar as the same as itself")
        XCTAssertTrue(choice("Udon Noodles", in: app).exists, "Udon Noodles from last week isn’t offered")
        XCTAssertTrue(choice("Shallot", in: app).exists, "Shallot from this week isn’t offered")
        // The search field is drawn at full strength, its "Search" and magnifier plain against
        // the field: on iPad it showed at about 1.1:1 (Hark's build 123 review, round 10, item
        // 4). Where it shows before it's tapped (the Duo folds it into a button).
        let picked = capture(app)
        let field = app.searchFields.firstMatch
        if field.exists, !field.frame.isEmpty, let image = picked.image {
            let frame = field.frame
            let inside = frame.insetBy(dx: frame.height / 2, dy: frame.height / 4)
            let range = QAShotCompare.brightnessRange(image, in: inside)
            print("QA-INFO: Same As search field at \(frame), brightness range \(range)")
            XCTAssertGreaterThanOrEqual(
                range, Self.searchFieldContrast, "The search field’s “Search” is faded (brightness range \(range))")
        }
        // The list starts just under the field: about 50 empty points sat between them on the
        // iPad (Hark's build 124 review).
        if UIDevice.current.userInterfaceIdiom == .pad, field.exists {
            let first = app.staticTexts["On this week’s list"].firstMatch
            let rows = app.cells.allElementsBoundByIndex.map(\.frame).filter { $0.minY > field.frame.maxY }
            let top = rows.map(\.minY).min() ?? first.frame.minY
            let gap = top - field.frame.maxY
            XCTAssertLessThan(gap, 30, "The list starts \(Int(gap)) points under the search field")
        }
        keep(picked, "Shop › Same As › This week, past weeks and pantry (\(mode))")

        // Search covers past weeks.
        let search = app.searchFields.firstMatch
        // The Duo's cover screen folds search into a round button in the corner.
        if !search.waitForExistence(timeout: 3) {
            let button = app.buttons.matching(NSPredicate(format: "label == 'Search'")).allElementsBoundByIndex
                .last { $0.isHittable }
            button?.tap()
        }
        XCTAssertTrue(search.waitForExistence(timeout: 5), "The picker has no search")
        search.tap()
        search.typeText("rice wine")
        let rice = choice("Rice Wine Vinegar", in: app)
        XCTAssertTrue(rice.waitForExistence(timeout: 5), "Search didn’t find Rice Wine Vinegar")
        XCTAssertNotNil(
            rice.label.range(of: Self.pastWeekPattern.dropFirst().dropLast(), options: .regularExpression),
            "Rice Wine Vinegar doesn’t say which week’s list it was on: \(rice.label)")
        XCTAssertFalse(choice("Udon Noodles", in: app).exists, "Search for rice wine still shows Udon Noodles")
        snap(app, "Shop › Same As › Search finds last week’s item (\(mode))")
        rice.tap()

        // This week's line is Rice Wine Vinegar now, and says it covers White Wine Vinegar too.
        let merged = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Also covers White Wine Vinegar'")).firstMatch
        XCTAssertTrue(
            merged.waitForExistence(timeout: 20), "Shop doesn’t say Rice Wine Vinegar also covers White Wine Vinegar")
        XCTAssertFalse(
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Also called'")).firstMatch
                .exists, "Shop still says Also called")
        let remove = app.buttons["Remove Rice Wine Vinegar"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "This week’s line isn’t Rice Wine Vinegar")
        XCTAssertFalse(app.buttons["Remove White Wine Vinegar"].exists, "White Wine Vinegar is still its own line")
        // The whole row, just under the week bar: on the Duo it rested under the bar.
        reveal(merged, in: app)
        bringToTop(merged, in: app, margin: 12)
        bringWhole(remove, in: app)
        let screen = "Shop › White Wine Vinegar bought as Rice Wine Vinegar"
        let shot = capture(app)
        let fades =
            FadeQAChecks.checkClear(merged, what: "Rice Wine Vinegar’s row", in: app, screen: screen, image: shot.image)
            + FadeQAChecks.checkClear(remove, what: "its Remove button", in: app, screen: screen, image: shot.image)
        XCTAssertTrue(fades.isEmpty, fades.joined(separator: "\n"))
        keep(shot, "\(screen) (\(mode))")

        // Later weeks buy it as Rice Wine Vinegar too.
        let nextWeek = try groceryNames(own, weeksAhead: 1)
        XCTAssertTrue(nextWeek.contains("Rice Wine Vinegar"), "Next week doesn’t buy Rice Wine Vinegar: \(nextWeek)")
        XCTAssertFalse(nextWeek.contains("White Wine Vinegar"), "Next week still buys White Wine Vinegar: \(nextWeek)")
        app.terminate()
    }

    /// What a past week's item says under its name: "On the list Nov 15–21", "On the list Nov
    /// 29–Dec 5".
    private static let pastWeekPattern = "^On the list [A-Z][a-z]{2} [0-9]{1,2}–([A-Z][a-z]{2} )?[0-9]{1,2}$"

    /// A row of the picker: a button whose label starts with the item's name.
    @MainActor
    private func choice(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + ",")).firstMatch
    }

    /// The names on a week's grocery list, from the API.
    @MainActor
    private func groceryNames(_ own: QAOwnHousehold, weeksAhead: Int) throws -> [String] {
        let box = SameAsNames()
        let done = expectation(description: "The week’s grocery list")
        Task.detached {
            do {
                box.value = .success(try await own.groceryItems(weeksAhead: weeksAhead).map(\.name))
            } catch {
                box.value = .failure(error)
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        return try XCTUnwrap(box.value, "The grocery list didn’t load").get()
    }
}

private final class SameAsNames: @unchecked Sendable {
    var value: Result<[String], Error>?
}
