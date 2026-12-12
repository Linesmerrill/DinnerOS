import XCTest

/// A suggestion sits on the meal card it goes with (Merrill, Nov 29): "Add Garlic Bread? with
/// Chicken Sausage Spaghetti Bolognese on Monday" was in "Goes well with your meals", under Shared
/// Recipes and far from its meal. Runs in every matrix config.
///
/// A household of the test's own plans an Italian dinner tonight and a Thai one tomorrow, with a
/// companion suggested for Italian meals. The suggestion must be inside the pasta's card under its
/// servings control (beside it on the iPad, so the card is at most 24 points taller), the Thai card must end at its own servings control (cards keep their own
/// heights, top-aligned, and line up apart from the suggestion), and there must be no separate
/// section. Not This Week then takes it off, and the cards still line up with no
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
            // Two different nights: on a Saturday both landed on it and the cards moved.
            let days = MenuCardsQATests.threeNightsInOrder()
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
        // The Thai card ends at its servings control, with no room kept for the pasta's suggestion
        // (Hark, build 123: a 210-point empty band on the upright iPad). The blank-band check above
        // measures that on every card now: the old check here measured the right card and its
        // frame marker and passed, because the Thai card wasn't stretched. The band Hark saw was
        // the row's height beside it, the pasta's suggestion (round 11). Cards keep their own
        // heights, top-aligned.
        if thaiCard.exists, !thaiCard.buttons["More servings"].firstMatch.exists {
            problems.append("\(screen): \(thai) has no servings control")
        }
        // The card is the pasta's own, so its suggestion never says it goes with the pasta: that
        // read as the meal going with itself (Hark's build 124 review).
        let pastaCard = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MenuQAChecks.cardPrefix + entries.pasta))
            .firstMatch
        if pastaCard.staticTexts["Goes with \(pasta)"].exists {
            problems.append("\(screen): \(pasta)’s card says its suggestion goes with \(pasta)")
        }
        // Both cards' Serves controls the same size and level: the one beside the suggestion was
        // narrower and lower than its neighbour's (Hark's build 124 review, iPad).
        let servings = NSPredicate(format: "label == 'Servings'")
        let pastaServings = pastaCard.descendants(matching: .any).matching(servings).firstMatch
        let thaiServings = thaiCard.descendants(matching: .any).matching(servings).firstMatch
        if pastaServings.exists, thaiServings.exists, abs(pastaServings.frame.minY - thaiServings.frame.minY) < 200 {
            let a = pastaServings.frame
            let b = thaiServings.frame
            if abs(a.width - b.width) > 1 || abs(a.height - b.height) > 1 {
                problems.append("\(screen): the Serves controls differ in size, \(a.size) and \(b.size)")
            }
            if abs(a.minY - b.minY) > 1 {
                problems.append(
                    "\(screen): \(pasta)’s Serves control is \(Int(a.minY - b.minY)) points lower than \(thai)’s")
            }
        }
        // The iPad's grid cards put it beside Serves: under it, the box made an empty band under
        // the Thai card (Hark's build 123 review, round 11).
        if UIDevice.current.userInterfaceIdiom == .pad,
            !pastaCard.descendants(matching: .any)[MenuQAChecks.servingsWithSuggestion].exists
        {
            problems.append("\(screen): the suggestion isn’t beside \(pasta)’s servings control")
        }
        // The row whole above the tab bar: on a small iPhone the card is taller than the screen.
        bringWhole(suggestion, in: app)
        problems += showHeadingWholeOrNot(app.staticTexts["Your Meals"].firstMatch, keeping: suggestion, in: app)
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

    /// The section heading above the card is never cut in half by the search bar: it comes down
    /// whole when the card still fits under it, or goes up under the bar. On the Duo it sat half
    /// under the search bar (Hark's build 136 review, item 19).
    @MainActor
    private func showHeadingWholeOrNot(
        _ heading: XCUIElement, keeping element: XCUIElement, in app: XCUIApplication
    ) -> [String] {
        for _ in 0..<3 {
            guard heading.exists, element.exists else { return [] }
            let span = FadeQAChecks.clearSpan(
                for: heading.frame, covers: FadeQAChecks.covers(app) ?? [], screen: app.frame)
            let frame = heading.frame
            // Whole, or wholly under the bar.
            if frame.minY >= span.top - 1 || frame.maxY <= span.top + 1 { return [] }
            let below = FadeQAChecks.clearSpan(
                for: element.frame, covers: FadeQAChecks.covers(app) ?? [], screen: app.frame
            ).bottom
            let need = span.top - frame.minY + 8
            // Dragged from the line under the heading, not the middle of the screen: a short
            // slow drag on a meal card is taken as a press and opens its menu.
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.minX + 40, dy: frame.maxY + 14))
            let distance = element.frame.maxY + need <= below - 4 ? need : -(frame.maxY - span.top + 8)
            // The first points of a drag go before the list moves.
            let slop: CGFloat = distance > 0 ? 12 : -12
            start.press(
                forDuration: 0.01, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance + slop)),
                withVelocity: .slow, thenHoldForDuration: 0.4)
            sleep(1)
        }
        guard heading.exists else { return [] }
        let span = FadeQAChecks.clearSpan(
            for: heading.frame, covers: FadeQAChecks.covers(app) ?? [], screen: app.frame)
        if heading.frame.minY < span.top - 1, heading.frame.maxY > span.top + 1 {
            return ["Menu › A suggestion on its meal’s card: the Your Meals heading is cut by the bar above it"]
        }
        return []
    }
}

/// The two plan entries the seed made, read back once the household is ready.
private final class EntryIDs: @unchecked Sendable {
    var pasta = ""
    var thai = ""
}
