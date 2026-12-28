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
    private static func stepTitleID(_ index: Int) -> String { "cook.recipeCard.step.\(index).title" }
    /// The card's two sides, the button that turns it over, and the front's side panel (issue 33).
    private static let frontID = "cook.recipeCard.front"
    private static let backID = "cook.recipeCard.back"
    private static let flipID = "cook.recipeCard.flip"
    private static let panelID = "cook.recipeCard.panel"
    private static let notesID = "cook.recipeCard.notes"
    private static let ingredientID = "cook.ingredient"
    /// The note saved before the test, shown on the card (build 140).
    private static let note = "Zest the whole lemon next time"

    private static let gridID = "cook.recipeCard.grid"
    /// One line of the steps' text as the card draws it, unseen: its height is the letters' size,
    /// and its label says where the fit is.
    private static let textLineID = "cook.recipeCard.textLine"
    private static func stepTextID(_ index: Int) -> String { "cook.recipeCard.step.\(index).text" }
    private static let topBarID = "cook.recipeCard.topBar"
    /// How far down the side that's showing is scrolled ("Scrolled 240").
    private static let pageScrollID = "cook.recipeCard.pageScroll"
    /// Says whether the card's paper is light or dark ("Appearance: Light").
    private static let paperID = "cook.recipeCard.paper"

    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 600
    }

    /// A phone turned on its side by a test is stood upright again, so no later test starts on
    /// its side, whatever this one did.
    override func tearDown() {
        MainActor.assumeIsolated {
            if UIDevice.current.userInterfaceIdiom == .phone { XCUIDevice.shared.orientation = .portrait }
        }
        super.tearDown()
    }

    private var isLandscapePad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
            && ProcessInfo.processInfo.environment["QA_ORIENTATION"] == "landscape"
    }

    /// On an iPad on its side: the card by default, every step whole on the screen with its text,
    /// a timer to tap, and a pick that's kept after the app is closed and opened again. The back has
    /// the ingredients, by step or all together, and My Notes (issue 33).
    @MainActor
    func testTheRecipeCardFitsAnIPadOnItsSide() throws {
        guard isLandscapePad else { throw XCTSkip("The recipe card opens by default on an iPad on its side") }
        let recipe = QARecipeFixture.recipeCardPenne
        let own = try ownHousehold("recipecard", recipe: "") { own in
            let id = try await own.importRecipe(recipe)
            try await own.saveNote(recipeID: id, text: Self.note)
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
        problems += checkTheBackHasTheIngredients(recipe, in: app)
        problems += checkNotesShow(in: app)
        if !turn(toBack: false, in: app) { problems.append("The card didn’t turn back to its steps") }
        let cardChoice = app.segmentedControls.buttons["Recipe Card"].firstMatch
        if !(cardChoice.exists && cardChoice.isSelected) {
            problems.append("Recipe Card isn’t picked in the bar")
        }

        // A time in a step opens its timer, as in Step by Step.
        problems += checkATimerOpens(in: app, shot: "Cooking › Recipe Card › a step’s timer")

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

        // All together: the back is one list with no step headings, and the front is the same.
        if pickIngredientLayout("All Together", in: app) {
            sleep(1)
            problems += checkEveryStepShows(recipe, in: app).map { "All together: \($0)" }
            problems += checkTheBackHasTheIngredients(recipe, in: app).map { "All together: \($0)" }
            snap(app, "Cooking › Recipe Card › back, ingredients all together")
            problems += checkNotesShow(in: app).map { "All together: \($0)" }
            _ = turn(toBack: false, in: app)
            if !pickIngredientLayout("By Step", in: app) { problems.append("By Step couldn’t be picked again") }
            sleep(1)
        } else {
            problems.append("The layout menu has no All Together")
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
                    // An upright phone's card is one column that scrolls: on an SE, Have Ready
                    // fills the first screen (build 145's QA).
                    reveal(first, in: app, maxSwipes: 6)
                    sleep(1)
                    // On the screen, judged by its frame: a step's box holds its parts, and asking
                    // a container if it's hittable right after a swipe said no while it showed whole
                    // (build 146's QA, large iPhone).
                    let top = first.exists ? CGPoint(x: first.frame.midX, y: first.frame.minY + 20) : .zero
                    if !(first.exists && app.frame.contains(top)) {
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

    /// The card's text size (Merrill on a phone, build 140: Smaller and Larger changed nothing).
    /// Smaller and Larger change the size of an ingredient row on the back, and of the steps' text
    /// wherever there's room: the size is the most the steps get, so where they all have to fit
    /// (issue 33) a bigger pick is never smaller. The pick is kept after the app is opened again.
    @MainActor
    func testTheTextSizeChangesTheCardsText() throws {
        let recipe = QARecipeFixture.recipeCardPenne
        let own = try ownHousehold("cardtextsize", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        var problems: [String] = []
        var app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "reset"])
        guard startCooking(recipe.name, in: app), openCard(in: app) else {
            XCTFail("\(recipe.name)’s recipe card didn’t open")
            return
        }
        func sizes(_ name: String) -> (step: CGFloat, row: CGFloat)? {
            guard pickTextSize(name, in: app) else {
                problems.append("The card’s settings have no \(name) text size")
                return nil
            }
            sleep(2)
            let card = app.descendants(matching: .any)[Self.cardID].firstMatch
            let line = app.descendants(matching: .any)[Self.textLineID].firstMatch
            print("QA-NOTE: \(name): \(line.label)")
            let lineHeight = line.frame.height
            guard turn(toBack: true, in: app) else {
                problems.append("\(name): the card didn’t turn over")
                return nil
            }
            defer { _ = turn(toBack: false, in: app) }
            let row = card.descendants(matching: .any).matching(identifier: Self.ingredientID).firstMatch
            guard lineHeight > 0, row.exists else {
                problems.append("\(name): the card has no step text or ingredient row")
                return nil
            }
            print("QA-NOTE: \(name): a line of the steps \(lineHeight), first ingredient “\(row.label)” \(row.frame)")
            // Default is the card as it opens, shot already (“Cooking › Recipe Card…”).
            if name != "Default" { snap(app, "Cooking › Recipe Card › back, \(name) text") }
            return (lineHeight, row.frame.height)
        }
        let smaller = sizes("Smaller")
        let standard = sizes("Default")
        let larger = sizes("Larger")
        if let smaller, let standard, let larger {
            // A row's height goes with its text's size; a step's text grows more, as it rewraps.
            if !(smaller.row < standard.row - 1 && standard.row < larger.row - 1) {
                problems.append(
                    "An ingredient row’s size doesn’t follow the text size: \(smaller.row), \(standard.row), \(larger.row)"
                )
            }
            if larger.row < smaller.row * 1.15 {
                problems.append(
                    "Larger ingredient rows are barely bigger than Smaller: \(smaller.row) to \(larger.row)")
            }
            // An upright phone's steps scroll, so they always take the size picked.
            let scrolls = UIDevice.current.userInterfaceIdiom == .phone
            let least: CGFloat = scrolls ? 1 : -0.25
            if !(smaller.step < standard.step - least && standard.step < larger.step - least) {
                problems.append(
                    "The steps’ text size doesn’t follow the text size: \(smaller.step), \(standard.step), \(larger.step)"
                )
            }
        }
        // The card fits the screen again: on an iPad on its side, at Default, every step whole.
        if isLandscapePad, pickTextSize("Default", in: app) {
            sleep(2)
            problems += checkEveryStepShows(recipe, in: app).map { "Back to Default: \($0)" }
        }
        // Kept after the app is opened again: Larger, opened again, is Larger's size.
        if let larger, pickTextSize("Larger", in: app) {
            app.terminate()
            app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "keep"])
            if startCooking(recipe.name, in: app), openCard(in: app) {
                sleep(2)
                print(
                    "QA-NOTE: Larger, opened again: \(app.descendants(matching: .any)[Self.textLineID].firstMatch.label)"
                )
                _ = turn(toBack: true, in: app)
                let row = app.descendants(matching: .any)[Self.cardID].firstMatch
                    .descendants(matching: .any).matching(identifier: Self.ingredientID).firstMatch
                if !row.exists || abs(row.frame.height - larger.row) > 2 {
                    problems.append(
                        "Larger wasn’t kept after the app was opened again: \(row.frame.height) for \(larger.row)")
                }
            } else {
                problems.append("The recipe card didn’t open again")
            }
        }
        problems += checkDoneLeavesTheCard(in: app)
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        closeCooking(app)
        signOut(app)
        app.terminate()
    }

    /// A phone on its side (Merrill, build 142): only the recipe card turns. It shows three or
    /// more columns of steps inside the safe area, under a slim top bar, with the rest on
    /// its back. A tick survives the turn, and leaving the card (Step by Step, or Done) stands the app
    /// upright again with the phone still on its side.
    @MainActor
    func testTheCardTurnsOnAPhonesSide() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("An iPad turns every way already; this is the phone's recipe card on its side")
        }
        // iPhone Duo's cover screen stayed upright in the simulator with the card allowing it to
        // turn (build 142): XCUIDevice's turn never reached the app. Not yet checked on a real Duo.
        if (ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "").localizedCaseInsensitiveContains("duo")
        {
            throw XCTSkip("iPhone Duo's cover screen doesn’t turn on its side in the simulator")
        }
        let recipe = QARecipeFixture.recipeCardPenne
        let own = try ownHousehold("cardlandscape", recipe: "") { own in
            let id = try await own.importRecipe(recipe)
            try await own.saveNote(recipeID: id, text: Self.note)
        }
        var problems: [String] = []
        let app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "reset"])
        guard startCooking(recipe.name, in: app) else {
            XCTFail("\(recipe.name)’s cooking screen didn’t open")
            return
        }
        let window = app.windows.firstMatch
        func isUpright() -> Bool { window.frame.height > window.frame.width }

        // Step by Step stays upright with the phone on its side.
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        if !isUpright() { problems.append("Step by Step turned on its side: \(window.frame)") }
        XCUIDevice.shared.orientation = .portrait
        sleep(1)

        guard openCard(in: app) else {
            XCTFail("\(recipe.name)’s recipe card didn’t open")
            return
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        if isUpright() { problems.append("The recipe card didn’t turn with the phone: \(window.frame)") }

        // Three or more columns of steps, every one inside the safe area: under the top bar, and
        // clear of the sides. A phone with a Dynamic Island (or a notch) keeps an inset of at
        // least 44 points on both sides, whichever way it's turned; an SE keeps none.
        let bar = app.descendants(matching: .any)[Self.topBarID].firstMatch
        if bar.waitForExistence(timeout: 5) {
            let inset: CGFloat = window.frame.width >= 800 ? 44 : 0
            let safe = CGRect(
                x: window.frame.minX + inset, y: bar.frame.maxY, width: window.frame.width - 2 * inset,
                height: window.frame.maxY - bar.frame.maxY)
            print("QA-NOTE: on its side, the window is \(window.frame), the top bar \(bar.frame)")
            if bar.frame.minX < safe.minX - 1 || bar.frame.maxX > safe.maxX + 1 {
                problems.append("The top bar isn’t inside the safe area: \(bar.frame) in \(window.frame)")
            }
            var columns = Set<Int>()
            for index in 1...recipe.steps.count {
                let step = app.descendants(matching: .any)[Self.stepID(index)].firstMatch
                guard step.exists, !step.frame.isEmpty else {
                    problems.append("On its side, the card has no Step \(index)")
                    continue
                }
                let frame = step.frame
                print("QA-NOTE: on its side, Step \(index) at \(frame)")
                columns.insert(Int(frame.minX.rounded()))
                if frame.minX < safe.minX - 1 || frame.maxX > safe.maxX + 1 || frame.minY < safe.minY - 1 {
                    problems.append("On its side, Step \(index) is outside the safe area: \(frame), bar \(safe)")
                }
            }
            if columns.count < 3 {
                problems.append("On its side, the card shows \(columns.count) columns of steps, not 3 or more")
            }
        } else {
            problems.append("On its side, the card has no top bar")
        }
        snap(app, "Cooking › Recipe Card › iPhone on its side")

        // Its back has the ingredients and My Notes. A tick survives the turn back, on the same side.
        if turn(toBack: true, in: app) {
            snap(app, "Cooking › Recipe Card › iPhone on its side, back")
            let row = app.descendants(matching: .any).matching(identifier: Self.ingredientID).firstMatch
            if row.waitForExistence(timeout: 3) && row.isHittable {
                let name = row.label
                row.tap()
                sleep(1)
                if !row.isSelected { problems.append("Ticking “\(name)” on its side didn’t tick it") }
                XCUIDevice.shared.orientation = .portrait
                sleep(3)
                if !isUpright() { problems.append("The card didn’t stand up again with the phone: \(window.frame)") }
                if !app.descendants(matching: .any)[Self.backID].firstMatch.exists {
                    problems.append("Standing the phone up turned the card over")
                }
                let after = app.descendants(matching: .any).matching(identifier: Self.ingredientID).firstMatch
                if !(after.exists && after.isSelected) {
                    problems.append("“\(name)” wasn’t still ticked after the phone stood up again")
                }
                if after.exists && after.isHittable { after.tap() }
                XCUIDevice.shared.orientation = .landscapeLeft
                sleep(3)
            } else {
                problems.append("On its side, the back has no ingredient to tick")
            }
            problems += checkNotesShow(in: app)
            if !turn(toBack: false, in: app) { problems.append("On its side, the card didn’t turn back") }
        } else {
            problems.append("On its side, the card didn’t turn over")
        }

        // Step by Step stands the app upright, with the phone still on its side.
        app.buttons["Ingredient Layout"].firstMatch.tap()
        let stepByStep = app.buttons["Step by Step"].firstMatch
        if stepByStep.waitForExistence(timeout: 5) {
            stepByStep.tap()
            let card = app.descendants(matching: .any)[Self.cardID].firstMatch
            if !waitGone(card, timeout: 5) { problems.append("Step by Step didn’t leave the recipe card") }
            sleep(2)
            if !isUpright() {
                problems.append(
                    "Step by Step stayed on its side: \(window.frame), the phone \(XCUIDevice.shared.orientation.rawValue)"
                )
            }
        } else {
            problems.append("The layout menu has no Step by Step on its side")
        }

        // Back to the card, which turns again; then Done stands the app upright.
        if openCard(in: app) {
            sleep(3)
            if isUpright() { problems.append("Back on the card, it didn’t turn with the phone: \(window.frame)") }
        } else {
            problems.append("The recipe card didn’t open again")
        }
        let screenBar = app.buttons["Switch Dish"].firstMatch
        app.buttons["Done"].firstMatch.tap()
        if !waitGone(screenBar, timeout: 5) { problems.append("Done didn’t close the cooking screen") }
        sleep(2)
        if !isUpright() {
            problems.append("After Done, the app stayed on its side: \(window.frame)")
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        let back = backButton(app)
        if back.waitForExistence(timeout: 5) { back.tap() }
        signOut(app)
        app.terminate()
    }

    /// The card is a fixed grid, like a sheet of paper (issue 2, build 143): on an iPad on its
    /// side and a phone turned on its side, three columns of steps read across, every box the same
    /// width and height, the whole grid on the screen with nothing to scroll, and every step's
    /// text whole inside its box, at every text size. A step marked as the one you're on is shot.
    @MainActor
    func testTheCardIsAnEvenGrid() throws {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        guard isLandscapePad || isPhone else {
            throw XCTSkip("The even grid is checked on its side: an iPad on its side, or a phone turned")
        }
        // As in testTheCardTurnsOnAPhonesSide: the Duo's cover screen doesn't turn in the simulator.
        if (ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "").localizedCaseInsensitiveContains("duo")
        {
            throw XCTSkip("iPhone Duo's cover screen doesn’t turn on its side in the simulator")
        }
        let recipe = QARecipeFixture.recipeCardPenne
        let own = try ownHousehold("cardgrid", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        var problems: [String] = []
        let app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "reset"])
        guard startCooking(recipe.name, in: app), openCard(in: app) else {
            XCTFail("\(recipe.name)’s recipe card didn’t open")
            return
        }
        if isPhone {
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(3)
        }
        sleep(2)
        problems += checkEvenGrid(recipe, in: app, size: "Default", mayScroll: isPhone)

        // A step marked as the one you're on: its box is highlighted, the grid stays even.
        let second = app.descendants(matching: .any)[Self.stepTextID(2)].firstMatch
        if second.exists && second.isHittable {
            second.tap()
            sleep(1)
            problems += checkEvenGrid(recipe, in: app, size: "Step 2 marked", mayScroll: isPhone)
            snap(
                app,
                isPhone
                    ? "Cooking › Recipe Card › iPhone on its side, step 2 marked"
                    : "Cooking › Recipe Card › step 2 marked")
            second.tap()
            sleep(1)
        } else {
            problems.append("Step 2’s text can’t be tapped to mark it")
        }

        // Every text size keeps the grid even, on the screen, and every step's text whole.
        for size in ["Smaller", "Larger"] {
            if pickTextSize(size, in: app) {
                sleep(2)
                print("QA-NOTE: \(size): \(app.descendants(matching: .any)[Self.textLineID].firstMatch.label)")
                problems += checkEvenGrid(recipe, in: app, size: size, mayScroll: isPhone)
            } else {
                problems.append("The card’s settings have no \(size) text size")
            }
        }
        _ = pickTextSize("Default", in: app)
        if isPhone {
            XCUIDevice.shared.orientation = .portrait
            sleep(2)
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        closeCooking(app)
        signOut(app)
        app.terminate()
    }

    /// A long recipe (Merrill, build 143): its fifth step runs long. At every text size the grid
    /// stays even and on the screen. The size is the most the text gets (issue 33): on an iPad the
    /// letters shrink until every word of every step is in its box, all of them alike and never
    /// under 13 points, so a bigger pick is never smaller. A phone's text stops at 11 points, and
    /// the longest steps scroll in their own boxes.
    @MainActor
    func testTheCardIsAnEvenGridOnALongRecipe() throws {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        guard isLandscapePad || isPhone else {
            throw XCTSkip("The even grid is checked on its side: an iPad on its side, or a phone turned")
        }
        if (ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "").localizedCaseInsensitiveContains("duo")
        {
            throw XCTSkip("iPhone Duo's cover screen doesn’t turn on its side in the simulator")
        }
        let recipe = QARecipeFixture.recipeCardLongPork
        let own = try ownHousehold("cardlong", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        var problems: [String] = []
        let app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "reset"])
        guard startCooking(recipe.name, in: app), openCard(in: app) else {
            XCTFail("\(recipe.name)’s recipe card didn’t open")
            return
        }
        if isPhone {
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(3)
        }
        sleep(2)
        var lines: [String: CGFloat] = [:]
        for size in ["Smaller", "Default", "Larger"] {
            guard pickTextSize(size, in: app) else {
                problems.append("The card’s settings have no \(size) text size")
                continue
            }
            sleep(2)
            let line = app.descendants(matching: .any)[Self.textLineID].firstMatch
            print("QA-NOTE: Long recipe, \(size): \(line.label)")
            problems += checkEvenGrid(recipe, in: app, size: "Long recipe, \(size)", mayScroll: isPhone)
            problems += checkFloor(in: app, size: "Long recipe, \(size)")
            if line.exists, line.frame.height > 0 {
                lines[size] = line.frame.height
                print("QA-NOTE: Long recipe, \(size): a line of step text is \(line.frame.height) points tall")
            } else {
                problems.append("Long recipe, \(size): the card has no line of step text to measure")
            }
            let five = app.descendants(matching: .any)[Self.stepTextID(5)].firstMatch
            if five.exists { print("QA-NOTE: Long recipe, \(size): Step 5’s text at \(five.frame)") }
            // Where the long step is at the smallest text at every size, one shot is enough.
            if size == "Default" || (!isPhone && lines["Default"] != nil && lines[size] != lines["Default"]) {
                snap(app, "Cooking › Recipe Card › \(isPhone ? "iPhone on its side, " : "")long recipe, \(size) text")
            }
        }
        if let smaller = lines["Smaller"], let standard = lines["Default"], let larger = lines["Larger"] {
            // Within a quarter point, for the frames' rounding.
            if larger < standard - 0.25 || standard < smaller - 0.25 {
                problems.append("A bigger text size is smaller: \(smaller), \(standard), \(larger)")
            }
        }
        _ = pickTextSize("Default", in: app)
        if isPhone {
            XCUIDevice.shared.orientation = .portrait
            sleep(2)
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        closeCooking(app)
        signOut(app)
        app.terminate()
    }

    // MARK: Checks

    /// Light and dark from the card's Aa menu (issue 3): Light turns the card to warm paper with
    /// dark text, Dark to black with white, the whole app at once, and Match device puts back
    /// what the device shows. Then Light once more and Done: Household's Appearance row reads
    /// Light too, as the menu sets the same app-wide setting, and Match device is set back there.
    /// On an iPad on its side and on a phone turned on its side, with a
    /// step marked, and both of the card's sides shot.
    @MainActor
    func testTheCardsAaMenuSwitchesLightAndDark() throws {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        guard isLandscapePad || isPhone else {
            throw XCTSkip("The card's paper is shot on its side: an iPad on its side, or a phone turned")
        }
        if (ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "").localizedCaseInsensitiveContains("duo")
        {
            throw XCTSkip("iPhone Duo's cover screen doesn’t turn on its side in the simulator")
        }
        let recipe = QARecipeFixture.recipeCardPenne
        let own = try ownHousehold("cardpaper", recipe: "") { own in
            let id = try await own.importRecipe(recipe)
            try await own.saveNote(recipeID: id, text: Self.note)
        }
        var problems: [String] = []
        let app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "reset"])
        guard startCooking(recipe.name, in: app), openCard(in: app) else {
            XCTFail("\(recipe.name)’s recipe card didn’t open")
            return
        }
        if isPhone {
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(3)
        }
        sleep(2)
        let paper = app.descendants(matching: .any)[Self.paperID].firstMatch
        guard paper.waitForExistence(timeout: 5) else {
            XCTFail("The card has no paper marker (QA_MARKERS)")
            return
        }
        // What the device shows, to come back to after Match device.
        let device = paper.label
        print("QA-NOTE: the card opens on \(device)")

        // The step you're on and its green shows in both shots (step 3, as
        // the even-grid test shoots step 2 marked).
        let third = app.descendants(matching: .any)[Self.stepTextID(3)].firstMatch
        if third.waitForExistence(timeout: 3) && third.isHittable {
            third.tap()
            sleep(1)
        } else {
            problems.append("Step 3’s text can’t be tapped to mark it")
        }
        sleep(1)
        let place = isPhone ? "iPhone on its side, " : ""
        for (choice, light) in [("Light", true), ("Dark", false)] {
            guard pickInCardSettings(choice, in: app) else {
                problems.append("The card’s Aa menu has no \(choice)")
                continue
            }
            sleep(2)
            print("QA-NOTE: after \(choice), card \(paper.label)")
            let label = "Appearance: \(choice)"
            if paper.label != label { problems.append("After \(choice), the card says “\(paper.label)”") }
            // The paper itself: the screen's average brightness.
            let shown = screenBrightness()
            print("QA-NOTE: \(choice) card brightness \(shown)")
            if light ? shown < 0.6 : shown > 0.35 {
                problems.append("After \(choice), the card’s screen is \(String(format: "%.2f", shown)) bright")
            }
            // Only the look the device isn't is shot: the card's own shots already show the other,
            // and this one would repeat them. Named for that, not the look, so a light device and
            // its dark twin take the same shots (the publisher's light and dark check).
            let opposite = label != device
            if opposite {
                snap(app, "Cooking › Recipe Card › \(place)paper set opposite the device")
            }
            if opposite, turn(toBack: true, in: app) {
                snap(app, "Cooking › Recipe Card › \(place)back on the opposite paper")
                if !turn(toBack: false, in: app) { problems.append("The card didn’t turn back in \(choice)") }
            }
        }
        if pickInCardSettings("Match device", in: app) {
            sleep(2)
            if paper.label != device {
                problems.append("Match device left the card on “\(paper.label)”, not \(device)")
            }
        } else {
            problems.append("The card’s Aa menu has no Match device")
        }
        if third.exists && third.isHittable { third.tap() }
        // Light once more, for the rest of the app: the card's menu sets the same Appearance as
        // Household, so after Done, Household's row reads Light and the app is light.
        let lightAgain = pickInCardSettings("Light", in: app)
        if !lightAgain { problems.append("The card’s Aa menu has no Light the second time") }
        sleep(1)
        if paper.label != "Appearance: Light" { problems.append("Light again left the card on “\(paper.label)”") }
        if isPhone {
            XCUIDevice.shared.orientation = .portrait
            sleep(2)
        }
        closeCooking(app)
        openHouseholdAppearance(app)
        let row = appearancePickerValue(in: app)
        if row != "Light" { problems.append("After Light on the card, Household’s Appearance reads “\(row)”") }
        let household = appearanceApplied(in: app)
        if household != "Appearance: Light" {
            problems.append("After Light on the card, Household shows “\(household)”")
        }
        let shown = screenBrightness()
        print("QA-NOTE: Household after Light on the card, brightness \(shown)")
        if shown < 0.5 {
            problems.append("After Light on the card, Household is still dark (\(String(format: "%.2f", shown)))")
        }
        // Back to Match device, so the next test runs in the simulator's own appearance.
        pickAppearance("Match device", in: app)
        if appearancePickerValue(in: app) != "Match device" {
            problems.append("Household’s Appearance didn’t go back to Match device")
        }
        let back = appearanceApplied(in: app)
        if back != device { problems.append("Match device in Household shows “\(back)”, not \(device)") }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        signOut(app)
        app.terminate()
    }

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
            let labels = ([step.label] + step.descendants(matching: .any).allElementsBoundByIndex.map(\.label))
                .map { $0.replacingOccurrences(of: "\u{00A0}", with: " ") }
            if !labels.contains(where: { $0.contains("Step \(index)") })
                || !labels.contains(where: { $0.contains(words) })
            {
                problems.append(
                    "Step \(index) doesn’t read “Step \(index)” and “\(words)…”: \(labels.joined(separator: " | ").prefix(160))"
                )
            }
        }
        return problems
    }

    /// The steps are an even grid: every box the same width and height (within a point), three
    /// across (or one per step for fewer), read across, the whole grid on the screen, nothing that
    /// scrolls when it's swiped, and every step's text whole inside its box (with `mayScroll`, a
    /// step may be longer than its box, and then it says it scrolls).
    @MainActor
    private func checkEvenGrid(
        _ recipe: QARecipeFixture, in app: XCUIApplication, size: String, mayScroll: Bool = false,
        columns wanted: Int = 3
    ) -> [String] {
        var problems: [String] = []
        let screen = app.windows.firstMatch.frame
        var boxes: [CGRect] = []
        for index in 1...recipe.steps.count {
            let step = app.descendants(matching: .any)[Self.stepID(index)].firstMatch
            guard step.waitForExistence(timeout: 5), !step.frame.isEmpty else {
                problems.append("\(size): the card has no Step \(index)")
                continue
            }
            let box = step.frame
            boxes.append(box)
            print("QA-NOTE: \(size): Step \(index)’s box at \(box)")
            if !screen.insetBy(dx: -1, dy: -1).contains(box) {
                problems.append("\(size): Step \(index)’s box isn’t whole on the screen: \(box) in \(screen)")
            }
            let text = app.descendants(matching: .any)[Self.stepTextID(index)].firstMatch
            guard text.exists, !text.frame.isEmpty else {
                problems.append("\(size): Step \(index) has no text in its box")
                continue
            }
            print("QA-NOTE: \(size): Step \(index)’s text at \(text.frame)")
            let title = app.descendants(matching: .any)[Self.stepTitleID(index)].firstMatch
            if !title.exists || title.frame.maxY > text.frame.minY + 1 && scrolled(index, in: app) == nil {
                problems.append("\(size): Step \(index) has no title over its text")
            }
            let whole = box.insetBy(dx: -1, dy: -1).contains(text.frame)
            let scrolls = scrolled(index, in: app) != nil
            if scrolls { print("QA-NOTE: \(size): Step \(index) scrolls in its box") }
            if scrolls && !mayScroll { problems.append("\(size): Step \(index) scrolls instead of fitting") }
            if !whole && !scrolls {
                problems.append("\(size): Step \(index)’s text is cut: \(text.frame) in \(box)")
            }
        }
        guard boxes.count == recipe.steps.count else { return problems }
        let widths = boxes.map(\.width), heights = boxes.map(\.height)
        if (widths.max() ?? 0) - (widths.min() ?? 0) > 1 {
            problems.append("\(size): the boxes aren’t all one width: \(widths)")
        }
        if (heights.max() ?? 0) - (heights.min() ?? 0) > 1 {
            problems.append("\(size): the boxes aren’t all one height: \(heights)")
        }
        let columns = Set(boxes.map { Int($0.minX.rounded()) }).count
        if columns != min(wanted, recipe.steps.count) {
            problems.append("\(size): \(columns) columns of steps, not \(wanted)")
        }
        // Read across: 1, 2, 3 in the first row, 4 under 1.
        if wanted == 3, recipe.steps.count >= 4 {
            if abs(boxes[1].minY - boxes[0].minY) > 1 || boxes[1].minX <= boxes[0].minX {
                problems.append("\(size): Step 2 isn’t beside Step 1: \(boxes[1]) and \(boxes[0])")
            }
            if boxes[3].minY <= boxes[0].maxY - 1 || abs(boxes[3].minX - boxes[0].minX) > 1 {
                problems.append("\(size): Step 4 isn’t under Step 1: \(boxes[3]) and \(boxes[0])")
            }
        }
        let grid = app.descendants(matching: .any)[Self.gridID].firstMatch
        if grid.exists {
            print("QA-NOTE: \(size): the grid at \(grid.frame) on \(screen)")
            if grid.frame.maxY > screen.maxY + 1 {
                problems.append("\(size): the grid runs past the screen’s bottom: \(grid.frame) on \(screen)")
            }
        } else {
            problems.append("\(size): the card has no grid")
        }
        // Nothing to scroll: a swipe up on Step 1's text leaves the grid where it was. A card that
        // did scroll is put back, so the next check starts from its top.
        let text = app.descendants(matching: .any)[Self.stepTextID(1)].firstMatch
        if text.exists && text.isHittable && screen.intersects(text.frame) {
            let before = boxes[0]
            text.swipeUp()
            sleep(1)
            let after = app.descendants(matching: .any)[Self.stepID(1)].firstMatch.frame
            if abs(after.minY - before.minY) > 1 {
                problems.append("\(size): the card scrolled: Step 1 moved from \(before) to \(after)")
                app.descendants(matching: .any)[Self.gridID].firstMatch.swipeDown()
                sleep(1)
            }
        } else {
            problems.append("\(size): Step 1’s text isn’t on the screen to swipe: \(text.frame)")
        }
        return problems
    }

    /// The steps' text is never under 13 points on an iPad, or 11 on a phone (issue 33): body text
    /// is 17 points at a scale of 1.
    @MainActor
    private func checkFloor(in app: XCUIApplication, size: String) -> [String] {
        let label = app.descendants(matching: .any)[Self.textLineID].firstMatch.label
        guard let words = label.components(separatedBy: "scale ").last, let scale = Double(words) else {
            return ["\(size): the steps’ text has no scale: “\(label)”"]
        }
        let least = UIDevice.current.userInterfaceIdiom == .phone ? 11.0 : 13
        return scale * 17 < least - 0.05 ? ["\(size): the steps’ text is \(scale * 17) points, under \(least)"] : []
    }

    /// Turns the card over by its button, unless that side shows already.
    @MainActor
    private func turn(toBack: Bool, in app: XCUIApplication) -> Bool {
        let side = app.descendants(matching: .any)[toBack ? Self.backID : Self.frontID].firstMatch
        if side.exists { return true }
        let button = app.buttons[Self.flipID].firstMatch
        guard button.waitForExistence(timeout: 5) else { return false }
        button.tap()
        let turned = side.waitForExistence(timeout: 5)
        sleep(1)
        return turned
    }

    /// Turns the card to its back: every ingredient is there, and the first can be ticked. Leaves
    /// the back showing.
    @MainActor
    private func checkTheBackHasTheIngredients(_ recipe: QARecipeFixture, in app: XCUIApplication) -> [String] {
        guard turn(toBack: true, in: app) else { return ["The card doesn’t turn over to its ingredients"] }
        var problems: [String] = []
        let rows = app.descendants(matching: .any).matching(identifier: Self.ingredientID)
        let labels = rows.allElementsBoundByIndex.map { $0.label.lowercased() }
        print("QA-NOTE: the back lists \(labels.count) lines for \(recipe.ingredients.count) ingredients")
        for ingredient in recipe.ingredients {
            let word = String(ingredient.name.lowercased().split(separator: " ").last ?? "")
            let stem = word.hasSuffix("s") ? String(word.dropLast()) : word
            if !labels.contains(where: { $0.contains(stem) }) {
                problems.append("\(ingredient.name) isn’t on the card’s back")
            }
        }
        let row = rows.firstMatch
        if row.exists, row.isHittable {
            row.tap()
            sleep(1)
            if !row.isSelected { problems.append("Ticking “\(row.label)” on the card didn’t tick it") }
            row.tap()
        } else {
            problems.append("The first ingredient on the back can’t be tapped")
        }
        return problems
    }

    /// A time in a step's text opens its timer setup, which is closed again without starting it.
    @MainActor
    private func checkATimerOpens(in app: XCUIApplication, shot: String?) -> [String] {
        // Some of a step's times report no frame, or one off to the side where the text wraps
        // (SwiftUI's links in scaled text), so each one that has a frame is tried in turn.
        let links = app.links.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinneros-timer"))
        _ = links.firstMatch.waitForExistence(timeout: 5)
        let candidates = links.allElementsBoundByIndex.filter { !$0.frame.isEmpty && $0.isHittable }
        guard !candidates.isEmpty else { return ["The recipe card has no time to tap"] }
        let startTimer = app.buttons["Start Timer"].firstMatch
        var opened = false
        for timer in candidates.prefix(5) where !opened {
            print("QA-NOTE: tapping the time “\(timer.label)” at \(timer.frame)")
            timer.tap()
            opened = startTimer.waitForExistence(timeout: 3)
        }
        guard opened else { return ["Tapping a time on the recipe card didn’t open its timer"] }
        if let shot { snap(app, shot) }
        // Not started: a timer left running rings over later checks.
        dismissPopover(app)
        _ = waitGone(startTimer, timeout: 5)
        return []
    }

    /// Done shows on the card and can be tapped, on every device, and it leaves the cooking
    /// screen. iPhone Duo's cover screen once hid it, as Step by Step has its own Done beside the
    /// dish's name there and the card has none (build 141's matrix).
    @MainActor
    private func checkDoneLeavesTheCard(in app: XCUIApplication) -> [String] {
        let card = app.descendants(matching: .any)[Self.cardID].firstMatch
        guard card.exists else { return ["The recipe card isn’t showing to check its Done"] }
        let done = app.buttons["Done"].firstMatch
        guard done.waitForExistence(timeout: 5) else { return ["The recipe card has no Done"] }
        guard done.isHittable else { return ["The recipe card’s Done can’t be tapped: \(done.frame)"] }
        done.tap()
        if !waitGone(app.buttons["Switch Dish"].firstMatch, timeout: 5) {
            return ["Done on the recipe card didn’t leave the cooking screen"]
        }
        return []
    }

    /// The note saved before the test shows on the card's back, whole on the screen once scrolled to.
    @MainActor
    private func checkNotesShow(in app: XCUIApplication) -> [String] {
        let notes = app.descendants(matching: .any)[Self.notesID].firstMatch
        guard notes.waitForExistence(timeout: 5) else { return ["My Notes doesn’t show on the recipe card"] }
        let text = notes.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", Self.note)).firstMatch
        if !text.exists { return ["My Notes on the card doesn’t show the saved note"] }
        let back = app.descendants(matching: .any)[Self.backID].firstMatch
        for _ in 0..<4 where notes.frame.maxY > app.frame.maxY { back.swipeUp() }
        let frame = notes.frame
        print("QA-NOTE: My Notes at \(frame)")
        if frame.isEmpty || frame.maxY > app.frame.maxY + 1 || frame.minY < CookingQAChecks.barBottom(app) - 1 {
            return ["My Notes isn’t whole on the screen: \(frame)"]
        }
        return []
    }

    // MARK: Steps

    /// Picks "By Step" or "All Together" in the Ingredient Layout menu, then closes it.
    @MainActor
    private func pickIngredientLayout(_ title: String, in app: XCUIApplication) -> Bool {
        app.buttons["Ingredient Layout"].firstMatch.tap()
        let pick = app.buttons[title].firstMatch
        guard pick.waitForExistence(timeout: 5) else { return false }
        pick.tap()
        sleep(1)
        if pick.exists { dismissPopover(app) }
        return true
    }

    /// Shows the recipe card: from the bar where it's offered, from the layout menu on a phone.
    @MainActor
    private func openCard(in app: XCUIApplication) -> Bool {
        let card = app.descendants(matching: .any)[Self.cardID].firstMatch
        if card.waitForExistence(timeout: 3) { return true }
        let inBar = app.segmentedControls.buttons["Recipe Card"].firstMatch
        if inBar.exists {
            inBar.tap()
        } else {
            app.buttons["Ingredient Layout"].firstMatch.tap()
            let pick = app.buttons["Recipe Card"].firstMatch
            guard pick.waitForExistence(timeout: 5) else { return false }
            pick.tap()
        }
        return card.waitForExistence(timeout: 5)
    }

    /// Picks a text size in the card's settings menu.
    @MainActor
    private func pickTextSize(_ name: String, in app: XCUIApplication) -> Bool {
        pickInCardSettings(name, in: app)
    }

    /// Picks a choice in the card's settings menu (Aa): a text size, or Light, Dark or Match device.
    @MainActor
    private func pickInCardSettings(_ name: String, in app: XCUIApplication) -> Bool {
        let settings = app.buttons["Card Settings"].firstMatch
        guard settings.waitForExistence(timeout: 5) else { return false }
        settings.tap()
        let pick = app.buttons[name].firstMatch
        // Once more if the menu didn't open (a phone on its side, build 143's QA).
        if !pick.waitForExistence(timeout: 3) {
            dismissPopover(app)
            settings.tap()
        }
        guard pick.waitForExistence(timeout: 3) else {
            dismissPopover(app)
            return false
        }
        // The menu's own row: the one on the screen, as another element may share its name (the
        // card's Dark, the menu's last row, was missed by a tap on the first match in build 145).
        let matches = app.buttons.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex
        print("QA-NOTE: \(name) in the Aa menu: \(matches.map { "\($0.frame) hittable \($0.isHittable)" })")
        let row = matches.last { $0.isHittable } ?? pick
        row.tap()
        sleep(1)
        if pick.exists { dismissPopover(app) }
        return true
    }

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
        // The view switcher's in the bar on every device; a small phone's help is in the settings.
        let layout = app.buttons["Switch Dish"].firstMatch
        // Its bar takes a moment to come back when a phone's stood upright.
        _ = layout.waitForExistence(timeout: 3)
        for _ in 0..<3 where layout.exists {
            if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
            _ = waitGone(layout, timeout: 3)
        }
        let back = backButton(app)
        if back.waitForExistence(timeout: 5) { back.tap() }
    }
}

