import XCTest

/// Have It on Shop shows at once and stays (issue 16: taps looked dead, and a pull to refresh
/// brought lines back). A household of the test's own, through the local API.
///
/// - Yes, I have them, and one line's "already have it": the rows say Already have at once,
///   still after a pull to refresh, and still after the app is opened again.
/// - A skip that's slow shows a spinner and the new row, never a dead button; one that fails
///   puts the line back and says why.
final class HaveItStaysQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 600
    }

    private let stirFry = "Szechuan Pork Noodle Stir-Fry"
    private let soup = "Chicken Noodle Soup"

    @MainActor
    private func makeHousehold(_ name: String) throws -> QAOwnHousehold {
        let (stirFry, soup) = (stirFry, soup)
        return try ownHousehold(name) { own in
            try await own.shopAtWalmart()
            let first = try await own.addRecipe(
                stirFry,
                ingredients: [("Carrots", "2", nil), ("Ground Pork", "1", "lb"), ("Udon Noodles", "8", "oz")],
                steps: ["Brown the pork.", "Stir-fry the carrots.", "Toss with the noodles."])
            let second = try await own.addRecipe(
                soup,
                ingredients: [("Carrots", "3", nil), ("Chicken Thighs", "1", "lb"), ("Egg Noodles", "8", "oz")],
                steps: ["Simmer the chicken and carrots.", "Add the noodles."])
            let lastWeek = own.week(weeksAhead: -1)
            let planned = try await own.plan(first, weeksAhead: -1, day: "mon")
            try await QAOwnHousehold.call(
                "POST", "households/\(own.householdID)/plans/\(lastWeek)/entries/\(planned.id)/move",
                token: own.token, body: ["week": own.week(weeksAhead: 0), "day": NSNull()])
            try await QAOwnHousehold.call(
                "PUT", "households/\(own.householdID)/shopping/weeks/\(lastWeek)/order", token: own.token,
                body: ["ordered": true])
            _ = try await own.plan(second, weeksAhead: 0, day: MenuCardsQATests.nightsFromToday()[0])
        }
    }

    @MainActor
    private func openShop(_ app: XCUIApplication) {
        app.buttons["Shop"].firstMatch.tap()
        XCTAssertTrue(
            app.buttons["Remove Carrots"].firstMatch.waitForExistence(timeout: 30), "Shop didn’t load the meals")
    }

    @MainActor
    private func pullToRefresh(_ app: XCUIApplication) {
        let list = app.collectionViews.firstMatch
        let top = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
        let bottom = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        top.press(forDuration: 0.1, thenDragTo: bottom)
        sleep(4)
    }

    @MainActor
    func testHaveItShowsAtOnceAndSurvivesRefreshAndRelaunch() throws {
        let own = try makeHousehold("havestays")
        var app = launchSignedIn(as: own)
        openShop(app)

        // Yes, I have them on the moved meal: its lines say Already have right away.
        let prompt = app.staticTexts["Already bought these last week?"].firstMatch
        if !prompt.waitForExistence(timeout: 3) { reveal(prompt, in: app, maxSwipes: 10) }
        XCTAssertTrue(prompt.waitForExistence(timeout: 10), "The moved meal doesn’t ask on Shop")
        reveal(prompt, in: app)
        app.buttons["MovedMealHaveThem"].firstMatch.tap()
        let already = app.staticTexts["Already have"].firstMatch
        XCTAssertTrue(already.waitForExistence(timeout: 5), "Yes, I have them showed nothing at once")

        // One line's menu: already have it. The soup's chicken goes the same way.
        let soupHeader = app.staticTexts[soup].firstMatch
        reveal(soupHeader, in: app)
        let before = app.staticTexts.matching(identifier: "Already have").count
        let remove = app.buttons.matching(NSPredicate(format: "label == 'Remove Chicken Thighs'")).firstMatch
        reveal(remove, in: app)
        remove.tap()
        let have = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'already have'")).firstMatch
        XCTAssertTrue(have.waitForExistence(timeout: 5), "The line’s menu has no ‘already have it’")
        have.tap()
        let after = NSPredicate(format: "count > %d", before)
        let grew = expectation(
            for: after, evaluatedWith: app.staticTexts.matching(identifier: "Already have"))
        XCTWaiter().wait(for: [grew], timeout: 5)
        XCTAssertGreaterThan(
            app.staticTexts.matching(identifier: "Already have").count, before, "Already have it showed nothing at once"
        )

        // Pull to refresh: still Already have. The moved meal's question stays gone.
        let held = app.staticTexts.matching(identifier: "Already have").count
        pullToRefresh(app)
        XCTAssertGreaterThanOrEqual(
            app.staticTexts.matching(identifier: "Already have").count, held, "A pull to refresh put lines back")
        XCTAssertFalse(app.staticTexts["Already bought these last week?"].exists, "The question came back")

        // Open the app again: the server kept all of it.
        app.terminate()
        app = launchSignedIn(as: own)
        openShop(app)
        XCTAssertTrue(
            app.staticTexts["Already have"].firstMatch.waitForExistence(timeout: 20),
            "Already have was gone after opening the app again")
        XCTAssertFalse(app.staticTexts["Already bought these last week?"].exists, "The question came back")
        app.terminate()
    }

    @MainActor
    func testASlowSaveShowsTheChangeAndAFailedOneSaysWhy() throws {
        let own = try makeHousehold("havefails")

        // Slow: the row says Already have at once, and nothing is a dead button.
        var app = launchSignedIn(as: own, environment: ["QA_SKIP_DELAY_SECONDS": "8"])
        openShop(app)
        var remove = app.buttons.matching(NSPredicate(format: "label == 'Remove Udon Noodles'")).firstMatch
        reveal(remove, in: app)
        remove.tap()
        var have = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'already have'")).firstMatch
        XCTAssertTrue(have.waitForExistence(timeout: 5))
        have.tap()
        XCTAssertTrue(
            app.staticTexts["Already have"].firstMatch.waitForExistence(timeout: 3),
            "A slow save left the row as it was")
        app.terminate()

        // Failing: the line comes back and an alert says what happened.
        app = launchSignedIn(as: own, environment: ["QA_SKIP_FAIL": "1"])
        openShop(app)
        remove = app.buttons.matching(NSPredicate(format: "label == 'Remove Udon Noodles'")).firstMatch
        reveal(remove, in: app)
        remove.tap()
        have = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'already have'")).firstMatch
        XCTAssertTrue(have.waitForExistence(timeout: 5))
        have.tap()
        XCTAssertTrue(
            app.alerts["Couldn’t Change That"].waitForExistence(timeout: 15), "A failed save said nothing")
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(
            app.buttons.matching(NSPredicate(format: "label == 'Remove Udon Noodles'")).firstMatch.waitForExistence(
                timeout: 10),
            "The line didn’t come back after the save failed")
        app.terminate()
    }
}
