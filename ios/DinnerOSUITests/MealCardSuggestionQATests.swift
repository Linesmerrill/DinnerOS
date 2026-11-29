import XCTest

/// A suggestion sits on the meal card it goes with (Merrill, Nov 29): "Add Garlic Bread? with
/// Chicken Sausage Spaghetti Bolognese on Monday" was in "Goes well with your meals", under Shared
/// Recipes and far from its meal. Runs in every matrix config.
///
/// A household of the test's own plans an Italian dinner tonight and a Thai one tomorrow, with a
/// companion suggested for Italian meals. The suggestion must be inside the pasta's card under its
/// servings control, the Thai card must keep the same room so the cards line up, and there must be
/// no separate section. Not This Week then takes it off, and the cards still line up with no
/// empty band under them.
final class MealCardSuggestionQATests: XCTestCase {
    private var problems: [String] = []

    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    @MainActor
    func testTheSuggestionIsOnItsMealsCard() throws {
        let photos = "https://img.hellofresh.com/f_auto,fl_lossy,q_auto,w_1200/hellofresh_s3/image/"
        let pasta = "Chicken Penne al Limone"
        let thai = "Thai Basil Chicken"
        // Not one of the pasta's own ingredients: a companion the meal already has isn't offered
        // (Hark, build 123: Shaved Parmesan with a pasta that has Parmesan).
        let companion = "Caesar Salad Kit"
        let entries = EntryIDs()
        let own = try ownHousehold("mealcardsuggest", recipe: "", name: "Our Kitchen") { own in
            // An imported recipe is Italian; the typed one is Thai, so only the pasta gets it.
            let ids = try await own.importRecipes([
                (pasta, photos + "63853599929fb724f40ed140-e3d4003e.jpg", false)
            ])
            let pastaID = try XCTUnwrap(ids[pasta], "\(pasta) wasn’t imported")
            let typed = try await QAOwnHousehold.call(
                "POST", "households/\(own.householdID)/recipes", token: own.token,
                body: [
                    "name": thai, "servings": 2, "cuisines": ["Thai"], "tags": [String](), "warnings": [String](),
                    "ingredients": [["name": "Chicken thighs", "quantity": "1"]], "steps": ["Stir-fry the chicken."],
                    "fromUrl": false,
                ])
            let thaiID = try XCTUnwrap(typed["id"] as? String, "\(thai) wasn’t saved")
            try await QAOwnHousehold.call(
                "POST", "households/\(own.householdID)/companions", token: own.token,
                body: [
                    "name": companion, "cuisines": ["italian"], "recipeIds": [String](),
                    "mealCategories": [String](), "frequency": "none", "mode": "suggest",
                ])
            let days = MenuCardsQATests.nightsFromToday()
            entries.pasta = try await own.plan(pastaID, weeksAhead: 0, day: days[0]).id
            entries.thai = try await own.plan(thaiID, weeksAhead: 0, day: days[1]).id
        }
        let app = launchSignedIn(as: own)
        let screen = "Menu › A suggestion on its meal’s card (\(mode))"

        let cards = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MenuQAChecks.cardPrefix))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 30), "No meal cards on the Menu")
        let suggestion = app.descendants(matching: .any).matching(identifier: "CompanionSuggestion")
            .matching(NSPredicate(format: "label CONTAINS %@", companion)).firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 20), "No suggestion for \(companion) on the Menu")
        sleep(2)

        problems += CompanionQATests.suggestionPlacementProblems(app, entryID: entries.pasta, companion: companion)
        let thaiCard = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MenuQAChecks.cardPrefix + entries.thai))
            .firstMatch
        if thaiCard.exists,
            thaiCard.descendants(matching: .any).matching(identifier: "CompanionSuggestion").count > 0
        {
            problems.append("\(screen): \(thai) offers \(companion), which goes with Italian meals")
        }
        problems += MenuQAChecks.checkMealCardsLineUp(app, screen: screen)
        problems += MenuQAChecks.checkNoBlankBandUnderMeals(app, screen: screen)
        // The Thai card ends at its servings control: no room kept for the pasta's suggestion
        // (Hark, build 123: a 210-point empty band on the upright iPad).
        let thaiFrame = thaiCard.descendants(matching: .any)[MenuQAChecks.cardFrameMarker].firstMatch
        let thaiServes = thaiCard.buttons["More servings"].firstMatch
        if thaiFrame.exists, thaiServes.exists, thaiFrame.frame.maxY - thaiServes.frame.maxY > 12 {
            let gap = Int(thaiFrame.frame.maxY - thaiServes.frame.maxY)
            problems.append("\(screen): \(gap) points of empty card under \(thai)’s servings control")
        }
        // The reason names the meal.
        if !suggestion.staticTexts["Goes with \(pasta)"].exists {
            problems.append("\(screen): the suggestion doesn’t say it goes with \(pasta)")
        }
        // The row whole above the tab bar: on a small iPhone the card is taller than the screen.
        bringWhole(suggestion, in: app)
        snap(app, "Menu › A suggestion on its meal’s card (\(mode))")

        // Turned down: it goes, and nothing keeps its room.
        let notThisWeek = suggestion.buttons["Not This Week"]
        if notThisWeek.exists, !notThisWeek.isHittable { scrollBack(app) }
        if notThisWeek.waitForExistence(timeout: 5) {
            notThisWeek.tap()
            XCTAssertTrue(waitGone(suggestion, timeout: 10), "The suggestion stayed after Not This Week")
            sleep(2)
            problems += MenuQAChecks.checkMealCardsLineUp(app, screen: "\(screen), turned down")
            problems += MenuQAChecks.checkNoBlankBandUnderMeals(app, screen: "\(screen), turned down")
            snap(app, "Menu › The suggestion turned down (\(mode))")
        } else {
            problems.append("\(screen): no Not This Week on the suggestion")
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        app.terminate()
    }
}

/// The two plan entries the seed made, read back once the household is ready.
private final class EntryIDs: @unchecked Sendable {
    var pasta = ""
    var thai = ""
}