// MARK: The floating timer tray (issue 5)

extension RecipeCardQATests {
    private static let trayID = "cook.timerTray"
    private static let trayCornerID = "cook.timerTray.corner"

    /// Opens the card with `timers` already running (`QA_COOK_TIMERS`).
    @MainActor
    private func openCard(
        _ recipe: QARecipeFixture, as own: QAOwnHousehold, timers: Int, keepCorner: Bool = false
    ) -> XCUIApplication? {
        var environment = ["QA_COOK_VIEW": "card", "QA_COOK_TIMERS": "\(timers)"]
        if keepCorner { environment["QA_TIMER_TRAY"] = "keep" }
        let app = launchSignedIn(as: own, environment: environment)
        guard startCooking(recipe.name, in: app), openCard(in: app) else { return nil }
        sleep(3)
        return app
    }

    @MainActor
    private func trayCorner(in app: XCUIApplication) -> String {
        app.descendants(matching: .any)[Self.trayCornerID].firstMatch.label
    }

    @MainActor
    private func timerButton(_ number: Int, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Timer \(number) timer")).firstMatch
    }

    /// The card's grid, its letters' size, and Step 1's text: what a timer must never change.
    @MainActor
    private func cardLayout(in app: XCUIApplication) -> (grid: CGRect, line: String, lineHeight: CGFloat, step: CGRect)
    {
        let line = app.descendants(matching: .any)[Self.textLineID].firstMatch
        return (
            app.descendants(matching: .any)[Self.gridID].firstMatch.frame, line.label, line.frame.height,
            app.descendants(matching: .any)[Self.stepTextID(1)].firstMatch.frame
        )
    }

    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5
            && abs(a.height - b.height) < 0.5
    }

    /// Timers float over the card (Merrill, Dec 11: each new timer pushed the card up and its
    /// text shrank). With 0, 1, 3 and 25 timers the grid, its letters and Step 1's text are
    /// where and how big they were; the tray stops growing at its cap and its list scrolls.
    @MainActor
    func testTimersNeverChangeTheCard() throws {
        let recipe = QARecipeFixture.recipeCardPenne
        let own = try ownHousehold("timertray", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        var problems: [String] = []
        var none: (grid: CGRect, line: String, lineHeight: CGFloat, step: CGRect)?
        for count in [0, 1, 3, 25] {
            guard let app = openCard(recipe, as: own, timers: count) else {
                problems.append("\(count) timers: the card didn’t open")
                continue
            }
            let now = cardLayout(in: app)
            let tray = app.descendants(matching: .any)[Self.trayID].firstMatch
            print(
                "QA-NOTE: \(count) timers: tray \(tray.exists ? "\(tray.frame)" : "none"), grid \(now.grid), \(now.line), Step 1 \(now.step)"
            )
            if now.grid.isEmpty { problems.append("\(count) timers: no grid to measure") }
            if count == 0 {
                none = now
                if tray.exists { problems.append("With no timers there’s a tray") }
            } else if let none {
                if !tray.exists { problems.append("\(count) timers: no timer tray") }
                if !timerButton(count, in: app).exists {
                    problems.append("\(count) timers: timer \(count) isn’t in the tray")
                }
                if !Self.same(now.grid, none.grid) {
                    problems.append("\(count) timers moved the grid: \(none.grid) to \(now.grid)")
                }
                if now.line != none.line || abs(now.lineHeight - none.lineHeight) >= 0.5 {
                    problems.append("\(count) timers changed the text size: \(none.line) to \(now.line)")
                }
                if !Self.same(now.step, none.step) {
                    problems.append("\(count) timers moved Step 1’s text: \(none.step) to \(now.step)")
                }
            }
            if count == 3 {
                problems += Self.timersLineUp(in: app)
                snap(app, "Cooking › Recipe Card › 3 timers")
            }
            if count == 25, tray.exists {
                // Capped: three timers and the top of a fourth, never past half the screen.
                if tray.frame.height > 300 || tray.frame.height > app.frame.height * 0.5 {
                    problems.append("With 25 timers the tray is \(Int(tray.frame.height)) points tall")
                }
                // Whole timers (Merrill's build 148 review), and under them only the top of the
                // next one, fading out, to say the list scrolls (build 151).
                let cut = app.descendants(matching: .any).matching(identifier: "cook.timerTray.timer")
                    .allElementsBoundByIndex.map(\.frame)
                    .filter { $0.intersects(tray.frame) && !tray.frame.insetBy(dx: -1, dy: -1).contains($0) }
                let peeks = cut.filter { $0.minY > tray.frame.midY && tray.frame.maxY - $0.minY <= $0.height * 0.5 + 1 }
                if cut.count != 1 || peeks.count != 1 {
                    problems.append(
                        "With 25 timers, \(cut.count) show cut by the tray’s edge, not just the top of the next one")
                }
                let last = timerButton(25, in: app)
                func showsLast() -> Bool { tray.frame.contains(CGPoint(x: last.frame.midX, y: last.frame.midY)) }
                if showsLast() { problems.append("The 25th timer shows without scrolling, so the tray didn’t cap") }
                for _ in 0..<12 where !showsLast() { tray.swipeUp(velocity: .fast) }
                if !showsLast() { problems.append("The tray’s list doesn’t scroll to the 25th timer") }
                if trayCorner(in: app) != "bottomTrailing" {
                    problems.append("Scrolling the timers moved the tray to \(trayCorner(in: app))")
                }
                snap(app, "Cooking › Recipe Card › 25 timers, scrolled to the last")
                if !Self.same(cardLayout(in: app).grid, none?.grid ?? .zero) {
                    problems.append("Scrolling the timers moved the grid")
                }
            }
            app.terminate()
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    /// Issue 5: with 3, 4 and 25 timers running, in each corner, the tray holds every timer,
    /// three show whole without scrolling, and scrolling reaches the last. Runs light or dark and
    /// on whichever device the matrix gives it.
    @MainActor
    func testThreeRunningTimersShowInEachCorner() throws { checkTimersReachable(3) }

    @MainActor
    func testFourRunningTimersScrollInEachCorner() throws { checkTimersReachable(4) }

    @MainActor
    func testTwentyFiveRunningTimersScrollToTheLast() throws { checkTimersReachable(25) }

    /// `count` timers running (issue 5): the tray holds them all in each corner, three show
    /// whole without scrolling (or all, if fewer), and scrolling reaches the last. One launch per
    /// count, so each test stays well inside the 10-minute limit.
    @MainActor
    private func checkTimersReachable(_ count: Int) {
        let recipe = QARecipeFixture.recipeCardPenne
        guard
            let own = try? ownHousehold(
                "timertrayreach\(count)", recipe: "",
                setup: { own in
                    _ = try await own.importRecipe(recipe)
                })
        else {
            XCTFail("Couldn’t set up the household")
            return
        }
        var problems: [String] = []
        func note(_ problem: String) {
            print("QA-NOTE: \(problem)")
            problems.append(problem)
        }
        let corners: [(String, String, CGVector)] = [
            ("bottomTrailing", "bottom right", CGVector(dx: 0.85, dy: 0.85)),
            ("topTrailing", "top right", CGVector(dx: 0.85, dy: 0.3)),
            ("topLeading", "top left", CGVector(dx: 0.15, dy: 0.3)),
            ("bottomLeading", "bottom left", CGVector(dx: 0.15, dy: 0.85)),
        ]
        guard let app = openCard(recipe, as: own, timers: count) else {
            XCTFail("\(count) timers: the card didn’t open")
            return
        }
        let tray = app.descendants(matching: .any)[Self.trayID].firstMatch
        guard tray.waitForExistence(timeout: 5) else {
            XCTFail("\(count) timers: no timer tray")
            app.terminate()
            return
        }
        func inTray(_ n: Int) -> Bool {
            let button = timerButton(n, in: app)
            return button.exists && tray.frame.contains(button.frame.insetBy(dx: 1, dy: 1))
        }
        // Soonest first: timer 1 is at the top, the last at the bottom.
        func reachLast() -> Bool {
            for _ in 0..<12 where !inTray(count) { tray.swipeUp(velocity: .fast) }
            let reached = inTray(count)
            for _ in 0..<12 where !inTray(1) { tray.swipeDown(velocity: .fast) }
            return reached
        }
        for (index, (corner, name, spot)) in corners.enumerated() {
            if index > 0 {
                let start = tray.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97))
                start.press(forDuration: 0.8, thenDragTo: app.coordinate(withNormalizedOffset: spot))
                sleep(2)
            }
            let here = "\(count) timers, \(name)"
            if trayCorner(in: app) != corner { note("\(here): the tray is in “\(trayCorner(in: app))”") }
            let pills = app.descendants(matching: .any).matching(identifier: "cook.timerTray.timer").count
            if pills != count { note("\(here): the tray holds \(pills) timers") }
            let shown = (1...min(count, 4)).filter(inTray).count
            if shown != min(count, 3) {
                note("\(here): \(shown) timers show whole without scrolling, not \(min(count, 3))")
            }
            // Three timers are the "3 timers" shot testTimersNeverChangeTheCard keeps already: the
            // same screen twice stopped build 152's screenshots.
            if index == 0, count != 3 { snap(app, "Cooking › Recipe Card › \(count) running timers") }
            if count > 3, !reachLast() { note("\(here): scrolling never reaches timer \(count)") }
        }
        app.terminate()
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    /// Build 150 on Merrill's iPhone: three timers tapped, two shown (issue 5). A timer was reused
    /// by its name, and real timers are named from the step: two steps cooking the pasta, or two
    /// times in one step, became one. Taps real times on the card, no seeded timers: every
    /// tapped time is its own timer, the same time tapped again gives back its timer, and three
    /// show whole with no scrolling.
    @MainActor
    func testEveryTappedTimeIsItsOwnTimer() throws {
        let recipe = QARecipeFixture.timerTwins
        let own = try ownHousehold("timertwins", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        guard let app = openCard(recipe, as: own, timers: 0) else {
            XCTFail("The card didn’t open")
            return
        }
        var problems: [String] = []
        let tray = app.descendants(matching: .any)[Self.trayID].firstMatch
        func pills() -> Int { app.descendants(matching: .any).matching(identifier: "cook.timerTray.timer").count }
        // By the link's step and time: its words read "8 minutes" with a no-break space.
        func tapTime(_ words: String) -> Bool {
            let (step, minutes) =
                [
                    "8 minutes": (1, 8), "2 minutes": (2, 2), "3 minutes": (3, 3), "4 minutes": (3, 4),
                ][words] ?? (0, 0)
            let link = app.links.matching(
                NSPredicate(
                    format: "identifier BEGINSWITH %@", "dinneros-timer://start?step=\(step)&low=\(minutes * 60)&")
            ).firstMatch
            guard link.waitForExistence(timeout: 5) else { return false }
            // On a small phone the tray can sit over the time: drag it to the other half of the
            // screen, as a cook would.
            if tray.exists, tray.frame.intersects(link.frame) {
                let up = link.frame.midY > app.frame.midY
                tray.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).press(
                    forDuration: 0.8,
                    thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: up ? 0.3 : 0.85)))
                sleep(2)
            }
            // An upright phone's card scrolls.
            if app.frame.width < 600 { reveal(link, in: app) }
            print("QA-NOTE: \(words) at \(link.frame), tray \(tray.exists ? tray.frame : .zero)")
            // Where it's drawn: on an iPad the test runner can't always work out a link's own hit
            // point, though a finger there opens it.
            link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let start = app.buttons["Start Timer"].firstMatch
            guard start.waitForExistence(timeout: 5) else { return false }
            start.tap()
            _ = waitGone(start, timeout: 5)
            sleep(1)
            return true
        }
        // Pasta in step 1, pasta in step 2, and step 3's first time: two share the name "Pasta".
        for (words, expected) in [("8 minutes", 1), ("2 minutes", 2), ("3 minutes", 3)] {
            if !tapTime(words) { problems.append("Couldn’t start the “\(words)” timer") }
            if pills() != expected {
                problems.append("After “\(words)” the tray holds \(pills()) timers, not \(expected)")
            }
        }
        print(
            "QA-NOTE: timers \(app.descendants(matching: .any).matching(identifier: "cook.timerTray.timer").allElementsBoundByIndex.map(\.label))"
        )
        let shown =
            !tray.exists
            ? 0
            : app.descendants(matching: .any).matching(identifier: "cook.timerTray.timer")
                .allElementsBoundByIndex.filter { tray.frame.contains($0.frame.insetBy(dx: 1, dy: 1)) }.count
        if shown != 3 { problems.append("\(shown) of 3 timers show whole without scrolling, tray at \(tray.frame)") }
        snap(app, "Cooking › Recipe Card › three tapped timers")
        // Step 3's second time: the same step, its own timer.
        if !tapTime("4 minutes") { problems.append("Couldn’t start the “4 minutes” timer") }
        if pills() != 4 { problems.append("Two times in one step: the tray holds \(pills()) timers, not 4") }
        snap(app, "Cooking › Recipe Card › four tapped timers")
        // The pasta's first time again: its own timer, a fifth (Merrill, build 154).
        if !tapTime("8 minutes") { problems.append("Couldn’t start the “8 minutes” timer a second time") }
        if pills() != 5 { problems.append("The same time tapped again: the tray holds \(pills()) timers, not 5") }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        app.terminate()
    }

    /// Merrill, build 154: the same time tapped again starts another timer. Three taps on one
    /// time, with sync on, are three timers in the tray, told apart by number, and all three are
    /// still there after the app is opened again.
    @MainActor
    func testTappingTheSameTimeThreeTimesStartsThreeTimers() throws {
        let recipe = QARecipeFixture.timerTwins
        let own = try ownHousehold("timerthrice", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        guard let app = openCard(recipe, as: own, timers: 0) else {
            XCTFail("The card didn’t open")
            return
        }
        var problems: [String] = []
        let tray = app.descendants(matching: .any)[Self.trayID].firstMatch
        func labels(_ app: XCUIApplication) -> [String] {
            app.descendants(matching: .any).matching(identifier: "cook.timerTray.timer")
                .allElementsBoundByIndex.map(\.label)
        }
        for tap in 1...3 {
            let link = app.links.matching(NSPredicate(
                format: "identifier BEGINSWITH %@", "dinneros-timer://start?step=1&low=480&")).firstMatch
            guard link.waitForExistence(timeout: 5) else {
                problems.append("The time wasn’t there for tap \(tap)")
                break
            }
            if tray.exists, tray.frame.intersects(link.frame) {
                let up = link.frame.midY > app.frame.midY
                tray.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).press(
                    forDuration: 0.8,
                    thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: up ? 0.3 : 0.85)))
                sleep(2)
            }
            link.tap()
            let start = app.buttons["Start Timer"].firstMatch
            guard start.waitForExistence(timeout: 5) else {
                problems.append("Tap \(tap) didn’t ask how long")
                break
            }
            start.tap()
            _ = waitGone(start, timeout: 5)
            sleep(1)
        }
        if labels(app).count != 3 { problems.append("The tray holds \(labels(app).count) timers, not 3") }
        snap(app, "Cooking › Recipe Card › the same time tapped three times")
        // Given time to reach the kitchen, then the app is opened again.
        sleep(5)
        app.terminate()
        if let again = openCard(recipe, as: own, timers: 0) {
            sleep(5)
            let back = labels(again)
            if back.count != 3 { problems.append("Opened again, the tray holds \(back.count) timers, not 3") }
            if Set(back.map { $0.components(separatedBy: " timer").first ?? $0 }).count != 3 {
                problems.append("The three timers can’t be told apart: \(back)")
            }
        } else {
            problems.append("The card didn’t open again after the relaunch")
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    /// Merrill's build 148 review: timers of uneven widths, unevenly spaced. Each is as wide as
    /// the others, and the gaps between them match.
    @MainActor
    static func timersLineUp(in app: XCUIApplication) -> [String] {
        let shown = app.descendants(matching: .any).matching(identifier: "cook.timerTray.timer").allElementsBoundByIndex
            .map(\.frame).filter { !$0.isEmpty }.sorted { $0.minY < $1.minY }
        guard shown.count >= 2 else { return ["Only \(shown.count) timers to line up"] }
        var problems: [String] = []
        let widths = shown.map(\.width)
        if let w = widths.max(), let n = widths.min(), w - n > 0.5 {
            problems.append("The timers have different widths: \(widths.map { Int($0) })")
        }
        let gaps = zip(shown, shown.dropFirst()).map { $1.minY - $0.maxY }
        if let g = gaps.max(), let n = gaps.min(), g - n > 1 {
            problems.append("The gaps between timers differ: \(gaps.map { Int($0) })")
        }
        return problems
    }

    /// Press, hold and drag the tray: it lands in each corner, a tap on a timer still opens its
    /// controls, and the corner is kept after the app is opened again.
    @MainActor
    func testTheTimerTraySnapsToEachCornerAndKeepsIt() throws {
        let recipe = QARecipeFixture.recipeCardPenne
        let own = try ownHousehold("timertraycorners", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        var problems: [String] = []
        guard let app = openCard(recipe, as: own, timers: 3) else {
            XCTFail("\(recipe.name)’s recipe card didn’t open")
            return
        }
        let tray = app.descendants(matching: .any)[Self.trayID].firstMatch
        guard tray.waitForExistence(timeout: 5) else {
            XCTFail("No timer tray with 3 timers running")
            return
        }
        if trayCorner(in: app) != "bottomTrailing" {
            problems.append("The tray starts in “\(trayCorner(in: app))”, not the bottom right")
        }
        let before = cardLayout(in: app)
        let targets: [(String, String, CGVector)] = [
            ("topTrailing", "top right", CGVector(dx: 0.85, dy: 0.3)),
            ("bottomLeading", "bottom left", CGVector(dx: 0.15, dy: 0.85)),
            ("bottomTrailing", "bottom right", CGVector(dx: 0.85, dy: 0.85)),
            ("topLeading", "top left", CGVector(dx: 0.15, dy: 0.3)),
        ]
        for (corner, name, spot) in targets {
            // Held on the tray's edge, clear of the timers' own buttons.
            let start = tray.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97))
            start.press(forDuration: 0.8, thenDragTo: app.coordinate(withNormalizedOffset: spot))
            sleep(2)
            let landed = trayCorner(in: app)
            print("QA-NOTE: dragged to the \(name): \(landed), tray \(tray.frame)")
            if landed != corner { problems.append("Dragged to the \(name), the tray landed in “\(landed)”") }
            // Letting go over a timer doesn't press it (build 148's QA: it opened, and gained
            // minutes).
            if app.buttons["Pause"].firstMatch.exists {
                problems.append("Dragging the tray to the \(name) opened a timer’s controls")
            }
            let frame = tray.frame, screen = app.frame
            if (frame.midX < screen.midX) != corner.contains("Leading")
                || (frame.midY < screen.midY) != corner.hasPrefix("top")
            {
                problems.append("In the \(name), the tray is drawn at \(frame)")
            }
            // The bottom right is the "3 timers" shot already, so it isn't taken twice.
            if corner != "bottomTrailing" { snap(app, "Cooking › Recipe Card › timers in the \(name) corner") }
        }
        let moved = cardLayout(in: app)
        if !Self.same(moved.grid, before.grid) || moved.line != before.line {
            problems.append("Moving the tray changed the card: \(before.grid) to \(moved.grid)")
        }
        // A tap on a timer still opens its controls, and folds them again.
        let first = timerButton(1, in: app)
        if first.waitForExistence(timeout: 3) {
            first.tap()
            if !app.buttons["Pause"].firstMatch.waitForExistence(timeout: 3) {
                problems.append("Tapping a timer in the tray didn’t open its controls")
            }
            if trayCorner(in: app) != "topLeading" { problems.append("Tapping a timer moved the tray") }
            first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        } else {
            problems.append("No first timer to tap")
        }
        // Kept after the app is opened again.
        app.terminate()
        if let again = openCard(recipe, as: own, timers: 1, keepCorner: true) {
            if trayCorner(in: again) != "topLeading" {
                problems.append("Opened again, the tray is in “\(trayCorner(in: again))”, not the top left")
            }
        } else {
            problems.append("The card didn’t open again after the relaunch")
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    /// Step by Step keeps its text where it was with 25 timers running, as the card does: the
    /// timers float over it (issue 5).
    @MainActor
    func testTimersNeverMoveStepByStep() throws {
        let recipe = QARecipeFixture.recipeCardPenne
        let own = try ownHousehold("timertraysteps", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        var problems: [String] = []
        var none: (CGRect, CGRect)?
        for count in [0, 25] {
            let app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "steps", "QA_COOK_TIMERS": "\(count)"])
            guard startCooking(recipe.name, in: app) else {
                problems.append("\(count) timers: cooking didn’t open")
                continue
            }
            // A phone shows the steps on a tab of their own.
            let tab = app.segmentedControls.buttons["Steps"].firstMatch
            if tab.exists, tab.isHittable { tab.tap() }
            sleep(3)
            let step = { (n: Int) in
                app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Step \(n),"))
                    .firstMatch
            }
            let frames = (step(1).frame, step(2).frame)
            print("QA-NOTE: Step by Step with \(count) timers: \(frames)")
            if !step(1).exists { problems.append("\(count) timers: Step 1 isn’t on the screen") }
            let tray = app.descendants(matching: .any)[Self.trayID].firstMatch
            if count > 0 {
                if !tray.exists { problems.append("\(count) timers: no timers floating over Step by Step") }
                if tray.frame.height > app.frame.height * 0.4 {
                    problems.append("\(count) timers: the timers are \(tray.frame.height) points tall")
                }
                snap(app, "Cooking › Step by Step › 25 timers")
            }
            if let none {
                if !Self.same(frames.0, none.0) || !Self.same(frames.1, none.1) {
                    problems.append("\(count) timers moved Step by Step: \(none) to \(frames)")
                }
            } else {
                none = frames
            }
            app.terminate()
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    /// The cooking guide covers both views, the floating timers and the Aa menu (issue 5): each
    /// page's title is on the screen, and each page after the welcome is shot.
    @MainActor
    func testTheCookingGuideCoversTheViewsAndTimers() throws {
        let recipe = QARecipeFixture.recipeCardPenne
        let own = try ownHousehold("cookguide", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        var problems: [String] = []
        let app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "steps"])
        guard startCooking(recipe.name, in: app) else {
            XCTFail("Cooking didn’t open")
            return
        }
        app.buttons["How the Cooking Screen Works"].firstMatch.tap()
        let pages: [(String, String)] = [
            ("Welcome to Cooking with DinnerOS", "grouped by the step"),
            ("Follow the Steps", "green time"),
            ("Two Ways to Read a Recipe", "Recipe Card fits the whole recipe"),
            ("Run a Few Timers at Once", "drag them to any corner"),
            ("Make It Yours", "tap Aa"),
        ]
        for (index, (title, words)) in pages.enumerated() {
            let heading = app.staticTexts[title].firstMatch
            guard heading.waitForExistence(timeout: 5) else {
                problems.append("Page \(index + 1) isn’t “\(title)”")
                break
            }
            let line = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
            if !line.exists { problems.append("“\(title)” doesn’t say “\(words)”") }
            if !app.frame.contains(heading.frame) {
                problems.append("“\(title)” is off the screen at \(heading.frame)")
            }
            // The first page is the welcome screen ScreensQATests already keeps as "Cooking ›
            // Welcome": a second shot of it is the same screen twice, which never publishes.
            if index > 0 { snap(app, "Cooking › Guide › \(title)") }
            let next = app.buttons[index == pages.count - 1 ? "Start Cooking" : "Next"].firstMatch
            guard next.exists else {
                problems.append("“\(title)” has no way on")
                break
            }
            next.tap()
            sleep(1)
        }
        if !openedCooking(recipe.name, in: app) { problems.append("Start Cooking didn’t close the guide") }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        app.terminate()
    }
}

// MARK: Every step can be picked (issue 25)

extension RecipeCardQATests {
    /// Merrill's build 156, an iPad on its side: only the middle column's steps answered a tap.
    /// Every step's box is tapped in its
    /// padding, the corner no step's text reaches, so a short step answers there as
    /// well as a long one, and every ingredient is on the back. Runs on an iPad on
    /// its side, an upright iPad and a phone on its side.
    @MainActor
    func testEveryStepCanBePicked() throws {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        guard isLandscapePad || isPhone || UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("No recipe card on this device")
        }
        if (ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "").localizedCaseInsensitiveContains("duo")
        {
            throw XCTSkip("iPhone Duo's cover screen doesn’t turn on its side in the simulator")
        }
        let recipe = QARecipeFixture.recipeCardPenne
        let own = try ownHousehold("cardpick", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        var problems: [String] = []
        let app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "reset"])
        guard startCooking(recipe.name, in: app), openCard(in: app) else {
            XCTFail("\(recipe.name)’s recipe card didn’t open")
            return
        }
        if isPhone {
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(3)
        }
        sleep(2)

        for index in 1...recipe.steps.count {
            let box = app.descendants(matching: .any)[Self.stepID(index)].firstMatch
            guard box.waitForExistence(timeout: 5), !box.frame.isEmpty else {
                problems.append("Step \(index) isn’t on the card")
                continue
            }
            // The middle of the box's bottom edge, 4 points in: padding only. Not its corner, which
            // for the last step is the corner of the screen, where iPadOS has a gesture of its own.
            let edge = box.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: box.frame.width / 2, dy: box.frame.height - 4))
            edge.tap()
            sleep(1)
            if !isMarked(index, in: app) { problems.append("Tapping Step \(index)’s box didn’t pick it") }
            // And its text, which always worked: its first words, since the middle can be a time,
            // which opens its timer.
            let text = app.descendants(matching: .any)[Self.stepTextID(index)].firstMatch
            if text.exists, text.isHittable {
                text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 20, dy: 14)).tap()
                sleep(1)
                if isMarked(index, in: app) { problems.append("Tapping Step \(index)’s text again didn’t clear it") }
            } else {
                edge.tap()
                sleep(1)
            }
        }

        problems += checkTheBackHasTheIngredients(recipe, in: app)
        if isPhone { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        closeCooking(app)
        signOut(app)
        app.terminate()
    }

    /// Whether the step shows as the one picked.
    @MainActor
    private func isMarked(_ index: Int, in app: XCUIApplication) -> Bool {
        app.descendants(matching: .any)[Self.stepID(index)].firstMatch.isSelected
    }
}

