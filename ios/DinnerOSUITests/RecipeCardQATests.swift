import XCTest

/// The recipe card (Merrill, build 139): every step on one screen, like the back of a meal-kit
/// card, so several people can cook from an iPad on its stand. It opens by default on an iPad on
/// its side, fits the screen whole, and the last pick between it and Step by Step is kept on the
/// device. A phone, or an upright iPad, opens Step by Step.
///
/// The app is launched with `QA_COOK_VIEW=reset` to forget any earlier pick, then `keep` to see
/// the pick kept across a relaunch. Other QA tests open Step by Step (`CookStepsView`).
final class RecipeCardQATests: XCTestCase {
    private static let cardID = "cook.recipeCard"
    private static func stepID(_ index: Int) -> String { "cook.recipeCard.step.\(index)" }

    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 600
    }

    private var isLandscapePad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
            && ProcessInfo.processInfo.environment["QA_ORIENTATION"] == "landscape"
    }

    /// On an iPad on its side: the card by default, every step whole on the screen with its text,
    /// a timer to tap, and a pick that's kept after the app is closed and opened again.
    @MainActor
    func testTheRecipeCardFitsAnIPadOnItsSide() throws {
        guard isLandscapePad else { throw XCTSkip("The recipe card opens by default on an iPad on its side") }
        let recipe = QARecipeFixture.recipeCardPenne
        let own = try ownHousehold("recipecard", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        var problems: [String] = []
        var app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "reset"])
        guard startCooking(recipe.name, in: app) else {
            XCTFail("\(recipe.name)’s cooking screen didn’t open")
            return
        }
        let card = app.descendants(matching: .any)[Self.cardID].firstMatch
        if !card.waitForExistence(timeout: 10) {
            problems.append("The recipe card isn’t the cooking screen’s first view on an iPad on its side")
        }
        sleep(2)
        snap(app, "Cooking › Recipe Card")
        problems += checkEveryStepShows(recipe, in: app)
        let cardChoice = app.segmentedControls.buttons["Recipe Card"].firstMatch
        if !(cardChoice.exists && cardChoice.isSelected) {
            problems.append("Recipe Card isn’t picked in the bar")
        }

        // A time in a step opens its timer, as in Step by Step.
        // Some of a step's times report no frame (SwiftUI's links in scaled text), so the first
        // one that has one.
        let links = app.links.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinneros-timer"))
        _ = links.firstMatch.waitForExistence(timeout: 5)
        let timer = links.allElementsBoundByIndex.first { !$0.frame.isEmpty && $0.isHittable }
        if let timer {
            timer.tap()
            let startTimer = app.buttons["Start Timer"].firstMatch
            if startTimer.waitForExistence(timeout: 5) {
                snap(app, "Cooking › Recipe Card › a step’s timer")
                // Not started: a timer left running rings over later checks.
                dismissPopover(app)
                _ = waitGone(startTimer, timeout: 5)
            } else {
                problems.append("Tapping a time on the recipe card didn’t open its timer")
            }
        } else {
            problems.append("The recipe card has no time to tap")
        }

        // Settings: text size and photos, in a small menu.
        let settings = app.buttons["Card Settings"].firstMatch
        if settings.waitForExistence(timeout: 5) {
            settings.tap()
            let larger = app.buttons["Larger"].firstMatch
            let photos =
                app.switches["Show Photos"].firstMatch.exists
                ? app.switches["Show Photos"].firstMatch : app.buttons["Show Photos"].firstMatch
            if !larger.waitForExistence(timeout: 3) || !photos.exists {
                problems.append("The card’s settings have no Larger text or Show Photos")
            }
            dismissPopover(app)
        } else {
            problems.append("The recipe card has no settings")
        }

        // Step by Step and back.
        let stepByStep = app.segmentedControls.buttons["Step by Step"].firstMatch
        stepByStep.tap()
        if !waitGone(card, timeout: 5) { problems.append("Step by Step didn’t leave the recipe card") }
        if !app.staticTexts["Steps"].firstMatch.waitForExistence(timeout: 5) {
            problems.append("Step by Step doesn’t show the steps column")
        }
        snap(app, "Cooking › Recipe Card › back to Step by Step")
        cardChoice.tap()
        if !card.waitForExistence(timeout: 5) { problems.append("Recipe Card didn’t come back") }

        // The last pick is kept: Step by Step, closed and opened again.
        stepByStep.tap()
        _ = waitGone(card, timeout: 5)
        app.terminate()
        app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "keep"])
        if startCooking(recipe.name, in: app) {
            sleep(1)
            if app.descendants(matching: .any)[Self.cardID].firstMatch.exists {
                problems.append("Step by Step wasn’t kept after the app was opened again")
            }
            app.segmentedControls.buttons["Recipe Card"].firstMatch.tap()
            _ = card.waitForExistence(timeout: 5)
        } else {
            problems.append("\(recipe.name)’s cooking screen didn’t open again")
        }
        app.terminate()
        app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "keep"])
        if startCooking(recipe.name, in: app) {
            if !app.descendants(matching: .any)[Self.cardID].firstMatch.waitForExistence(timeout: 5) {
                problems.append("Recipe Card wasn’t kept after the app was opened again")
            }
        }
        // Said before signing out, so a sign-out that goes wrong can't hide what this test found.
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        closeCooking(app)
        signOut(app)
        app.terminate()
    }

    /// A phone, or an upright iPad, opens Step by Step. A phone can still pick the card from the
    /// layout menu.
    @MainActor
    func testEverywhereElseOpensStepByStep() throws {
        guard !isLandscapePad else { throw XCTSkip("An iPad on its side opens the recipe card") }
        let recipe = QARecipeFixture.recipeCardPenne
        let own = try ownHousehold("recipecardphone", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        var problems: [String] = []
        let app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "reset"])
        guard startCooking(recipe.name, in: app) else {
            XCTFail("\(recipe.name)’s cooking screen didn’t open")
            return
        }
        let card = app.descendants(matching: .any)[Self.cardID].firstMatch
        sleep(1)
        if card.exists { problems.append("The cooking screen opened the recipe card, not Step by Step") }

        if UIDevice.current.userInterfaceIdiom == .phone {
            // Never suggested in the bar on a phone.
            if app.segmentedControls.buttons["Recipe Card"].firstMatch.exists {
                problems.append("A phone shows Recipe Card in the bar")
            }
            // But it's there in the layout menu, and works.
            app.buttons["Ingredient Layout"].firstMatch.tap()
            let pick = app.buttons["Recipe Card"].firstMatch
            if pick.waitForExistence(timeout: 5) {
                // Picking it closes the menu.
                pick.tap()
                if card.waitForExistence(timeout: 5) {
                    sleep(2)
                    let first = app.descendants(matching: .any)[Self.stepID(1)].firstMatch
                    if !(first.exists && first.isHittable) {
                        problems.append("The recipe card on a phone doesn’t show Step 1")
                    }
                    snap(app, "Cooking › Recipe Card on a phone")
                } else {
                    problems.append("Picking Recipe Card on a phone didn’t show it")
                }
                // Back to Step by Step, as a phone should be.
                app.buttons["Ingredient Layout"].firstMatch.tap()
                let back = app.buttons["Step by Step"].firstMatch
                if back.waitForExistence(timeout: 5) { back.tap() }
                if !waitGone(card, timeout: 5) { problems.append("Step by Step didn’t come back on a phone") }
            } else {
                problems.append("A phone’s layout menu has no Recipe Card")
            }
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        closeCooking(app)
        signOut(app)
        app.terminate()
    }

    // MARK: Checks

    /// Every step is on the screen at once, whole, with its own words: none scrolled off,
    /// covered or cut by the screen's edges or the bar.
    @MainActor
    private func checkEveryStepShows(_ recipe: QARecipeFixture, in app: XCUIApplication) -> [String] {
        var problems: [String] = []
        let bar = CookingQAChecks.barBottom(app)
        let screen = app.frame
        for (offset, text) in recipe.steps.enumerated() {
            let index = offset + 1
            let step = app.descendants(matching: .any)[Self.stepID(index)].firstMatch
            guard step.waitForExistence(timeout: 5) else {
                problems.append("The recipe card has no Step \(index)")
                continue
            }
            let frame = step.frame
            print("QA-NOTE: Step \(index) at \(frame)")
            if frame.isEmpty {
                problems.append("Step \(index) has no size on the screen: \(frame)")
                continue
            }
            if !step.isHittable { problems.append("Step \(index) can’t be tapped where it is: \(frame)") }
            if frame.minY < bar - 1 || frame.maxY > screen.maxY + 1 || frame.minX < screen.minX - 1
                || frame.maxX > screen.maxX + 1
            {
                problems.append("Step \(index) isn’t whole on the screen: \(frame), the bar ends at \(bar)")
            }
            // Its title and its words: the first few words of the step as written.
            let words = text.split(separator: " ").prefix(4).joined(separator: " ")
            let label = step.label.replacingOccurrences(of: "\u{00A0}", with: " ")
            if !label.contains("Step \(index)") || !label.contains(words) {
                problems.append("Step \(index) doesn’t read “Step \(index)” and “\(words)…”: \(label.prefix(120))")
            }
        }
        return problems
    }

    // MARK: Steps

    /// Opens `recipe` from All Meals and starts cooking, past the walkthrough.
    @MainActor
    private func startCooking(_ recipe: String, in app: XCUIApplication) -> Bool {
        let field = app.textFields["Search meals"].firstMatch
        if !field.exists {
            let search = app.buttons["Search meals"].firstMatch
            reveal(search, in: app, maxSwipes: 12)
            search.tap()
        }
        guard field.waitForExistence(timeout: 5) else { return false }
        field.tap()
        field.typeText(recipe)
        let done = app.buttons["MenuSearchDone"].firstMatch
        if done.waitForExistence(timeout: 2) { done.tap() }
        let cards = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", recipe))
        var card: XCUIElement?
        for _ in 0..<12 where card == nil {
            card = cards.allElementsBoundByIndex.first { $0.isHittable }
            if card == nil { sleep(1) }
        }
        guard let card else { return false }
        card.tap()
        let start = app.buttons["Start Cooking"].firstMatch
        guard start.waitForExistence(timeout: 15) else { return false }
        start.tap()
        let welcome = app.staticTexts["Welcome to Cooking with DinnerOS"]
        if welcome.waitForExistence(timeout: 4) {
            app.buttons["Skip"].firstMatch.tap()
            _ = waitGone(welcome, timeout: 5)
        }
        return openedCooking(recipe, in: app)
    }

    /// Closes a popover or menu with a tap on the bar's empty middle left, where nothing on the
    /// cooking screen is.
    @MainActor
    private func dismissPopover(_ app: XCUIApplication) {
        let bar = CookingQAChecks.barBottom(app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.33, dy: 0))
            .withOffset(CGVector(dx: 0, dy: max(20, bar - 30))).tap()
        sleep(1)
    }

    /// Done on the cooking screen, then back to the Menu.
    @MainActor
    private func closeCooking(_ app: XCUIApplication) {
        let help = app.buttons["How the Cooking Screen Works"].firstMatch
        for _ in 0..<3 where help.exists {
            if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
            _ = waitGone(help, timeout: 3)
        }
        let back = backButton(app)
        if back.waitForExistence(timeout: 5) { back.tap() }
    }
}
