import XCTest

/// Skipping an item on one meal leaves it on the others (Merrill, build 125): he had Carrots
/// under Szechuan Pork Noodle Stir-Fry, and Carrots for another meal that week showed skipped
/// too. "Have It This Week" under a meal is for that meal's part only, and its row says
/// "Already have", not "Skipped this week".
///
/// A household of the test's own plans two meals that both use carrots, tonight and tomorrow.
/// On Shop, Have It This Week on the stir-fry's carrots; the soup's carrots are still to buy.
final class SkipStaysOnItsMealQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    @MainActor
    func testSkippingOnOneMealLeavesTheOtherMeal() throws {
        let stirFry = "Szechuan Pork Noodle Stir-Fry"
        let soup = "Chicken Noodle Soup"
        let own = try ownHousehold("skipmeal") { own in
            try await own.shopAtWalmart()
            let first = try await own.addRecipe(
                stirFry,
                ingredients: [("Carrots", "2", nil), ("Ground Pork", "1", "lb"), ("Udon Noodles", "8", "oz")],
                steps: ["Brown the pork.", "Stir-fry the carrots.", "Toss with the noodles."])
            let second = try await own.addRecipe(
                soup,
                ingredients: [("Carrots", "3", nil), ("Chicken Thighs", "1", "lb"), ("Egg Noodles", "8", "oz")],
                steps: ["Simmer the chicken and carrots.", "Add the noodles."])
            let days = MenuCardsQATests.nightsFromToday()
            _ = try await own.plan(first, weeksAhead: 0, day: days[0])
            _ = try await own.plan(second, weeksAhead: 0, day: days[1])
        }
        let app = launchSignedIn(as: own)
        app.buttons["Shop"].firstMatch.tap()

        // Both meals list Carrots; the stir-fry's comes first, in plan order.
        let removeCarrots = app.buttons["Remove Carrots"].firstMatch
        XCTAssertTrue(removeCarrots.waitForExistence(timeout: 30), "No Carrots on Shop")
        XCTAssertGreaterThanOrEqual(
            app.buttons.matching(NSPredicate(format: "label == 'Remove Carrots'")).count, 2,
            "Carrots aren’t under both meals")
        reveal(removeCarrots, in: app)
        snap(app, "Shop › Carrots under both meals (\(mode))")
        removeCarrots.tap()
        let have = app.buttons["Have It This Week"].firstMatch
        XCTAssertTrue(have.waitForExistence(timeout: 5), "No Have It This Week for Carrots")
        have.tap()

        // The stir-fry's carrots say Already have; the soup's are still to buy.
        let already = app.staticTexts["Already have"].firstMatch
        XCTAssertTrue(already.waitForExistence(timeout: 20), "The stir-fry’s carrots don’t say Already have")
        XCTAssertFalse(
            app.staticTexts["Skipped this week"].firstMatch.exists, "Have It This Week reads as Skipped this week")
        let stillToBuy = app.buttons["Remove Carrots"].firstMatch
        XCTAssertTrue(stillToBuy.waitForExistence(timeout: 10), "The soup’s carrots are gone from Shop too")
        reveal(already, in: app)
        snap(app, "Shop › Carrots had for the stir-fry, still bought for the soup (\(mode))")

        let names = try groceryNames(own)
        XCTAssertTrue(names.contains("Carrots"), "Carrots aren’t on the week’s list for the soup: \(names)")
        app.terminate()
    }

    /// The names on this week's grocery list, from the API.
    @MainActor
    private func groceryNames(_ own: QAOwnHousehold) throws -> [String] {
        let box = SkipMealNames()
        let done = expectation(description: "The week’s grocery list")
        Task.detached {
            do {
                box.value = .success(try await own.groceryItems(weeksAhead: 0).map(\.name))
            } catch {
                box.value = .failure(error)
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        return try XCTUnwrap(box.value, "The grocery list didn’t load").get()
    }
}

private final class SkipMealNames: @unchecked Sendable {
    var value: Result<[String], Error>?
}