// MARK: Larger text, and steps that scroll on their own (issue 25)

extension RecipeCardQATests {
    private static func scrollID(_ index: Int) -> String { "cook.recipeCard.step.\(index).scroll" }

    /// How far Step `index`'s box is scrolled, read from its marker ("Scrolled 120").
    @MainActor
    private func scrolled(_ index: Int, in app: XCUIApplication) -> Int? {
        let marker = app.descendants(matching: .any)[Self.scrollID(index)].firstMatch
        guard marker.exists else { return nil }
        return Int(marker.label.replacingOccurrences(of: "Scrolled ", with: ""))
    }

    /// Merrill's product call (issue 25): a step too long for its box even at the smallest text
    /// scrolls inside it. A drag scrolls and a tap picks. Its place, the back's place and the side
    /// that shows are all kept when another step is picked, on turning the card over, after Step by
    /// Step and back, and after leaving the cooking screen (issue 33).
    @MainActor
    func testTheLargestTextScrollsEachStepOnItsOwnAndKeepsItsPlace() throws {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        if (ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "").localizedCaseInsensitiveContains("duo")
        {
            throw XCTSkip("iPhone Duo's cover screen doesn’t turn on its side in the simulator")
        }
        let recipe = QARecipeFixture.recipeCardVeryLong
        let long = QARecipeFixture.veryLongStep
        let own = try ownHousehold("cardscroll", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        var problems: [String] = []
        let app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "reset"])
        guard startCooking(recipe.name, in: app), openCard(in: app) else {
            XCTFail("\(recipe.name)’s recipe card didn’t open")
            return
        }
        if isPhone { XCUIDevice.shared.orientation = .landscapeLeft }
        sleep(3)
        if !pickTextSize("Largest", in: app) { problems.append("The card’s settings have no Largest text size") }
        sleep(2)
        let device =
            isPhone ? "iPhone on its side" : (app.frame.width > app.frame.height ? "iPad on its side" : "iPad upright")
        problems += checkFloor(in: app, size: "Largest")

