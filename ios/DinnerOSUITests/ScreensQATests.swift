import XCTest

/// Screens the tab sweep doesn't reach by tapping rows: a brand-new person's first run, the
/// paywall a household without Plus sees, recipe pages of every kind, cooking, and the sheets
/// behind buttons. Each step keeps a screenshot and checks for blank or unnamed buttons.
/// Light or dark comes from the simulator (`xcrun simctl ui <device> appearance dark`).
final class ScreensQATests: XCTestCase {
    /// The typed-by-hand recipe's ingredients (TYPED in scripts/qa-starter-library.sh), each of
    /// which its cooking list must show on some screen.
    static let typedIngredients = [
        "Bow Tie Pasta", "Basil Pesto", "Grape Tomatoes", "Baby Spinach", "Parmesan Cheese", "Lemon", "Olive Oil",
        "Garlic", "Pine Nuts", "Fresh Basil", "Red Pepper Flakes", "Salt", "Black Pepper",
    ]

    private var problems: [String] = []

    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    // MARK: A new person

    @MainActor
    func testNewPersonFirstRun() throws {
        applyOrientation()
        let app = XCUIApplication()
        // Marks a photo showing its placeholder, for the Shared Recipes check.
        app.launchEnvironment["QA_MARKERS"] = "1"
        app.launch()
        let subject = app.textFields["Subject"]
        let person = QAPeople.subject("Maya Rivera")
        let signIn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Developer sign-in'")).firstMatch
        if subject.waitForExistence(timeout: 8) {
            subject.tap()
            subject.press(forDuration: 1.0)
            if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
            subject.typeText(person)
        } else {
            XCTFail("Already signed in: uninstall the app before this test")
            return
        }
        // Signs in only once the whole run-unique subject is in. On the Duo (build 124 rerun,
        // duo-dark) the button was tapped while it still read "Developer sign-in as Maya Riv": the
        // field had only "maya-riv", a subject an earlier run had already set up, so sign-in went
        // past Set Up Your Household straight to the welcome and Join with a Code wasn't there.
        let typed = NSPredicate(format: "value == %@", person)
        if XCTWaiter.wait(for: [expectation(for: typed, evaluatedWith: subject)], timeout: 5) != .completed {
            subject.press(forDuration: 1.0)
            if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
            subject.typeText(person)
        }
        XCTAssertEqual(subject.value as? String, person, "The sign-in subject didn’t take the whole name")
        let fullLabel = NSPredicate(format: "label ENDSWITH %@", "Maya Rivera")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: fullLabel, evaluatedWith: signIn)], timeout: 5), .completed,
            "Developer sign-in reads “\(signIn.label)”, not the whole name")
        signIn.tap()

        XCTAssertTrue(app.staticTexts["Set Up Your Household"].waitForExistence(timeout: 15))
        shot(app, "First run › Set Up Your Household")
        let join = app.staticTexts["Join with a Code"].firstMatch
        XCTAssertTrue(join.waitForExistence(timeout: 5), "Set Up Your Household has no Join with a Code")
        join.tap()
        // The pushed screen, settled: its code field is on screen and the push has finished.
        let codeField = app.textFields.firstMatch
        _ = codeField.waitForExistence(timeout: 5)
        waitStill(app)
        shot(app, "First run › Join with a Code")
        back(app)
        app.staticTexts["Create a Household"].tap()
        let name = app.textFields["Household Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        shot(app, "First run › New Household")
        name.tap()
        name.typeText("Rivera Kitchen")
        app.buttons["Create"].tap()

        XCTAssertTrue(app.staticTexts["Welcome to DinnerOS"].waitForExistence(timeout: 15))
        // On an iPad the welcome's sections share out its sheet: about 140 empty points sat over
        // Start Planning on its side (Hark's build 124 review).
        if UIDevice.current.userInterfaceIdiom == .pad {
            let options = NSPredicate(format: "label BEGINSWITH 'Add a Recipe' OR label BEGINSWITH 'Shared Recipes'")
            let lastOption = app.buttons.matching(options).allElementsBoundByIndex.map(\.frame)
                .max { $0.maxY < $1.maxY }
            let start = app.buttons["Start Planning"].firstMatch.frame
            if let lastOption, !start.isEmpty {
                XCTAssertLessThan(
                    start.minY - lastOption.maxY, 100,
                    "The welcome leaves \(Int(start.minY - lastOption.maxY)) empty points over Start Planning")
            }
        }
        shot(app, "First run › Welcome")

        // A starter recipe from Shared Recipes, opened from the welcome screen.
        app.staticTexts["Shared Recipes"].firstMatch.tap()
        sleep(3)
        shot(app, "Shared Recipes")
        problems += MenuQAChecks.checkSharedRecipeRows(app, screen: "Shared Recipes")
        problems += MenuQAChecks.checkSharedRecipesCentered(app, screen: "Shared Recipes (\(mode))")
        // A recipe card in one of the rows (decision 710).
        if app.buttons["DiscoverCard"].firstMatch.waitForExistence(timeout: 5) {
            // The same recipe in light and dark (Hark's build 123 review, round 12, item 8: the
            // two modes photographed different recipes): picked by name, not by place.
            let first = starterCard(app)
            print("QA-INFO: Shared Recipes: opening “\(first.label)”")
            first.tap()
            sleep(3)
            waitForPushToSettle(app)
            shot(app, "Recipe page › starter (Shared Recipes)")
            // Its time and servings line rests clear of Add to Library's fade (Hark's build 123
            // review, round 12, item 2).
            problems += FadeQAChecks.checkMetaLine(in: app, screen: "Recipe page › starter (Shared Recipes) (\(mode))")
            problems += checkRecipeTextLines(app, screen: "Recipe page › starter (Shared Recipes) (\(mode))")
            let note = app.descendants(matching: .any)["qa.starterSpacing"].firstMatch
            print("QA-NOTE: starter spacing at open: \(note.exists ? note.label : "not reported")")
            // As it opens, the next ingredient's name shows above Add to Library's fade (Hark's
            // build 123 review, round 11: a large iPhone showed 2 of 15, then a blank band).
            problems += checkNextStarterIngredient(
                app, screen: "Recipe page › starter (Shared Recipes) (\(mode))", image: capture(app).image)
            starterIngredients(app)
            back(app)
        } else {
            problems.append("Shared Recipes: nothing to open")
        }
        back(app)

        if app.buttons["Start Planning"].waitForExistence(timeout: 5) { app.buttons["Start Planning"].tap() }
        XCTAssertTrue(app.buttons["Menu"].firstMatch.waitForExistence(timeout: 10))
        shot(app, "Menu › new household")
        // With no recipes, the hint under Autopilot doesn't point "below" at All Meals' No
        // Recipes Yet (Hark's build 124 review).
        if app.staticTexts["No Recipes Yet"].exists,
            app.staticTexts["You can also add meals yourself below."].exists
        {
            problems.append("Menu › new household (\(mode)): says “add meals yourself below” over No Recipes Yet")
        }
        for tab in ["Shop", "Pantry"] {
            app.buttons[tab].firstMatch.tap()
            sleep(2)
            shot(app, "\(tab) › new household")
        }

        // The paywall: this household has no Plus.
        app.buttons["Household"].firstMatch.tap()
        sleep(2)
        // A household without Plus: "No Plus yet" and the way to Plus. On an iPad it differs from
        // the sweep's Household tab in under 1% of the screen, so the pair is allowed
        // (QAShotCompare.allowedPairs; build 122 round 4, Hark's item 15a).
        shot(app, "Household › new household")
        let plus = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Plus'")).firstMatch
        if plus.waitForExistence(timeout: 5) {
            plus.tap()
            sleep(3)
            shot(app, "Plus paywall")
            back(app)
        } else {
            problems.append("Household: no way to Plus for a household without it")
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    // MARK: Recipe pages and cooking

    /// The typed-by-hand recipe's page and cooking screen, a test of its own so neither this nor
    /// the deeper screens runs near the 10-minute limit on an iPad (build 121 round 2).
    @MainActor
    func testTypedRecipePageAndCooking() throws {
        recipePageAndCooking("typed by hand", key: "QA_MANUAL_NAME")
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    /// The imported recipe's page and cooking screen.
    @MainActor
    func testImportedRecipePageAndCooking() throws {
        recipePageAndCooking("imported", key: "QA_IMPORTED_NAME")
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    /// Recipe pages: typed by hand, imported from a meal kit. Found the way a person would,
    /// by searching All Meals (XCTest's own link opening signed the app out).
    @MainActor
    private func recipePageAndCooking(_ kind: String, key: String) {
        let app = launchSignedIn()
        let env = ProcessInfo.processInfo.environment
        guard let recipe = env[key] else {
            problems.append("Recipe page › \(kind): no name given")
            return
        }
        // Every ingredient the API gives the recipe, as its pages name it, must be in some shot:
        // the typed recipe's are known; the imported one's come from the API (Hark's build 123
        // review, round 9, item 9: "17 items", and no check that Butter was in a shot).
        let typedRecipe = kind == "typed by hand"
        let apiNames = typedRecipe ? Self.typedIngredients : apiIngredientNames(recipe: recipe)
        if apiNames == nil {
            problems.append("Recipe page › \(kind): couldn’t read \(recipe)’s ingredients from the API")
        }
        let field = app.textFields["Search meals"].firstMatch
        if !field.exists {
            let search = app.buttons["Search meals"].firstMatch
            // All Meals is the Menu's last section and the list is lazy: on a large iPhone
            // with a full week it can take more than 12 swipes to reach (build 121).
            reveal(search, in: app, maxSwipes: 24)
            // Missed it (the lazy list skipped past, or a carousel took the swipe): from the
            // top once more.
            if !search.exists {
                scrollToTop(app)
                scrollToTop(app)
                reveal(search, in: app, maxSwipes: 24)
            }
            search.tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        let typed = (field.value as? String) ?? ""
        if !typed.isEmpty, typed != "Search meals" {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: typed.count))
        }
        field.typeText(recipe)
        // The results, loaded: no gray loading card in the screenshot.
        _ = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", recipe)).firstMatch
            .waitForExistence(timeout: 10)
        waitForKeyboardToSettle(app)
        snap(app, "Menu › search typed, \(kind) (\(mode))")
        problems += MenuQAChecks.checkSearchAddAtMargin(
            app, recipe: recipe, screen: "Menu › search typed, \(kind) (\(mode))")
        problems += MenuQAChecks.checkSearchResultClearOfKeyboard(
            app, recipe: recipe, screen: "Menu › search typed, \(kind) (\(mode))")
        // Put the keyboard away with Done, then tap the result card that's on screen: the same
        // name can also sit in a carousel further up.
        let done = app.buttons["MenuSearchDone"].firstMatch
        if done.waitForExistence(timeout: 2) { done.tap() }
        _ = waitGone(app.keyboards.firstMatch, timeout: 3)
        snap(app, "Menu › search after Done, \(kind) (\(mode))")
        // The week strip keeps the week you're on (it once ran back to weeks from 2025).
        // Expanded, this week's pill; collapsed, the one-line "This Week · Nov 15–21".
        let thisWeek = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'This Week'")).firstMatch
        if !(thisWeek.exists && app.frame.intersects(thisWeek.frame) && !thisWeek.frame.isEmpty) {
            problems.append("Menu › search: the week strip lost this week")
        }
        let cards = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", recipe))
        var card: XCUIElement?
        for attempt in 0..<12 where card == nil {
            card = cards.allElementsBoundByIndex.first { $0.isHittable }
            if card == nil {
                // The result can sit below the fold under the bars: bring it up once.
                if attempt == 5, cards.firstMatch.exists { reveal(cards.firstMatch, in: app, maxSwipes: 6) }
                sleep(1)
            }
        }
        guard let card else {
            snap(app, "Recipe page › \(kind): search result missing (\(mode))", unique: false)
            problems.append("Recipe page › \(kind): \(recipe) isn’t in All Meals")
            return
        }
        card.tap()
        XCTAssertTrue(app.buttons["Start Cooking"].firstMatch.waitForExistence(timeout: 15), "\(kind) didn’t open")
        waitForPushToSettle(app)
        shot(app, "Recipe page › \(kind)")
        // As it opens, the lines under the name (the stats, the cuisine) rest clear of the bottom
        // bar's fade (Hark's build 123 review, round 12, item 2: Middle Eastern under it on an SE).
        problems += FadeQAChecks.checkMetaLine(in: app, screen: "Recipe page › \(kind) (\(mode))")
        // No line of text rests half in the bottom bar's fade: it reads whole above it or lies
        // under the bar (Hark's build 123 review, round 12: "Cooking Steps" half faded on an iPad,
        // the description's lines on a large iPhone).
        problems += checkRecipeTextLines(app, screen: "Recipe page › \(kind) (\(mode))")
        // Each tab, picked by its accessibility identifier and checked selected (build 121: a
        // tap by label landed on Customize, Description or a rating tag), then scrolled so its
        // content is on screen. A copy of a screen already kept fails in `keep`.
        for (tab, id) in [("Ingredients", "recipeTab.ingredients"), ("Nutrition", "recipeTab.nutrition")] {
            let byID = app.descendants(matching: .any)[id].firstMatch
            let picker = byID.exists ? byID : app.buttons[tab].firstMatch
            guard picker.exists else { continue }
            reveal(picker, in: app)
            picker.tap()
            sleep(1)
            if !(picker.isSelected || (picker.value as? String)?.contains("elected") == true) {
                picker.tap()
                sleep(1)
            }
            XCTAssertTrue(
                picker.isSelected || (picker.value as? String)?.contains("elected") == true,
                "Recipe page › \(kind): the \(tab) tab isn’t selected")
            if tab == "Nutrition" {
                // Where the app puts it when it's picked, the way a person sees it: a tab too
                // short to pin the picker starts at the page's top, and pinning it by
                // hand showed the room under it as a 220 pt blank band above Start Cooking on the
                // Duo (Hark's build 136 review, item 8).
                sleep(1)
                let start = app.descendants(matching: .any)["qa.recipeTabStart"].firstMatch
                print("QA-NOTE: \(kind) Nutrition start: \(start.exists ? start.label : "not reported")")
                // The page's column: the whole picker, every tab of it. The Nutrition tab's own
                // frame, a third of the column on an iPad, left out Add Nutrition and the steps.
                let tabs = app.descendants(matching: .any).matching(
                    NSPredicate(format: "identifier BEGINSWITH 'recipeTab.'")
                ).allElementsBoundByIndex.map(\.frame).filter { !$0.isEmpty }
                let column = tabs.reduce(picker.frame) { $0.union($1) }
                problems += checkBlankAboveBar(app, column: column, screen: "Recipe page › \(kind) › \(tab) (\(mode))")
            } else {
                pinPicker(picker, in: app)
            }
            if tab == "Ingredients" {
                // The tab where the app puts it when it's picked with the picker pinned, the way
                // a person sees it: a drag that pinned the picker could carry the list on past
                // its start (an iPad in landscape rested on Turmeric, Allergens and Serves gone),
                // and where the rows fall against the bottom bar turns on that (Hark's build 123
                // review, round 10, item 1).
                // A shorter tab can let the page come loose from the pin (an iPad in portrait):
                // then it's pinned again.
                let other = app.descendants(matching: .any)["recipeTab.description"].firstMatch
                if other.exists, other.isHittable {
                    let pinned = picker.frame.minY
                    other.tap()
                    sleep(1)
                    picker.tap()
                    sleep(2)
                    if abs(picker.frame.minY - pinned) > 2 { pinPicker(picker, in: app) }
                }
                bringFirstRowUnderPicker(picker, in: app)
            }
            shot(app, "Recipe page › \(kind) › \(tab)")
            // Which rows' thumbnails the tab's top shot shows whole, for the middle shot below.
            let topPlace = tab == "Ingredients" ? MenuQAChecks.ingredientPlace(app) : nil
            let topShot = tab == "Ingredients" ? capture(app) : nil
            // The tab's first rows start whole under the pinned picker, with nothing resting
            // half under it or the bar above it (Hark's review, build 121 round 2).
            problems += FadeQAChecks.checkRest(app, screen: "Recipe page › \(kind) › \(tab)", edges: .top)
            problems += checkRecipeTextLines(app, screen: "Recipe page › \(kind) › \(tab) (\(mode))")
            if tab == "Ingredients" {
                // Ingredients without a photo show their lettered tile, down to the list's end.
                let screen = "Recipe page › \(kind) › Ingredients"
                // At rest, the next row's name shows whole above the bottom bar's fade, so the list
                // doesn't look finished; every recipe's rows are the same height and say how many
                // there are (Hark's build 123 review, round 11, medium 1).
                problems += checkNextIngredient(app, screen: "\(screen) (\(mode))", image: capture(app).image)
                problems += checkIngredientRows(app, screen: "\(screen) (\(mode))", apiCount: apiNames?.count)
                problems += MenuQAChecks.checkIngredientFallbacks(app, screen: screen)
                problems += MenuQAChecks.checkIngredientPhotos(app, screen: screen)
                app.swipeUp()
                sleep(1)
                problems += MenuQAChecks.checkIngredientFallbacks(app, screen: screen)
                problems += MenuQAChecks.checkIngredientPhotos(app, screen: screen)
                // The list's end, Pine Nuts and all (Hark's build 121 review, round 4, item 3),
                // for the imported recipe too (Hark's build 123 review, round 2, item 9).
                do {
                    // Back to the top shot's place, then down a quarter of the screen at a time to
                    // the end, so the middle shot can show every row the top and end shots leave
                    // out (Hark's qa/124 review, item 5: on the Duo no shot had Pine Nuts, Olive
                    // Oil or Garlic).
                    // Up from the top to the picker first: on a phone the imported recipe's picker
                    // starts under the bottom bar, where a drag doesn't move the page.
                    scrollToTop(app)
                    sleep(1)
                    reveal(picker, in: app)
                    pinPicker(picker, in: app)
                    bringFirstRowUnderPicker(picker, in: app)
                    print("QA-NOTE: \(screen): the picker at \(Int(picker.frame.minY)) before the drags down")
                    var places: [(place: MenuQAChecks.ListPlace, shot: QAShot)] = [
                        (MenuQAChecks.ingredientPlace(app), capture(app))
                    ]
                    // A stop of its own, checked like the others (it can be a middle shot).
                    problems += checkNextIngredient(
                        app, screen: "\(screen) › first row under the picker (\(mode))", image: places[0].shot.image)
                    for _ in 0..<20 {
                        MenuQAChecks.dragList(app, by: app.frame.height * 0.25)
                        sleep(1)
                        let place = MenuQAChecks.ingredientPlace(app)
                        print("QA-NOTE: \(screen): the picker at \(Int(picker.frame.minY)) after a drag")
                        if place.minY.isEmpty { break }
                        if let moved = MenuQAChecks.moved(from: places[places.count - 1].place, to: place), moved < 4 {
                            break
                        }
                        let stop = capture(app)
                        // Every stop, not only where the tab opens (Hark's build 123 review, round 11).
                        problems += checkNextIngredient(
                            app, screen: "\(screen) › stop \(places.count) (\(mode))", image: stop.image)
                        problems += checkRecipeTextLines(app, screen: "\(screen) › stop \(places.count) (\(mode))")
                        places.append((place, stop))
                    }
                    FadeQAChecks.scrollToEnd(app) { capture(app, settle: false) }
                    problems += checkNextIngredient(app, screen: "\(screen) › end (\(mode))")
                    problems += checkRecipeTextLines(app, screen: "\(screen) › end (\(mode))")
                    // The end ends just above the bar: no more than the fade's room and a margin
                    // under the last line, and a row's room at most (Hark's build 123 review,
                    // round 12, item 3: 230 px blank under Cooking Steps on an SE).
                    problems += checkEndRoom(app, screen: "\(screen) › end (\(mode))")
                    problems += FadeQAChecks.checkRest(app, screen: "\(screen) › end", edges: .bottom)
                    problems += MenuQAChecks.checkIngredientPhotos(app, screen: "\(screen) › end")
                    let endPlace = MenuQAChecks.ingredientPlace(app)
                    let end = capture(app)
                    keep(end, "Recipe page › \(kind) › Ingredients › end (\(mode))")
                    // The places between the top and the end, none the same screen as either.
                    // The first row resting under the picker counts too, where it isn't the tab's
                    // own shot: with the list spaced to suit the bar, the third row can be the cut
                    // one in the tab's shot and gone under the picker after the first drag (an SE).
                    var between = places.filter { place in
                        !place.shot.isSameScreen(as: end) && !(topShot?.isSameScreen(as: place.shot) ?? false)
                    }
                    // A list one drag from its end has no place between: back to the top and
                    // half the way down, so every config has its middle shot.
                    if between.isEmpty, let travel = MenuQAChecks.moved(from: places[0].place, to: endPlace),
                        travel > 24
                    {
                        scrollToTop(app)
                        sleep(1)
                        reveal(picker, in: app)
                        pinPicker(picker, in: app)
                        bringFirstRowUnderPicker(picker, in: app)
                        MenuQAChecks.dragList(app, by: travel / 2)
                        sleep(1)
                        let half = capture(app)
                        problems += checkNextIngredient(
                            app, screen: "\(screen) › halfway (\(mode))", image: half.image)
                        if !half.isSameScreen(as: end) && !half.isSameScreen(as: places[0].shot) {
                            between = [(MenuQAChecks.ingredientPlace(app), half)]
                        }
                        FadeQAChecks.scrollToEnd(app) { capture(app, settle: false) }
                    }
                    let picks = MenuQAChecks.middlePicks(
                        top: topPlace?.shown ?? places[0].place.shown, end: endPlace.shown,
                        onTheWay: between.map(\.place.shown),
                        expected: apiNames
                            ?? Array(
                                places.reduce(endPlace.shown.union(topPlace?.shown ?? [])) { $0.union($1.place.shown) }
                            ).sorted())
                    let indexes = picks.indexes.isEmpty ? (between.isEmpty ? [] : [between.count / 2]) : picks.indexes
                    for (n, index) in indexes.enumerated() {
                        let name = n == 0 ? "middle" : "middle \(n + 1)"
                        keep(between[index].shot, "Recipe page › \(kind) › Ingredients › \(name) (\(mode))")
                    }
                    if indexes.isEmpty {
                        // The whole list shows already (the upright iPad): its middle is its end,
                        // an allowed look-alike, so every config has the same set.
                        keep(end, "Recipe page › \(kind) › Ingredients › middle (\(mode))")
                    }
                    let pick = picks
                    if !pick.missing.isEmpty {
                        problems.append(
                            "\(screen): no shot shows the thumbnail of \(pick.missing.joined(separator: ", ")) whole")
                    }
                }
            }
            scrollToTop(app)
        }
        let more = app.buttons["More"].firstMatch
        if more.exists {
            more.tap()
            // The menu is open: one of its items is on screen.
            let item = app.buttons.matching(
                NSPredicate(format: "label IN %@", ["Delete Recipe", "Edit Recipe", "Share", "Report a Problem"])
            ).firstMatch
            if !item.waitForExistence(timeout: 4) {
                problems.append("Recipe page › \(kind): the More menu didn’t open")
            }
            waitStill(app)
            let opened = capture(app)
            keep(opened, "Recipe page › \(kind) › More menu (\(mode))")
            // Add Nutrition under the fade on the Duo (Hark's build 123 review, round 12).
            problems += checkRecipeTextLines(app, screen: "Recipe page › \(kind) › More menu (\(mode))")
            checkToolbar(app, "Recipe page › \(kind) › More menu")
            dismissMenu(app)
            // The page as it opened, scrolled to its end: what sat under the bottom bar's fade
            // (Add Nutrition above Start Cooking on the Duo) rests whole above it, in a shot
            // of its own (Hark's review, build 121 round 2).
            if kind == "typed by hand" {
                FadeQAChecks.scrollToEnd(app) { capture(app, settle: false) }
                problems += FadeQAChecks.checkRest(
                    app, screen: "Recipe page › \(kind) › More menu › end", edges: .bottom)
                problems += checkRecipeTextLines(app, screen: "Recipe page › \(kind) › More menu › end (\(mode))")
                keepEndIfNew(capture(app), "Recipe page › \(kind) › More menu › end (\(mode))", before: opened)
            }
        }
        // The page as it opens (its first tab), so the scrolled shot isn't the Nutrition tab
        // again: on a short page both scroll to the same bottom (build 122).
        let firstTab = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier IN %@", ["recipeTab.description", "recipeTab.customize"]))
            .firstMatch
        if firstTab.exists {
            reveal(firstTab, in: app)
            // Checked selected, as the tabs above: a tap that missed left the Nutrition tab
            // up, and its scrolled shot was the Nutrition shot again (build 122, large-dark).
            for _ in 0..<3 where !Self.isSelected(firstTab) {
                firstTab.tap()
                sleep(1)
            }
            if !Self.isSelected(firstTab) {
                problems.append("Recipe page › \(kind): its first tab isn’t selected")
            }
        }
        scrollToTop(app)
        let top = capture(app)
        scrollContent(app)
        var scrolled = capture(app)
        if scrolled.isSameScreen(as: top) {
            scrollContent(app)
            scrolled = capture(app)
        }
        // A page that fits on the screen (a short recipe on an iPad) has nothing to scroll: no
        // shot, rather than a copy of the top (Hark's review, build 122 item 13c).
        if keepIfScrolled(scrolled, "Recipe page › \(kind) › scrolled (\(mode))", before: top) {
            checkToolbar(app, "Recipe page › \(kind) › scrolled")
            problems += checkRecipeTextLines(app, screen: "Recipe page › \(kind) › scrolled (\(mode))")
            // At the end of the page the last rows rest whole, clear of the bottom bar's
            // fade (Hark's review, build 121 round 2: Add Nutrition under it on the Duo).
            FadeQAChecks.scrollToEnd(app) { capture(app, settle: false) }
            problems += FadeQAChecks.checkRest(
                app, screen: "Recipe page › \(kind), scrolled to the end", edges: .bottom)
            problems += checkRecipeTextLines(app, screen: "Recipe page › \(kind), scrolled to the end (\(mode))")
        }
        // Start Cooking stays on screen everywhere since build 119 (StartCookingQATests); back
        // to the top in case it ever scrolls away again.
        let startCooking = app.buttons["Start Cooking"].firstMatch
        for _ in 0..<3 where !startCooking.exists { pullDown(app) }
        startCooking.tap()
        // The walkthrough shows the first time cooking opens: a screen of its own, then Skip,
        // so the cooking shot is this recipe's cooking screen (Hark's review, build 122 13b).
        // Kept once, from the imported recipe's test: it runs first on a simulator, and on the
        // phones the typed recipe's test can see the walkthrough again on a fresh simulator,
        // which made a second, identical shot.
        if app.staticTexts["Welcome to Cooking with DinnerOS"].waitForExistence(timeout: 4) {
            waitStill(app)
            if kind == "imported" { shot(app, "Cooking › Welcome") }
            app.buttons["Skip"].firstMatch.tap()
            _ = waitGone(app.staticTexts["Welcome to Cooking with DinnerOS"], timeout: 5)
        }
        if openedCooking(recipe, in: app) {
            waitStill(app)
            shot(app, "Cooking › \(kind)")
            checkStepsShowAtRest(app, "Cooking › \(kind)")
            // The end of the ingredient list, so every ingredient can be seen in some shot
            // (Hark's build 123 review, item 10), with every row on the way drawn where it rests,
            // and its middle in every config, where the top and end can leave rows between them
            // (Basil Pesto on the Duo, Hark's build 121 round 2 review, item 6; the imported
            // recipe's too since Hark's build 123 review, round 2, item 9).
            let top = capture(app)
            let pad = UIDevice.current.userInterfaceIdiom == .pad
            problems += CookingQAChecks.checkEveryIngredient(
                app, expected: apiNames ?? [],
                screen: "Cooking › \(kind)", column: pad ? 0.2 : 0.5,
                middle: { shot, n in
                    let name = n == 0 ? "middle of ingredients" : "middle of ingredients \(n + 1)"
                    self.keep(shot, "Cooking › \(kind) › \(name) (\(self.mode))")
                },
                fadedHeading: {
                    self.keep($0, "Cooking › \(kind): a heading faded out (\(self.mode))", unique: false)
                }
            ) { capture(app, settle: false) }
            keepIfScrolled(capture(app), "Cooking › \(kind) › end of ingredients (\(mode))", before: top)
        } else {
            snap(app, "Cooking › \(kind): not the cooking screen (\(mode))", unique: false)
            problems.append("Cooking › \(kind): Start Cooking didn’t open \(recipe)’s cooking screen")
        }
        if app.buttons["Done"].firstMatch.waitForExistence(timeout: 3) { app.buttons["Done"].firstMatch.tap() }
        sleep(1)
        back(app)

        // Back from a recipe found by search, the search keyboard comes back over the tab bar.
        // Done above it must put it away. After the imported recipe, as when both were one test.
        if kind == "imported", app.keyboards.firstMatch.exists {
            waitForKeyboardToSettle(app)
            snap(app, "Menu › search keyboard (\(mode))")
            let done = app.buttons["MenuSearchDone"].firstMatch
            if done.waitForExistence(timeout: 3) { done.tap() }
            if !waitGone(app.keyboards.firstMatch) {
                problems.append("Menu › search: no way to put the keyboard away")
            }
        }
    }

    // MARK: The main test household

    /// The Menu's notifications, ⋯ menu and setup, Shop, Pantry and Household's sheets. The
    /// recipe pages and cooking screens are the two tests above.
    @MainActor
    func testDeeperScreens() throws {
        var app = launchSignedIn()
        app.buttons["Menu"].firstMatch.tap()
        sleep(1)
        menuByDay(app)
        let bell = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'notification'")).firstMatch
        if bell.exists {
            bell.tap()
            sleep(1)
            shot(app, "Menu › Notifications")
            back(app)
        }
        app.buttons["Week Menu"].tap()
        if !app.buttons["Past Weeks"].waitForExistence(timeout: 4) {
            problems.append("Menu: the ⋯ menu didn’t open")
        }
        waitStill(app)
        // The whole menu fits, Companions last, above the tab bar; Autopilot's rows open in its
        // place (Hark's build 123 review, round 9: a small iPhone hid Past Weeks and Companions).
        problems += menuFitProblems(in: app, menu: "Menu › ⋯ menu (\(mode))")
        shot(app, "Menu › ⋯ menu")
        let autopilotRow = app.buttons.matching(identifier: MenuFitQAChecks.submenuRowID).matching(
            NSPredicate(format: "label == 'Autopilot'")
        ).firstMatch
        if autopilotRow.exists {
            autopilotRow.tap()
            if !app.buttons["Run Setup Again"].waitForExistence(timeout: 4) {
                problems.append("Menu: the ⋯ menu’s Autopilot row didn’t open Autopilot’s choices")
            }
            waitStill(app)
            problems += menuFitProblems(in: app, menu: "Menu › ⋯ menu › Autopilot (\(mode))")
            shot(app, "Menu › ⋯ menu › Autopilot")
        } else {
            problems.append("Menu: the ⋯ menu has no Autopilot row")
        }
        if app.buttons["Run Setup Again"].exists {
            // The sheet is up only once its way out shows: a tap the menu swallowed left the menu
            // on screen, and the shot was the ⋯ menu again (build 122, ipadL-dark).
            let later = app.buttons["Set Up Later"].firstMatch
            app.buttons["Run Setup Again"].tap()
            if !later.waitForExistence(timeout: 6), app.buttons["Run Setup Again"].exists {
                app.buttons["Run Setup Again"].tap()
            }
            if later.waitForExistence(timeout: 6) {
                waitStill(app)
                shot(app, "Autopilot setup")
                problems += Self.checkProgressBarClear(app, "Autopilot setup")
            } else {
                snap(app, "Autopilot setup: didn’t open (\(mode))", unique: false)
                problems.append("Menu: Run Setup Again didn’t open Autopilot setup")
            }
            back(app)
        } else {
            pullDown(app)
        }

        // Shop: choosing products in Walmart, given time to load.
        app.buttons["Shop"].firstMatch.tap()
        sleep(1)
        problems += ShopQAChecks.checkChooseProductBesideName(app, screen: "Shop")
        let choose = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Choose' AND label CONTAINS 'Walmart'")).firstMatch
        // The Shop can still be loading its list; a missing button fails the run instead of
        // quietly dropping the shot (build 122: iPad landscape light published without it).
        if choose.waitForExistence(timeout: 15) {
            choose.tap()
            problems += waitForWalmartPage(app)
            shot(app, "Shop › Choose in Walmart (after 10 s)")
            back(app)
        } else {
            snap(app, "Shop: no Choose in Walmart button (\(mode))", unique: false)
            problems.append("Shop: no Choose in Walmart button")
        }

        pantryAddAnItem(app)

        // Household: inviting someone.
        app.buttons["Household"].firstMatch.tap()
        sleep(1)
        let members = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Members'"))
            .firstMatch
        guard members.waitForExistence(timeout: 5) else {
            problems.append("Household: no Members row")
            XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
            return
        }
        members.tap()
        let invite = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Add Someone'")).firstMatch
        if invite.waitForExistence(timeout: 5) {
            invite.tap()
            sleep(1)
            shot(app, "Household › Members › Add Someone")
            back(app)
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    /// The Menu switched to By Day, kept only when it isn't the Menu again (Hark's review, build
    /// 122 item 13d), then switched back.
    @MainActor
    private func menuByDay(_ app: XCUIApplication) {
        let segment = app.segmentedControls.buttons["By Day"].firstMatch
        let byDay = segment.waitForExistence(timeout: 5) ? segment : app.buttons["By Day"].firstMatch
        guard byDay.exists else {
            problems.append("Menu: no By Day switch")
            return
        }
        let menu = capture(app)
        byDay.tap()
        sleep(2)
        let shown = capture(app)
        if shown.isSameScreen(as: menu) {
            snap(app, "Menu › By Day: still the Menu (\(mode))", unique: false)
            problems.append("Menu › By Day: switching to By Day left the Menu on screen")
        } else {
            keep(shown, "Menu › By Day (\(mode))")
            checkToolbar(app, "Menu › By Day")
            problems += madeCheckProblems(app, shown: shown)
            // The whole week from its first day, nothing under the strip (build 121 review round
            // 2, Hark's item 9). After the shot: it scrolls.
            problems += MenuQAChecks.checkByDayWholeWeek(app, screen: "Menu › By Day (\(mode))")
            // The week's last day, Saturday, at the list's end (Hark's build 121 review, round 4).
            FadeQAChecks.scrollToEnd(app) { capture(app, settle: false) }
            let saturday = app.descendants(matching: .any)["byDay.day.sat"]
            if !saturday.exists || saturday.frame.isEmpty {
                problems.append("Menu › By Day: Saturday isn’t on screen at the end of the week")
            }
            keep(capture(app), "Menu › By Day › Saturday (\(mode))")
            for _ in 0..<6 { app.swipeDown() }
        }
        let back = app.segmentedControls.buttons["Menu"].firstMatch
        if back.exists { back.tap() }
        sleep(1)
    }

    /// Pantry › Add Item as it opens, with the keyboard up on the Name field (Hark's review, build
    /// 121 item 3: the keyboard mustn't cover it; build 122 round 4: Name comes first). The + button is "Add Item"; "Add an Item" is
    /// the empty pantry's button (build 122 looked only for that, and the shot went missing).
    @MainActor
    private func pantryAddAnItem(_ app: XCUIApplication) {
        app.buttons["Pantry"].firstMatch.tap()
        let add = app.buttons["Add Item"].firstMatch
        let addEmpty = app.buttons["Add an Item"].firstMatch
        _ = add.waitForExistence(timeout: 8)
        let button = add.exists ? add : addEmpty
        guard button.exists else {
            snap(app, "Pantry: no Add Item button (\(mode))", unique: false)
            problems.append("Pantry: no Add Item button")
            return
        }
        button.tap()
        // The sheet opens on the name, with the keyboard up (Hark's review, build 122 round 4).
        let name = app.textFields["pantry.name"].firstMatch
        guard name.waitForExistence(timeout: 5) else {
            problems.append("Pantry › Add an Item: no Name field")
            back(app)
            return
        }
        let keyboard = app.keyboards.firstMatch
        let focused = { (name.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        guard keyboard.waitForExistence(timeout: 5), focused() else {
            snap(app, "Pantry › Add an Item: Name not focused (\(mode))", unique: false)
            problems.append("Pantry › Add an Item: the sheet didn’t open with the keyboard up on Name")
            back(app)
            return
        }
        waitStill(app)
        if name.frame.maxY > keyboard.frame.minY {
            problems.append("Pantry › Add an Item: the keyboard covers the Name field")
        }
        problems += pantryNextFieldProblems(app, name: name, keyboard: keyboard)
        shot(app, "Pantry › Add an Item")
        back(app)
    }

    /// The next field, Amount, and the help line under it show whole above the keyboard, its
    /// Done and the fade over Done's strip while the name is typed, and Done sits on no field
    /// (Hark's build 123 review: Done sat over Amount on a small iPhone; round 10, item 5: then
    /// over the help line).
    @MainActor
    private func pantryNextFieldProblems(_ app: XCUIApplication, name: XCUIElement, keyboard: XCUIElement)
        -> [String]
    {
        let screen = "Pantry › Add an Item (\(mode))"
        let amount = app.textFields["pantry.amount"].firstMatch
        guard amount.exists, !amount.frame.isEmpty else { return ["\(screen): no Amount field"] }
        let help = app.staticTexts["pantry.amountHelp"].firstMatch
        guard help.exists, !help.frame.isEmpty else { return ["\(screen): no help line under Amount"] }
        var problems: [String] = []
        var bottom = keyboard.frame.minY
        // The keyboard's Done, below the fields (not a Done in the sheet's own bar).
        let done = app.buttons.matching(NSPredicate(format: "label == 'Done'")).allElementsBoundByIndex
            .first { $0.exists && !$0.frame.isEmpty && $0.frame.minY > name.frame.maxY }
        if let done {
            bottom = min(bottom, done.frame.minY)
            for (field, title) in [(name, "Name field"), (amount, "Amount field"), (help, "help under Amount")]
            where done.frame.intersects(field.frame) {
                problems.append("\(screen): the keyboard’s Done covers the \(title)")
            }
        }
        // Done sits on a strip with a fade above it (the app reports it): what rests in that
        // fade is washed out. Without the report, the fade's height above Done.
        // Only the one ending at Done's strip: the screen under the sheet reports its own.
        let fades = (FadeQAChecks.covers(app) ?? []).filter {
            $0.isFade && $0.frame.minY > name.frame.maxY && abs($0.frame.maxY - bottom) < 24
        }
        let fadeTop = fades.map(\.frame.minY).min() ?? bottom - 32
        print(
            "QA-INFO: \(screen): Amount \(amount.frame), help \(help.frame), Done \(done?.frame ?? .null), "
                + "keyboard \(keyboard.frame), fade from \(fadeTop)")
        for (frame, title) in [(amount.frame, "the Amount field"), (help.frame, "the help under Amount")]
        where frame.maxY > min(bottom, fadeTop) + FadeQAChecks.slack {
            problems.append("\(screen): \(title) is under the keyboard, its Done or the fade over Done")
        }
        return problems
    }

    /// By Day's "✓ Made" has its check right by the word (Hark's build 123 review: a wide gap).
    /// Measured from the shot: the row reads as one element, with no frame for the check.
    @MainActor
    private func madeCheckProblems(_ app: XCUIApplication, shown: QAShot) -> [String] {
        let screen = "Menu › By Day (\(mode))"
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH ', Made'")).firstMatch
        var shown = shown
        // A meal planned without a day sits above the days and can push the made one under the
        // tab bar (build 131 run): bring it up into view and measure a fresh shot.
        let clear = app.frame.maxY - app.frame.height * 0.2
        for _ in 0..<3 where row.exists && !row.frame.isEmpty && row.frame.maxY > clear {
            app.swipeUp(velocity: .slow)
            sleep(1)
            shown = capture(app)
        }
        guard row.exists, !row.frame.isEmpty, row.frame.maxY <= clear, let image = shown.image else {
            print("QA-INFO: \(screen): no meal marked Made in view, so the Made check wasn’t measured")
            return []
        }
        let gap = RowLayoutQAChecks.iconWordGap(image, in: row.frame)
        print("QA-INFO: \(screen): the Made check sits \(gap.map { "\(Int($0)) pt" } ?? "?") from its word")
        return RowLayoutQAChecks.madeGapProblems(gap, screen: screen)
    }

    // MARK: Helpers

    /// The step's progress bar sits clear of the screen's or sheet's top edge, with room above
    /// it: it touched the top of the Duo's cover screen, and a large iPhone's sheet cut its ends
    /// off with its rounded corners (Hark's review, build 121 round 2).
    @MainActor
    private static func checkProgressBarClear(_ app: XCUIApplication, _ name: String) -> [String] {
        let bar = app.progressIndicators.firstMatch
        guard bar.exists, !bar.frame.isEmpty else { return ["\(name): no progress bar"] }
        // The sheet's own navigation bar starts at the sheet's top edge.
        let navigation = app.navigationBars.allElementsBoundByIndex.filter {
            $0.exists && $0.frame.minY <= bar.frame.minY
        }
        let top = max(navigation.map(\.frame.minY).max() ?? app.frame.minY, app.frame.minY)
        print("QA-FADES: \(name): progress bar at \(FadeQAChecks.describe(bar.frame)), top \(top)")
        let room = bar.frame.minY - top
        return room >= 12 ? [] : ["\(name): the progress bar is \(Int(room)) points from the top, want 12+"]
    }

    /// A segment or tab that says it's the selected one.
    @MainActor
    private static func isSelected(_ element: XCUIElement) -> Bool {
        element.isSelected || (element.value as? String)?.contains("elected") == true
    }

    /// The cooking screen as it opens on an iPad (the steps beside the ingredients): the Steps
    /// heading and Step 1 are on screen, below the bar, and drawn whole, not faded out. Hark's
    /// review, build 122 round 5: the steps started at Step 2 under a blank band, and the photo
    /// and Serves line were half faded. A phone shows the steps on a tab of their own.
    @MainActor
    private func checkStepsShowAtRest(_ app: XCUIApplication, _ name: String) {
        guard !app.segmentedControls.buttons["Steps"].firstMatch.exists else { return }
        let screen = app.frame
        // The ingredients pane is the left 38% or 320 points; the steps are to its right.
        let stepsLeft = max(320, screen.width * 0.38)
        let barBottom = max(
            app.buttons["Done"].firstMatch.frame.maxY,
            app.buttons["How the Cooking Screen Works"].firstMatch.frame.maxY)
        guard let image = capture(app).image else {
            problems.append("\(name): no screenshot to check the steps in")
            return
        }
        func inStepsPane(_ predicate: NSPredicate) -> XCUIElement? {
            let matches = app.descendants(matching: .any).matching(predicate).allElementsBoundByIndex
            return matches.first { $0.exists && $0.frame.minX >= stepsLeft - 1 }
        }
        let checks: [(what: String, element: XCUIElement?, contrast: Int)] = [
            ("the Steps heading", inStepsPane(NSPredicate(format: "label == 'Steps'")), 90),
            ("Step 1", inStepsPane(NSPredicate(format: "label == 'Step 1' OR label BEGINSWITH 'Step 1,'")), 150),
        ]
        for check in checks {
            guard let element = check.element else {
                problems.append("\(name): \(check.what) isn’t on the screen")
                continue
            }
            let frame = element.frame
            guard element.isHittable, screen.contains(frame), frame.minY >= barBottom else {
                problems.append("\(name): \(check.what) is off the screen or under the bar, at \(frame)")
                continue
            }
            let range = QAShotCompare.brightnessRange(image, in: frame)
            if range < check.contrast {
                problems.append(
                    "\(name): \(check.what) is faded out (brightness range \(range), want \(check.contrast)+)")
            }
        }
    }

    /// The starter recipe the screenshots open: `preferredStarter` where it's on the screen,
    /// else the first by name of the cards that are, so light and dark open the same one.
    @MainActor
    private func starterCard(_ app: XCUIApplication) -> XCUIElement {
        let cards = app.buttons.matching(identifier: "DiscoverCard").allElementsBoundByIndex.filter {
            $0.exists && $0.isHittable
        }
        if let preferred = cards.first(where: { $0.label.hasPrefix(Self.preferredStarter) }) { return preferred }
        return cards.min { $0.label < $1.label } ?? app.buttons["DiscoverCard"].firstMatch
    }

    /// A starter with a long ingredient list, so its page has a top, a middle and an end.
    static let preferredStarter = "Orange & Cashew Chicken Stir-Fry"

    /// The starter recipe's page: the Ingredients heading counts the rows, every row of the list
    /// shows whole and clear of the bar in some shot, and the last step rests clear of it at the
    /// end (Hark's review, build 123 round 2: one or two ingredients showed, the rest under the
    /// bar, with nothing to say the list went on).
    @MainActor
    private func starterIngredients(_ app: XCUIApplication) {
        let screen = "Recipe page › starter (Shared Recipes)"
        let heading = app.descendants(matching: .any)["catalogRecipe.ingredients"].firstMatch
        let rows = app.descendants(matching: .any).matching(identifier: "catalogRecipe.ingredient")
        guard heading.exists, rows.count > 0 else {
            problems.append("\(screen): no ingredient list")
            return
        }
        let count = rows.count
        let counted = count == 1 ? "1 item" : "\(count) items"
        if !heading.label.contains(counted) {
            problems.append("\(screen): the Ingredients heading says “\(heading.label)”, want “\(counted)”")
        }
        // Every row has its ingredient's photo tile, as on a recipe in the library (Hark's build
        // 124 review: a starter's rows had none).
        let thumbs = app.descendants(matching: .any).matching(identifier: QAMarkers.ingredientThumb).count
        if thumbs < count {
            problems.append("\(screen): \(thumbs) ingredient photos for \(count) rows")
        }
        // The heading up under the top bars, then (where the list doesn't fit there) the list's
        // last row resting just above the bottom bar. Light and dark took different shots when the
        // end shot hung on whether the first showed every row whole in its pixels (Hark's build
        // 123 review, round 9, item 10), so the end turns on the layout alone. A list too long
        // for the two gets a middle shot for each row they leave out.
        var shownWhole = Set<Int>()
        func look(_ name: String) {
            waitForListStill(app, probeID: "catalogRecipe.ingredients")
            let shot = capture(app)
            let note = app.descendants(matching: .any)["qa.starterSpacing"].firstMatch
            print("QA-NOTE: starter spacing\(name): \(note.exists ? note.label : "not reported")")
            let marked = Self.labeledFrames(
                [QAMarkers.catalogIngredientName, QAMarkers.ingredientAmount, QAMarkers.ingredientThumb], in: app)
            for index in 0..<count {
                let row = rows.element(boundBy: index)
                guard row.exists else { continue }
                if FadeQAChecks.checkClear(
                    frame: Self.drawnRowFrame(row.frame, label: row.label, parts: marked), what: "row \(index + 1)",
                    in: app, screen: screen, image: shot.image
                ).isEmpty {
                    shownWhole.insert(index)
                }
            }
            problems += FadeQAChecks.checkRest(app, screen: "\(screen) › Ingredients", edges: .top)
            problems += checkRecipeTextLines(app, screen: "\(screen) › Ingredients\(name) (\(mode))")
            // Nothing rests half under the top bar: the Ingredients heading sat half under an
            // iPad's title in landscape (Hark's build 123 review, round 12, item 8).
            problems += checkUnderTopBar(
                [heading] + (0..<count).map { rows.element(boundBy: $0) }, in: app,
                screen: "\(screen) › Ingredients\(name) (\(mode))")
            // Wherever the page stops, the next ingredient's name shows above Add to Library's
            // fade (Hark's build 123 review, round 11).
            let next = checkNextStarterIngredient(
                app, screen: "\(screen) › Ingredients\(name) (\(mode))", image: shot.image)
            // Known on the Duo only: the page rests with the Ingredients heading under the top bar
            // and doesn't move to the next clean stop about 62 pt away, so the top shot has a
            // 46 pt blank band above Add to Library (build 125). Only that check, only there, and
            // the rest of the test still runs.
            let isDuo = (ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "")
                .localizedCaseInsensitiveContains("duo")
            let known = isDuo && name.isEmpty ? next.filter { $0.contains("a blank band") } : []
            problems += next.filter { !known.contains($0) }
            expectKnownDuoStarterBand(known)
            keep(shot, "\(screen) › Ingredients\(name) (\(mode))")
        }
        bringNearTop(heading, in: app)
        let last = rows.element(boundBy: count - 1)
        // Whether the whole list fits between the bars under its heading: from the layout (the
        // heading's top to the last row's bottom), not from where the drag left the page, so light
        // and dark decide alike. Where it fits, the end would be the top shot again, and the
        // end's drag pulled the page back down, scrolled less than the top shot (Hark's build 123
        // review, round 10, item 7): there's one shot (qa-screenshots.py SHOWN_IN).
        let (barTop, barBottom) = barEdges(app)
        let span = last.frame.maxY - heading.frame.minY
        let room = (barBottom - 8) - (barTop + 8)
        print(
            "QA-INFO: \(screen): the list runs \(Int(span)) pt, with \(Int(room)) pt between the bars; "
                + "its heading at \(Int(heading.frame.minY)), the top bars end at \(Int(barTop))")
        look("")
        if span <= room {
            print("QA-SKIP: “\(screen) › Ingredients › end” left out: the whole list fits under its heading")
        } else {
            let topShotEnd = last.frame.maxY
            bringNearTop(last, in: app, atBottom: true)
            // The end shot is never scrolled less than the top shot, and its last row is whole.
            if last.frame.maxY > topShotEnd + 2 {
                problems.append(
                    "\(screen): the Ingredients end is scrolled less than the top shot (the last row at "
                        + "\(Int(last.frame.maxY)) pt, \(Int(topShotEnd)) pt in the top shot)")
            }
            look(" › end")
            if !shownWhole.contains(count - 1) {
                problems.append("\(screen): the Ingredients end doesn’t show the last row whole")
            }
        }
        for page in 0..<3 {
            guard let missing = (0..<count).first(where: { !shownWhole.contains($0) }) else { break }
            let before = shownWhole.count
            bringNearTop(rows.element(boundBy: missing), in: app)
            look(" › middle\(page == 0 ? "" : " \(page + 1)")")
            guard shownWhole.count > before else { break }
        }
        let hidden = (0..<count).filter { !shownWhole.contains($0) }.map { rows.element(boundBy: $0).label }
        if !hidden.isEmpty {
            problems.append(
                "\(screen): no shot shows these ingredients whole, clear of Add to Library: "
                    + hidden.joined(separator: "; "))
        }
        // The page's end: its last step comes to rest whole above the bar and its fade.
        let steps = app.descendants(matching: .any).matching(identifier: "catalogRecipe.step")
        if steps.count > 0 {
            problems += FadeQAChecks.checkClearAtEnd(
                steps.element(boundBy: steps.count - 1), what: "the last step", in: app, screen: screen
            ) { capture(app, settle: false) }
        }
    }

    /// The page's content reaches down to the bottom bar's fade: no blank band taller than a
    /// fade and a row between the lowest text in the page's column and the bar (Hark's build 136
    /// review, item 8).
    @MainActor
    private func checkBlankAboveBar(_ app: XCUIApplication, column: CGRect, screen: String) -> [String] {
        // Measured on the page as it settles: a page with room to spare opens its Cooking Steps
        // once the tab has laid out (build 138), so a band seen at once is measured again.
        var result: (blank: CGFloat, lowest: CGFloat)?
        for attempt in 0..<4 {
            if attempt > 0 { sleep(1) }
            let (barTop, barBottom) = barEdges(app)
            guard let root = try? app.snapshot() else { return [] }
            var texts: [any XCUIElementSnapshot] = []
            var stack: [any XCUIElementSnapshot] = [root]
            while let element = stack.popLast() {
                stack.append(contentsOf: element.children)
                if element.elementType == .staticText || element.elementType == .button { texts.append(element) }
            }
            let inColumn = texts.filter { element in
                let frame = element.frame
                return !frame.isEmpty && frame.midX >= column.minX && frame.midX <= column.maxX
                    && frame.minY > barTop && frame.maxY <= barBottom + 1
            }
            guard let lowest = inColumn.map(\.frame.maxY).max() else { return [] }
            result = (barBottom - lowest, lowest)
            print("QA-INFO: \(screen): \(Int(barBottom - lowest)) pt from the lowest text to the bottom bar's fade")
            if barBottom - lowest <= 100 { return [] }
            let low = inColumn.sorted { $0.frame.maxY > $1.frame.maxY }.prefix(4)
                .map { "\($0.elementType.rawValue) “\($0.label)” \(Int($0.frame.minY))–\(Int($0.frame.maxY))" }
            print("QA-INFO: \(screen): lowest texts \(low.joined(separator: ", ")) (bar \(Int(barTop))–\(Int(barBottom)))")
        }
        guard let result else { return [] }
        return [
            "\(screen): a \(Int(result.blank)) pt blank band above the bottom bar (the lowest text ends at \(Int(result.lowest)) pt)"
        ]
    }

    /// The Duo's known starter-page band, as an expected failure that doesn't end the test:
    /// with continueAfterFailure off, an expected failure would end it there as a pass
    /// (`expectKnownShopFade`).
    @MainActor
    private func expectKnownDuoStarterBand(_ problems: [String]) {
        guard !problems.isEmpty else { return }
        let continued = continueAfterFailure
        continueAfterFailure = true
        defer { continueAfterFailure = continued }
        XCTExpectFailure(
            "Duo shared recipe page: rests with Ingredients under the top bar, 46 pt band (known, build 125)",
            strict: false
        ) {
            for problem in problems { XCTFail("QA-KNOWN: \(problem)") }
        }
    }

    /// Where the top bars end and the bottom bar (with its fade) starts.
    @MainActor
    private func barEdges(_ app: XCUIApplication) -> (top: CGFloat, bottom: CGFloat) {
        let screen = app.frame
        let covers = FadeQAChecks.covers(app) ?? []
        let top =
            covers.filter { $0.frame.midY < screen.midY }.map(\.frame.maxY).max()
            ?? max(screen.minY + 100, navigationBottom(app))
        let bottom = covers.filter { $0.frame.midY >= screen.midY }.map(\.frame.minY).min() ?? screen.maxY - 100
        return (top, bottom)
    }

    /// Where the navigation bar stops covering the page, for a page that reports no top bar: the
    /// bar's bottom, or on an iPad, where the tabs take the top row and the recipe's name drops
    /// to a row under the bar's own frame (bar 32-86, name 97-118 in landscape), 20 points under
    /// the name, where its fade ends. Aiming 100 points down left the Ingredients heading under
    /// the bar on a large iPhone and faded under the name on an iPad (Hark's build 123 review,
    /// round 10, item 7).
    @MainActor
    private func navigationBottom(_ app: XCUIApplication) -> CGFloat {
        guard let root = try? app.snapshot() else { return 0 }
        let screen = root.frame
        let edges = Self.all(in: root, of: .navigationBar)
            .filter { !$0.frame.isEmpty && $0.frame.intersects(screen) && $0.frame.midY < screen.midY }
            .map { bar in
                let below = Self.all(in: bar, of: .staticText).map(\.frame)
                    .filter { !$0.isEmpty && $0.maxY > bar.frame.maxY + 1 }.map { $0.maxY + 20 }
                return max(bar.frame.maxY, below.max() ?? 0)
            }
        return edges.max() ?? 0
    }

    /// Drags the page so `element` rests just under the top bars, each drag starting on the
    /// content above the bottom bar's fade: on a small phone the element starts under Add to
    /// Library, and a drag from there (`FadeQAChecks.bringUnderTopBars`) didn't move the page.
    @MainActor
    /// With `atBottom`, the element's bottom rests just above the bottom bar instead.
    private func bringNearTop(_ element: XCUIElement, in app: XCUIApplication, atBottom: Bool = false) {
        // What a drag loses before the page moves (the touch's slop), learned from the last drag
        // and added to the next: a 15-point correction moved the page only a few points, so
        // light and dark stopped 30 points apart on the upright iPad (Hark's build 123 review,
        // round 10, item 7).
        var lost: CGFloat = 0
        for _ in 0..<8 {
            // Measured once the page has stopped: on a landscape iPad a drag carried on after its
            // check and left the heading 90 points up under the bar in one appearance only, so
            // that appearance alone took a middle shot (Hark's build 123 review, round 10, item 7).
            waitForFrame(element)
            let screen = app.frame
            let (top, bottom) = barEdges(app)
            // At the bottom it aims 20 points above the bar's fade, so a drag that stops within
            // the 8 points allowed still leaves the element whole (on a small phone the last
            // ingredient stopped 1 point into the fade).
            let distance = atBottom ? element.frame.maxY - (bottom - 20) : element.frame.minY - (top + 8)
            guard abs(distance) > 8 else { return }
            let room = bottom - top - 60
            let wanted = distance > 0 ? min(distance, room) : max(distance, -room)
            let move = wanted > 0 ? min(wanted + lost, room) : max(wanted - lost, -room)
            let before = atBottom ? element.frame.maxY : element.frame.minY
            let startY = move > 0 ? bottom - 20 : top + 40
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: screen.width * 0.5, dy: startY))
            // Slow, and held at the end, so the page stops where the drag does.
            start.press(
                forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -move)), withVelocity: .slow,
                thenHoldForDuration: 0.3)
            sleep(1)
            waitForFrame(element)
            let moved = before - (atBottom ? element.frame.maxY : element.frame.minY)
            // Only a drag that moved less than it asked, the same way: one that carried on past
            // the mark teaches nothing about the slop.
            if moved * move > 0 { lost = min(max(abs(move) - abs(moved), 0), 40) }
        }
        waitForFrame(element)
    }

    /// Waits (up to 3 seconds) until `element` stops moving between two looks half a second apart.
    @MainActor
    private func waitForFrame(_ element: XCUIElement) {
        var last = element.frame
        for _ in 0..<6 {
            usleep(500_000)
            let now = element.frame
            if abs(now.minY - last.minY) < 1 { return }
            last = now
        }
    }

    @MainActor
    /// Waits for the Walmart page to settle: Walmart's page with something on it, or the page
    /// saying it didn't load. It's never left blank (build 123, Duo light: white after 10 s). The
    /// app gives a blank page 15 s before saying so; this allows 30.
    private func waitForWalmartPage(_ app: XCUIApplication) -> [String] {
        sleep(10)
        let loading = app.descendants(matching: .any)["walmartPage.loading"]
        let shown = app.webViews["walmartPage.shown"]
        let failed = app.descendants(matching: .any)["walmartPage.failed"]
        for _ in 0..<20 where !shown.exists && !failed.exists { sleep(1) }
        waitStill(app)
        if failed.exists {
            // Walmart may refuse this Mac; the page must still say so and offer to try again.
            if !app.buttons["Try Again"].exists { return ["Choose in Walmart: didn’t load, with no Try Again"] }
            return []
        }
        if shown.exists { return [] }
        return [
            loading.exists
                ? "Choose in Walmart: still opening after 30 s"
                : "Choose in Walmart: blank page, no spinner and no error"
        ]
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        snap(app, "\(name) (\(mode))")
        checkToolbar(app, name)
    }

    @MainActor
    private func checkToolbar(_ app: XCUIApplication, _ name: String) {
        // One snapshot of the whole screen: on iOS 27 the bar's buttons can change while they are
        // read one query at a time, and a button that left mid-read failed the test.
        guard let root = try? app.snapshot() else { return }
        let screen = root.frame
        for bar in Self.all(in: root, of: .navigationBar) {
            for button in Self.all(in: bar, of: .button) {
                let frame = button.frame
                guard !frame.isEmpty, screen.intersects(frame) else { continue }
                let named =
                    !button.label.trimmingCharacters(in: .whitespaces).isEmpty
                    || Self.all(in: button, of: .any).contains { !$0.label.isEmpty }
                if !named { problems.append("\(name): a toolbar button has no name (blank slot?)") }
            }
        }
    }

    /// Every element of a type under a snapshot (`.any`: every element), not counting the root.
    private static func all(in root: any XCUIElementSnapshot, of type: XCUIElement.ElementType)
        -> [any XCUIElementSnapshot]
    {
        root.children.flatMap { child in
            (type == .any || child.elementType == type ? [child] : []) + all(in: child, of: type)
        }
    }

    /// Waits for a push, sheet or menu animation to finish.
    @MainActor
    private func waitStill(_ app: XCUIApplication) {
        sleep(1)
        settleForScreenshot(app)
    }

    /// Scrolls the page's content up by about half a screen, in the main scroll view (on an iPad
    /// a swipe in the middle of the screen can land outside it).
    @MainActor
    private func scrollContent(_ app: XCUIApplication) {
        let scroll = app.scrollViews.allElementsBoundByIndex
            .filter { $0.exists && !$0.frame.isEmpty }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        if let scroll {
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            start.press(forDuration: 0.05, thenDragTo: end)
        } else {
            app.swipeUp(velocity: .slow)
        }
        sleep(1)
    }

    /// No line of text on a recipe page (either kind) rests half in the bottom bar's fade
    /// (`FadeQAChecks.checkTextLines`); the ingredient rows have checks of their own.
    @MainActor
    private func checkRecipeTextLines(_ app: XCUIApplication, screen: String) -> [String] {
        FadeQAChecks.checkTextLines(
            app, screen: screen, skipInside: [QAMarkers.ingredientRow, "catalogRecipe.ingredient"])
    }

    /// The room under a recipe page's last line at its end: the bottom bar's fade and a margin,
    /// plus at most a row's height where the page made room to rest a row whole under the picker.
    @MainActor
    private func checkEndRoom(_ app: XCUIApplication, screen: String) -> [String] {
        guard let covers = FadeQAChecks.covers(app),
            let barTop = FadeQAChecks.realBottomBarTop(covers: covers, screen: app.frame)
        else { return [] }
        // The lowest text on the page above the bar: its last line.
        guard let root = try? app.snapshot() else { return [] }
        var lowest: CGFloat = -.infinity
        var stack = [root]
        while let element = stack.popLast() {
            stack.append(contentsOf: element.children)
            let frame = element.frame
            guard element.elementType == .staticText || element.elementType == .button, !frame.isEmpty,
                frame.maxY < barTop - 1, frame.minY > app.frame.minY
            else { continue }
            lowest = max(lowest, frame.maxY)
        }
        guard lowest.isFinite else { return [] }
        let room = barTop - lowest
        // The room the page keeps at its end (`RecipeDetailView.bottomPadding`, and what it added
        // to rest a row whole under the picker there).
        let marker = app.descendants(matching: .any)["qa.recipeEndRoom"].firstMatch
        let kept = marker.exists ? CGFloat(Double(marker.label) ?? 0) : 0
        print("QA-INFO: \(screen): \(Int(room)) pt from the last line to the bar, the page keeping \(Int(kept))")
        var problems: [String] = []
        if kept > Self.endRoomMost {
            problems.append("\(screen): the page keeps \(Int(kept)) pt at its end (want \(Int(Self.endRoomMost)) or less)")
        }
        if room > kept + Self.lastLinePadding {
            problems.append(
                "\(screen): \(Int(room)) pt of blank under the last line at the page’s end (want "
                    + "\(Int(kept + Self.lastLinePadding)) or less)")
        }
        return problems
    }

    /// The most room a recipe page keeps at its end: the fade and a margin (48), and a row's room
    /// it may add to rest a row whole under the picker (112 at most).
    static let endRoomMost: CGFloat = 48 + 112
    /// How far under its last line of text the page's last row ends (Cooking Steps' tap height).
    static let lastLinePadding: CGFloat = 14

    /// Of `elements`, any resting part way under the top bar: across the line where the bar,
    /// with the recipe's name under it on an iPad, ends (`topBarLine`).
    @MainActor
    private func checkUnderTopBar(_ elements: [XCUIElement], in app: XCUIApplication, screen: String) -> [String] {
        var line = topBarLine(app)
        // The bar's solid background runs a little under the name's row on an iPad (to 140 under
        // a name ending at 118 in landscape): the page reports where, measured from the bar, and
        // a row resting wholly in that room is hidden, not cut (the shot shows it).
        let note = app.descendants(matching: .any)["qa.starterSpacing"].firstMatch
        if note.exists, let reported = Self.reportedBarBottom(note.label), reported >= line,
            reported <= line + Self.barRoomUnderName
        {
            line = reported
        }
        return elements.compactMap { element in
            guard element.exists else { return nil }
            let frame = element.frame
            guard !frame.isEmpty, frame.minY < line - 2, frame.maxY > line + 2 else { return nil }
            return "\(screen): “\(element.label.prefix(40))” rests part way under the top bar (its edge at "
                + "\(Int(line)), the row at \(FadeQAChecks.describe(frame)))"
        }
    }

    /// Where a shared recipe's ingredient row is drawn: its photo, name and amount (their
    /// markers, `parts`, labeled with the name), within its accessibility frame. A photo drawn
    /// larger and clipped to its circle stretched that frame 8 points past the screen's edge and
    /// twice the row's height (Pepper, on every device), though the row showed whole.
    static func drawnRowFrame(_ frame: CGRect, label: String, parts: [(label: String, frame: CGRect)]) -> CGRect {
        let name = label.components(separatedBy: ", ").first ?? label
        let drawn = parts.filter {
            $0.label == name && frame.insetBy(dx: -1, dy: -1).contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }
        .reduce(CGRect.null) { $0.union($1.frame) }
        return drawn.isNull ? frame : drawn
    }

    /// The frames and labels of the elements marked `identifiers`, from one snapshot.
    @MainActor
    static func labeledFrames(_ identifiers: Set<String>, in app: XCUIApplication) -> [(label: String, frame: CGRect)] {
        guard let root = try? app.snapshot() else { return [] }
        var found: [(label: String, frame: CGRect)] = []
        var stack = [root]
        while let element = stack.popLast() {
            stack.append(contentsOf: element.children)
            if identifiers.contains(element.identifier), !element.frame.isEmpty {
                found.append((element.label, element.frame))
            }
        }
        return found
    }

    /// The most room the bar's background runs under the name's row.
    static let barRoomUnderName: CGFloat = 30

    /// The navigation bar's bottom a shared recipe's page reports ("… nav 140.0 …").
    static func reportedBarBottom(_ note: String) -> CGFloat? {
        let words = note.split(separator: " ")
        guard let index = words.firstIndex(of: "nav"), index + 1 < words.count, let value = Double(words[index + 1]),
            value > 0
        else { return nil }
        return CGFloat(value)
    }

    /// Where the top bar ends on a page that reports no top bar: the navigation bar's bottom, or
    /// on an iPad the bottom of the recipe's name in the row under it, and the bar's room under
    /// that.
    @MainActor
    private func topBarLine(_ app: XCUIApplication) -> CGFloat {
        guard let root = try? app.snapshot() else { return 0 }
        let screen = root.frame
        let edges = Self.all(in: root, of: .navigationBar)
            .filter { !$0.frame.isEmpty && $0.frame.intersects(screen) && $0.frame.midY < screen.midY }
            .map { bar in
                let below = Self.all(in: bar, of: .staticText).map(\.frame)
                    .filter { !$0.isEmpty && $0.maxY > bar.frame.maxY + 1 }.map(\.maxY)
                return max(bar.frame.maxY, below.max() ?? 0)
            }
        return edges.max() ?? 0
    }

    /// The recipe page's Ingredients tab at a stop: the next row's name shows whole above the
    /// bottom bar's fade, read from the app (`FadeQAChecks.checkNextName`).
    /// Called once the screen has settled: the shot or capture just before it waits for that.
    @MainActor
    private func checkNextIngredient(_ app: XCUIApplication, screen: String, image: QAShotImage? = nil) -> [String] {
        FadeQAChecks.checkNextName(
            rowID: QAMarkers.ingredientRow, nameID: QAMarkers.ingredientName, in: app, screen: screen, image: image)
    }

    /// The same on a shared recipe's page, over Add to Library.
    @MainActor
    private func checkNextStarterIngredient(_ app: XCUIApplication, screen: String, image: QAShotImage? = nil)
        -> [String]
    {
        waitForListStill(app, probeID: "catalogRecipe.ingredients")
        return FadeQAChecks.checkNextName(
            rowID: "catalogRecipe.ingredient", nameID: QAMarkers.catalogIngredientName, in: app, screen: screen,
            image: image)
    }

    /// Waits (up to 3 seconds) until the list and the fades over it stop moving between two
    /// looks: a page settling after a drag (onto a row, its fade growing or shrinking) was checked
    /// at one place and shot at another. It looks at one element that moves with the list (its
    /// heading, `probeID`) and the covers the app reports, not a whole snapshot: those took
    /// seconds each on a busy machine and ran the test past its 10 minutes.
    @MainActor
    private func waitForListStill(_ app: XCUIApplication, probeID: String) {
        let probe = app.descendants(matching: .any)[probeID].firstMatch
        let covers = app.descendants(matching: .any)[FadeQAChecks.identifier].firstMatch
        func look() -> String {
            "\(probe.exists ? probe.frame.minY : -1)|\(covers.exists ? (covers.value as? String ?? "") : "")"
        }
        var last = look()
        for _ in 0..<8 {
            usleep(400_000)
            let now = look()
            if now == last { return }
            last = now
        }
    }

    /// The recipe page's ingredient rows are the usual height and spacing, imported or typed, and
    /// the list says how many there are ("17 items"), one for each row (Hark's build 123 review,
    /// round 11, medium 1).
    @MainActor
    private func checkIngredientRows(_ app: XCUIApplication, screen: String, apiCount: Int?) -> [String] {
        let rows = FadeQAChecks.frames(QAMarkers.ingredientRow, in: app)
        var found = FadeQAChecks.rowHeightProblems(rows: rows, screen: screen)
        let count = app.descendants(matching: .any)["recipeIngredients.count"].firstMatch
        let want = rows.count == 1 ? "1 item" : "\(rows.count) items"
        print("QA-INFO: \(screen): \(rows.count) rows, the API gives \(apiCount.map(String.init) ?? "?") ingredients")
        if !count.exists {
            found.append("\(screen): the ingredient list doesn’t say how many items it has")
        } else if count.label != want {
            found.append("\(screen): the ingredient list says “\(count.label)”, want “\(want)”")
        }
        return found
    }

    /// After `pinPicker`: a tab whose first row went up under the pinned picker (Bow Tie Pasta
    /// on the iPad in landscape, Hark's qa/124 review) is pulled back down so that row starts
    /// whole under it, as a person sees the tab when they pick it.
    @MainActor
    private func bringFirstRowUnderPicker(_ picker: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<2 {
            let first = MenuQAChecks.ingredientPlace(app).minY.values.min()
            let under = picker.frame.maxY + 8
            guard let first, first < under else { return }
            let gap = under - first
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(
                forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: gap + 12)),
                withVelocity: .slow, thenHoldForDuration: 0.4)
            sleep(1)
        }
    }

    /// Drags the page up just far enough that the tab picker reaches the top and pins, so a
    /// tab's shot starts at its first row. A fixed scroll ran past the start of a short tab and
    /// left its first four rows off an iPhone SE (Hark's build 122 round 5, item 10).
    @MainActor
    private func pinPicker(_ picker: XCUIElement, in app: XCUIApplication) {
        let bar = app.navigationBars.firstMatch
        var top = bar.exists && !bar.frame.isEmpty ? bar.frame.maxY : app.frame.height * 0.12
        // Then once more to where it pins, now the bar is up: under the bar and its one-line
        // title, which the app reports (`FadeQAChecks`). On the Duo's cover screen there's no
        // navigation bar to measure, and a drag to a guess stopped nearer the large title, so
        // the page settled there with a strip of the photo under the bar (Hark's review, build
        // 121 round 2).
        for attempt in 0..<2 {
            if attempt > 0 {
                let bars = (FadeQAChecks.covers(app) ?? []).filter {
                    !$0.isFade && $0.frame.minY < picker.frame.minY - 1 && $0.frame.maxY <= picker.frame.minY + 1
                        && $0.frame.minY < app.frame.height * 0.3
                }
                guard let pin = bars.map(\.frame.maxY).max() else { return }
                top = pin
            }
            let distance = picker.frame.minY - top
            // A shorter drag is a tap to the page (it once opened a row): the page's own
            // resting move covers the last few points.
            guard distance > 12 else { return }
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(
                    CGVector(dx: app.frame.width * 0.3, dy: min(picker.frame.maxY + 40, app.frame.height * 0.8)))
            let end = start.withOffset(CGVector(dx: 0, dy: -distance))
            // Slow, and held at the end, so the page stops where the drag does.
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
            sleep(1)
        }
    }

    @MainActor
    private func scrollToTop(_ app: XCUIApplication) {
        // One long drag from near the top: enough for a recipe page, and cheaper than three.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }

    /// Closes an open menu by tapping the top corner of the screen, away from its items.
    @MainActor
    private func dismissMenu(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        sleep(1)
    }

    /// Cancel, Done or Close if the screen has one, else the back button, else swipe the sheet away.
    @MainActor
    private func back(_ app: XCUIApplication) {
        for title in ["Set Up Later", "Cancel", "Done", "Close", "Not Now"] where app.buttons[title].firstMatch.exists {
            let button = app.buttons[title].firstMatch
            if button.isHittable {
                button.tap()
                sleep(1)
                return
            }
        }
        let back = backButton(app)
        if back.exists, back.isHittable {
            back.tap()
        } else {
            pullDown(app)
        }
        sleep(1)
    }
}
