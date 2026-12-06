import XCTest

/// A meal moved from a week whose groceries were bought asks on Shop whether they were bought
/// then (Merrill, Dec 6: he moved Szechuan Pork Noodle Stir-Fry from last week to this one, had
/// bought its ingredients, and Shop listed them all to buy).
///
/// A household of the test's own plans the stir-fry last week, moves it to this week, and marks
/// last week ordered (all through the local API). On Shop the stir-fry asks "Already bought these
/// last week?"; Yes, I have them marks its lines Already have, and the soup planned this week
/// still buys its carrots.
final class MovedMealBoughtQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    @MainActor
    func testAMealMovedFromABoughtWeekAsksAndYesMarksItHad() throws {
        let stirFry = "Szechuan Pork Noodle Stir-Fry"
        let soup = "Chicken Noodle Soup"
        let own = try ownHousehold("movedmeal") { own in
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
        let app = launchSignedIn(as: own)
        app.buttons["Shop"].firstMatch.tap()

        // The stir-fry asks; the soup, planned this week, doesn't.
        // The question is found by its words: a list row doesn't keep its container's identifier.
        let prompt = app.staticTexts["Already bought these last week?"].firstMatch
        // The stir-fry has no day, so it's under the soup: on a small iPhone it's below the fold.
        XCTAssertTrue(
            app.buttons["Remove Carrots"].firstMatch.waitForExistence(timeout: 30), "Shop didn’t load the meals")
        if !prompt.waitForExistence(timeout: 3) { reveal(prompt, in: app, maxSwipes: 10) }
        XCTAssertTrue(prompt.waitForExistence(timeout: 10), "The moved stir-fry doesn’t ask on Shop")
        reveal(prompt, in: app)
        XCTAssertEqual(
            app.buttons.matching(identifier: "MovedMealHaveThem").count, 1, "More than one meal asks")
        XCTAssertTrue(app.buttons["MovedMealNo"].firstMatch.exists, "The question has no No")
        let header = app.staticTexts[stirFry].firstMatch
        if header.exists {
            XCTAssertGreaterThan(prompt.frame.minY, header.frame.minY, "The question isn’t under the stir-fry")
        }
        snap(app, "Shop › Moved meal asks (\(mode))")

        // Yes, I have them: its lines say Already have, and the question goes.
        app.buttons["MovedMealHaveThem"].firstMatch.tap()
        XCTAssertTrue(waitGone(prompt, timeout: 20), "The question stayed after Yes")
        let already = app.staticTexts["Already have"].firstMatch
        XCTAssertTrue(already.waitForExistence(timeout: 20), "The stir-fry’s lines don’t say Already have")
        reveal(already, in: app)
        snap(app, "Shop › Moved meal marked had (\(mode))")

        // The soup still buys its carrots.
        let soupHeader = app.staticTexts[soup].firstMatch
        reveal(soupHeader, in: app)
        let soupCarrots = app.buttons.matching(NSPredicate(format: "label == 'Remove Carrots'")).allElementsBoundByIndex
            .filter { $0.frame.minY > soupHeader.frame.minY }
        XCTAssertFalse(soupCarrots.isEmpty, "The soup’s carrots are gone from Shop too")
        app.terminate()
    }
}