        // Dragged, the long step scrolls inside its box, which doesn't move or get picked.
        let box = app.descendants(matching: .any)[Self.stepID(long)].firstMatch
        let before = box.frame
        box.swipeUp()
        sleep(2)
        guard let place = scrolled(long, in: app), place > 0 else {
            XCTFail("Step \(long) didn’t scroll when dragged")
            return
        }
        if !Self.same(box.frame, before) {
            problems.append("Step \(long)’s box moved as it scrolled: \(before) to \(box.frame)")
        }
        if isMarkedStep(long, in: app) { problems.append("Dragging Step \(long) picked it") }
        snap(app, "Cooking › Recipe Card › a very long step scrolled, \(device)")

        // The back, scrolled down where there's more than fits.
        func backPlace() -> Int {
            let marker = app.descendants(matching: .any)[Self.pageScrollID].firstMatch
            return Int(marker.label.replacingOccurrences(of: "Scrolled ", with: "")) ?? -1
        }
        guard turn(toBack: true, in: app) else {
            XCTFail("The card didn’t turn over")
            return
        }
        app.descendants(matching: .any)[Self.backID].firstMatch.swipeUp()
        sleep(2)
        let down = backPlace()
        print("QA-NOTE: Step \(long) at \(place), the back at \(down)")
        if isPhone, down <= 0 { problems.append("The back didn’t scroll at the largest text") }

