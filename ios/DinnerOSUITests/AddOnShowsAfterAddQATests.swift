import XCTest

/// Add on a suggestion always lands somewhere you can see (Merrill, Dec 6): a companion with no
/// recipe, "Club Crackers", went on the Shop list when he tapped Add, and the suggestion simply
/// vanished. Now the meal's card says "With Club Crackers", the week's add-on count goes up, and a
/// confirmation says where it went.
///
/// A household of the test's own plans one Italian dinner tonight, with Club Crackers suggested
/// for Italian meals and no recipe linked.
final class AddOnShowsAfterAddQATests: XCTestCase {
    private var problems: [String] = []

    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    @MainActor
    func testAnAddedCompanionShowsOnItsMeal() throws {
        let photos = "https://img.hellofresh.com/f_auto,fl_lossy,q_auto,w_1200/hellofresh_s3/image/"
        let pasta = "Chicken Penne al Limone"
        let companion = "Club Crackers"
        let entries = AddOnEntryIDs()
        let own = try ownHousehold("addonshows", recipe: "", name: "Our Kitchen") { own in
            let ids = try await own.importRecipes([
                (pasta, photos + "63853599929fb724f40ed140-e3d4003e.jpg", false)
            ])
            let pastaID = try XCTUnwrap(ids[pasta], "\(pasta) wasn’t imported")
            try await QAOwnHousehold.call(
                "POST", "households/\(own.householdID)/companions", token: own.token,
                body: [
                    "name": companion, "cuisines": ["italian"], "recipeIds": [String](),
                    "mealCategories": [String](), "frequency": "none", "mode": "suggest",
                ])
            let days = MenuCardsQATests.nightsFromToday()
            entries.pasta = try await own.plan(pastaID, weeksAhead: 0, day: days[0]).id
        }
        let app = launchSignedIn(as: own)
        let screen = "Menu › An added companion on its meal (\(mode))"

        let cards = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MenuQAChecks.cardPrefix))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 30), "No meal cards on the Menu")
        let suggestion = app.descendants(matching: .any).matching(identifier: "CompanionSuggestion")
            .matching(NSPredicate(format: "label CONTAINS %@", companion)).firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 20), "No suggestion for \(companion) on the Menu")
        sleep(1)

        let addOnCount = NSPredicate(format: "label CONTAINS[c] %@", "1 add-on")
        let countBefore = app.descendants(matching: .any).matching(addOnCount).count
        if countBefore > 0 {
            problems.append("\(screen): the week already counts an add-on before Add")
        }

        bringWhole(suggestion, in: app)
        let add = suggestion.buttons["Add"]
        if add.exists, !add.isHittable { scrollBack(app) }
        guard add.waitForExistence(timeout: 5) else {
            XCTFail("\(screen): no Add on the suggestion")
            return
        }
        add.tap()

        // A confirmation says where it went.
        let confirmation = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Added \(companion) to your Shop list")).firstMatch
        if !confirmation.waitForExistence(timeout: 10) {
            problems.append("\(screen): no confirmation after Add")
        }
        // The suggestion goes, and the meal's card says what was added with it.
        XCTAssertTrue(waitGone(suggestion, timeout: 10), "The suggestion stayed after Add")
        let pastaCard = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MenuQAChecks.cardPrefix + entries.pasta))
            .firstMatch
        let withLine = app.descendants(matching: .any).matching(identifier: "menu.mealCardAddOns")
            .matching(NSPredicate(format: "label == %@", "With \(companion)")).firstMatch
        if !withLine.waitForExistence(timeout: 10) {
            problems.append("\(screen): \(pasta)’s card doesn’t say “With \(companion)”")
        } else if pastaCard.exists, !pastaCard.descendants(matching: .any)["menu.mealCardAddOns"].exists {
            problems.append("\(screen): “With \(companion)” isn’t on \(pasta)’s card")
        }
        // The week counts it as an add-on.
        let counted = app.descendants(matching: .any).matching(addOnCount).firstMatch
        if !counted.waitForExistence(timeout: 10) {
            problems.append("\(screen): the add-on count didn’t go up after Add")
        }
        if withLine.exists { bringWhole(withLine, in: app) }
        snap(app, screen)

        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        app.terminate()
    }
}

/// The plan entry the seed made, read back once the household is ready.
private final class AddOnEntryIDs: @unchecked Sendable {
    var pasta = ""
}