        /// The side given shows, and turning over finds both sides where they were left.
        func checkPlaces(_ when: String, onBack: Bool) {
            let side = app.descendants(matching: .any)[onBack ? Self.backID : Self.frontID].firstMatch
            if !side.waitForExistence(timeout: 5) {
                problems.append("\(when), the card shows its \(onBack ? "front" : "back")")
            }
            for back in [onBack, !onBack, onBack] {
                guard turn(toBack: back, in: app) else {
                    problems.append("\(when), the card doesn’t turn over")
                    return
                }
                let now = back ? backPlace() : (scrolled(long, in: app) ?? -1)
                if abs(now - (back ? down : place)) > 1 {
                    problems.append(
                        "\(when), \(back ? "the back" : "Step \(long)") is at \(now), not \(back ? down : place)")
                }
            }
        }
        /// Step by Step and back: from the bar on an iPad, the layout menu on a phone.
        func stepByStepAndBack() {
            let stepByStep = app.segmentedControls.buttons["Step by Step"].firstMatch
            if stepByStep.exists {
                stepByStep.tap()
                sleep(2)
                app.segmentedControls.buttons["Recipe Card"].firstMatch.tap()
            } else {
                app.buttons["Ingredient Layout"].firstMatch.tap()
                app.buttons["Step by Step"].firstMatch.tap()
                sleep(2)
                _ = openCard(in: app)
            }
            sleep(3)
        }
        stepByStepAndBack()
        checkPlaces("After Step by Step and back from the ingredients", onBack: true)

        // Leaving the cooking screen and coming back.
        app.buttons["Done"].firstMatch.tap()
        let start = app.buttons["Start Cooking"].firstMatch
        if start.waitForExistence(timeout: 10) {
            sleep(1)
            start.tap()
            if openedCooking(recipe.name, in: app), openCard(in: app) {
                if isPhone {
                    // Leaving stood the app upright with the phone still on its side: turn it again.
                    XCUIDevice.shared.orientation = .portrait
                    sleep(1)
                    XCUIDevice.shared.orientation = .landscapeLeft
                }
                sleep(4)
                checkPlaces("After Done and Start Cooking", onBack: true)
            } else {
                problems.append("The recipe card didn’t open again")
            }
        } else {
            problems.append("Done didn’t go back to the recipe")
        }

        // Picking another step, then Step by Step and back from the steps.
        _ = turn(toBack: false, in: app)
        let other = app.descendants(matching: .any)[Self.stepID(1)].firstMatch
        other.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: other.frame.width - 4, dy: other.frame.height - 4)).tap()
        sleep(1)
        if !isMarkedStep(1, in: app) { problems.append("Tapping Step 1 didn’t pick it") }
        checkPlaces("After picking Step 1", onBack: false)
        stepByStepAndBack()
        checkPlaces("After Step by Step and back from the steps", onBack: false)

        if isPhone { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        _ = pickTextSize("Default", in: app)
        closeCooking(app)
        signOut(app)
        app.terminate()
    }

    /// The card is like a printed one (issue 33): the steps on the front, the ingredients on the
    /// back, turned over by a swipe either way or by the button. At Default and Larger, on an iPad
    /// on its side and upright and a phone on its side, every step of a long six-step recipe shows
    /// at once in even boxes with its photo and title, beside a tip, the tools and the pantry
    /// staples, with no ingredient list on that side. On an iPad nothing scrolls. Each side is shot.
    @MainActor
    func testTheCardTurnsOverBySwipeAndByButton() throws {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        if (ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "").localizedCaseInsensitiveContains("duo")
        {
            throw XCTSkip("iPhone Duo's cover screen doesn’t turn on its side in the simulator")
        }
        let recipe = QARecipeFixture.recipeCardTwoLong
        let own = try ownHousehold("cardflip", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        var problems: [String] = []
        let app = launchSignedIn(as: own, environment: ["QA_COOK_VIEW": "reset"])
        guard startCooking(recipe.name, in: app), openCard(in: app) else {
            XCTFail("\(recipe.name)’s recipe card didn’t open")
            return
        }
        if isPhone { XCUIDevice.shared.orientation = .landscapeLeft }
        sleep(4)
        let upright = app.frame.height > app.frame.width
        let device = isPhone ? "iPhone on its side" : (upright ? "iPad upright" : "iPad on its side")
        let front = app.descendants(matching: .any)[Self.frontID].firstMatch
        let back = app.descendants(matching: .any)[Self.backID].firstMatch
        func swipe(left: Bool, toBack: Bool) {
            // Across a step's own text, where a cook's thumb is.
            if left { (front.exists ? front : back).swipeLeft() } else { (front.exists ? front : back).swipeRight() }
            sleep(1)
            if !(toBack ? back : front).waitForExistence(timeout: 5) || (toBack ? front : back).exists {
                problems.append(
                    "A swipe \(left ? "left" : "right") didn’t turn the card to its \(toBack ? "back" : "front")")
            }
        }
        var scales: [Double] = []
        for size in ["Default", "Larger"] {
            if !pickTextSize(size, in: app) { problems.append("The card’s settings have no \(size) text size") }
            sleep(2)
            if !front.exists { problems.append("\(size): the card doesn’t open on its steps") }
            let line = app.descendants(matching: .any)[Self.textLineID].firstMatch.label
            print("QA-NOTE: \(size): \(line)")
            scales.append(line.components(separatedBy: "scale ").last.flatMap { Double($0) } ?? 0)
            problems += checkFloor(in: app, size: size)
            problems += checkEvenGrid(recipe, in: app, size: size, mayScroll: isPhone, columns: upright ? 2 : 3)
            let panel = app.descendants(matching: .any)[Self.panelID].firstMatch
            for part in ["Tip", "Tools", "Pantry Staples"] where !panel.staticTexts[part].firstMatch.exists {
                // The recipe's own words decide whether it has a tip.
                if part == "Tip" {
                    print("QA-NOTE: the panel has no tip")
                } else {
                    problems.append("\(size): the side panel has no \(part)")
                }
            }
            if !upright, panel.exists, abs(panel.frame.width / app.frame.width - 0.21) > 0.04 {
                problems.append("\(size): the side panel is \(panel.frame.width) of \(app.frame.width) points wide")
            }
            if app.descendants(matching: .any).matching(identifier: Self.ingredientID).firstMatch.exists {
                problems.append("\(size): the ingredients are on the steps’ side")
            }
            // A phone's long steps are at the smallest text at both sizes: the same screen.
            if !isPhone || scales.count < 2 || scales[1] != scales[0] {
                snap(app, "Cooking › Recipe Card › front, \(size) text, \(device)")
            }
            problems += checkTheBackHasTheIngredients(recipe, in: app).map { "\(size): \($0)" }
            snap(app, "Cooking › Recipe Card › back, \(size) text, \(device)")
            if !turn(toBack: false, in: app) { problems.append("\(size): the button didn’t turn the card back") }
            swipe(left: true, toBack: true)
            swipe(left: false, toBack: false)
            swipe(left: false, toBack: true)
            swipe(left: true, toBack: false)
        }
        // The same where the long steps have already given up their photos: a phone, and an 11-inch iPad.
        let bare = !app.descendants(matching: .any)["cook.recipeCard.step.2.photo"].firstMatch.exists
        if scales.count == 2, bare ? scales[1] < scales[0] - 0.01 : scales[1] < scales[0] + 0.02 {
            problems.append("Larger text is \(scales[1]) of full size, and Default is \(scales[0])")
        }
        if isPhone { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
        _ = pickTextSize("Default", in: app)
        closeCooking(app)
        signOut(app)
        app.terminate()
    }

    @MainActor
    private func isMarkedStep(_ index: Int, in app: XCUIApplication) -> Bool {
        app.descendants(matching: .any)[Self.stepID(index)].firstMatch.isSelected
    }
}

// MARK: The timer setup stays on the screen (issue 31)

extension RecipeCardQATests {
    /// Merrill, Dec 27, iPad landscape: a time in a top-row step opened its timer setup above the
    /// step, off the top of the screen and over the Step by Step / Recipe Card switch. Run on each
    /// device in the matrix (iPad 13-inch, a large iPhone): the time in the first row opens the
    /// setup, and its digits, the minus and plus, the caption and Start all sit inside the
    /// window, clear of the toolbar's switch, in each orientation the device turns to.
    @MainActor
    func testTimerSetupOpensWhollyOnScreen() throws {
        let recipe = QARecipeFixture.timerTwins
        let own = try ownHousehold("timeronscreen", recipe: "") { own in
            _ = try await own.importRecipe(recipe)
        }
        let orientations: [(String, UIDeviceOrientation)] =
            UIDevice.current.userInterfaceIdiom == .pad
            ? [("landscape", .landscapeLeft), ("portrait", .portrait)]
            : [("landscape", .landscapeLeft)]
        var problems: [String] = []
        for (name, orientation) in orientations {
            XCUIDevice.shared.orientation = orientation
            guard let app = openCard(recipe, as: own, timers: 0) else {
                problems.append("\(name): the card didn’t open")
                continue
            }
            // Step by Step stood a phone upright as the app opened.
            XCUIDevice.shared.orientation = .portrait
            XCUIDevice.shared.orientation = orientation
            sleep(3)
            let links = app.links.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinneros-timer"))
            _ = links.firstMatch.waitForExistence(timeout: 5)
            // The time nearest the top of the screen is in the top row.
            let topmost = links.allElementsBoundByIndex
                .filter { !$0.frame.isEmpty && $0.isHittable }
                .min { $0.frame.minY < $1.frame.minY }
            guard let topmost else { problems.append("\(name): no time to tap"); continue }
            topmost.tap()
            let start = app.buttons["Start Timer"].firstMatch
            guard start.waitForExistence(timeout: 5) else {
                problems.append("\(name): tapping the time didn’t open its timer")
                continue
            }
            sleep(1)
            let parts: [XCUIElement] = [
                start, app.buttons["Less time"].firstMatch, app.buttons["More time"].firstMatch,
                app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "The recipe says")).firstMatch,
                app.staticTexts.matching(
                    NSPredicate(format: "label MATCHES %@", "[0-9]+:[0-9]{2}(:[0-9]{2})?|[0-9]+ (sec|min|hr).*")
                ).firstMatch,
            ]
            let window = app.windows.firstMatch.frame
            // The status bar and home bar are inside the window's frame; keep clear of both.
            let safe = window.inset(by: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0))
            let toggle = app.segmentedControls.firstMatch
            for part in parts {
                guard part.exists else { problems.append("\(name): part of the timer is missing"); continue }
                if !safe.contains(part.frame) {
                    problems.append("\(name): \(part.label) at \(part.frame) is outside \(safe)")
                }
                if toggle.exists, part.frame.intersects(toggle.frame) {
                    problems.append("\(name): \(part.label) covers the toolbar switch")
                }
            }
            snap(app, "Cooking › Recipe Card › timer setup, \(name)")
            dismissPopover(app)
        }
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }
}
