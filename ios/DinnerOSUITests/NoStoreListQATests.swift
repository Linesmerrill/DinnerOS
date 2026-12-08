import UIKit
import XCTest

/// A household that shops from its own list and never sets up a store (Merrill, Nov 30): Send
/// List at the top of Shop (Copy, the share sheet, and Reminders said no to and then allowed),
/// Add to List from a Menu card and from a recipe page, with the list checked through the API to
/// merge an item two recipes share, and the faster ways to add a recipe (a copied link read in
/// one tap, and ingredients typed several at once). Screens on every config.
final class NoStoreListQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    @MainActor
    func testANoStoreHouseholdSendsAndAddsToItsList() throws {
        let suffix = Int.random(in: 100...999)
        let planned = "Carrot Rice Bowls \(suffix)"
        let unplanned = "Lemon Carrot Soup \(suffix)"
        let own = try ownHousehold("nostore", recipe: "") { own in
            let bowls = try await own.addRecipe(planned)
            try await own.plan(bowls, weeksAhead: 0)
            // Not planned, so Add to List is what puts it on the list. Carrots are in both.
            try await own.addRecipe(
                unplanned,
                ingredients: [("Carrots", "8", "oz"), ("Vegetable broth", "4", "cup"), ("Lemon", "1", nil)],
                steps: ["Simmer the carrots in the broth.", "Blend with the lemon."])
        }
        // Groceries starts empty: the simulator keeps its Reminders from earlier runs.
        let app = launchSignedIn(as: own, environment: ["QA_CLEAR_REMINDERS_LIST": "Groceries"])

        // 1. Shop: no store, so Send List is the first thing on it, above the store setup.
        app.buttons["Shop"].firstMatch.tap()
        let sendList = app.buttons["SendList"].firstMatch
        XCTAssertTrue(sendList.waitForExistence(timeout: 15), "No Send List on Shop for a household with no store")
        let setup = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Send This Week’s List to'"))
            .firstMatch
        if setup.exists {
            XCTAssertLessThan(sendList.frame.minY, setup.frame.minY, "Send List isn’t above the store setup")
        }
        XCTAssertTrue(sendList.isHittable, "Send List isn’t on screen as Shop opens")
        snap(app, "Shop › Send List with no store (\(mode))")

        // 2. The sheet: the week, how many items, and the four ways to send it.
        sendList.tap()
        XCTAssertTrue(app.navigationBars["Send List"].waitForExistence(timeout: 5), "Send List didn’t open")
        let summary = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'items to buy'")).firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 15), "Send List doesn’t say how many items")
        for action in ["Add to Reminders", "Send to AnyList", "Share", "Copy"] {
            XCTAssertTrue(app.buttons[action].firstMatch.waitForExistence(timeout: 5), "No \(action) in Send List")
        }
        let sendListShot = capture(app)
        keep(sendListShot, "Send List (\(mode))")

        // Copy: the usual Copied HUD.
        app.buttons["Copy"].firstMatch.tap()
        let hud = app.descendants(matching: .any)["CopiedHUD"].firstMatch
        XCTAssertTrue(hud.waitForExistence(timeout: 3), "No Copied HUD after Copy")
        // No screenshot: the HUD over this sheet changes under 1% of the screen, so it would be a
        // copy of "Send List". The HUD itself is in AnyListGuideQATests' shots.
        XCTAssertTrue(waitGone(hud, timeout: 10), "The Copied HUD didn’t go away")

        // Share: the system share sheet, with the list. Kept once the screen shows it: what's
        // on it isn't the app's, so it's judged by the picture (an iPad's popover came up after
        // the first look, run 24).
        app.buttons["Share"].firstMatch.tap()
        var shareShot = capture(app, settle: false)
        let shareStarted = Date()
        while shareShot.isSameScreen(as: sendListShot), Date().timeIntervalSince(shareStarted) < 10 {
            usleep(250_000)
            shareShot = capture(app, settle: false)
        }
        XCTAssertFalse(shareShot.isSameScreen(as: sendListShot), "Share opened nothing")
        // Its apps load a moment after it slides up.
        sleep(2)
        snap(app, "Send List › Share sheet (\(mode))")
        closeShareSheet(app, back: sendListShot)

        // Reminders: the run grants access first (scripts/qa-matrix.sh, simctl privacy), so the
        // list picker comes straight up. testRemindersSaidNo covers access turned off.
        app.buttons["Add to Reminders"].firstMatch.tap()
        answerRemindersIfAsked(allow: true)
        XCTAssertTrue(
            app.navigationBars["Add to Reminders"].waitForExistence(timeout: 10), "No list to pick after allowing")
        XCTAssertTrue(app.buttons["Groceries"].firstMatch.exists, "Groceries isn’t offered")
        snap(app, "Send List › Reminders › Pick a list (\(mode))")
        let add = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Add ' AND (label ENDSWITH ' Item' OR label ENDSWITH ' Items')")
        ).firstMatch
        XCTAssertTrue(add.exists, "No Add button on the list picker")
        add.tap()
        let added = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'Added ' AND label ENDSWITH ' to Groceries'")
        ).firstMatch
        // No screenshot: the line under the actions changes under 1% of "Send List".
        XCTAssertTrue(added.waitForExistence(timeout: 10), "Send List didn’t say the items went to Groceries")

        // Sending the same list again adds nothing twice, and says so.
        app.buttons["Add to Reminders"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Add to Reminders"].waitForExistence(timeout: 10), "No list picker again")
        add.tap()
        let already = app.staticTexts["Groceries already has everything"].firstMatch
        XCTAssertTrue(already.waitForExistence(timeout: 10), "Sending again didn’t say Groceries has everything")
        app.navigationBars["Send List"].buttons["Done"].tap()
        XCTAssertTrue(waitGone(app.navigationBars["Send List"], timeout: 5))

        // 3. Add to List from a Menu card: the unplanned soup's ingredients, without planning it.
        app.buttons["Menu"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Week Menu"].waitForExistence(timeout: 10))
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", unplanned)).firstMatch
        reveal(card, in: app, maxSwipes: 12)
        XCTAssertTrue(card.waitForExistence(timeout: 10), "\(unplanned) has no card on the Menu")
        card.press(forDuration: 1.2)
        let addToList = app.buttons["Add to List"].firstMatch
        XCTAssertTrue(addToList.waitForExistence(timeout: 5), "No Add to List on the card’s menu")
        snap(app, "Menu › card › Add to List (\(mode))")
        addToList.tap()
        let cardTapped = Date()
        let cardToast = app.staticTexts["Added \(unplanned) to your list"].firstMatch
        assertQuick(cardToast, since: cardTapped, "Add to List from a card", missing: "No word that the soup went on the list")
        snap(app, "Menu › Added to the list (\(mode))")

        // The list has the soup's broth, and one line of carrots for both recipes.
        let items = groceryItems(own)
        XCTAssertTrue(items.contains("Vegetable broth"), "The soup’s broth isn’t on the list: \(items)")
        XCTAssertEqual(items.filter { $0 == "Carrots" }.count, 1, "Carrots aren’t one line: \(items)")

        // 4. Faster adding. Plain text on the clipboard: Add a Recipe opens (checking it once
        // crashed the app) and offers no Paste.
        UIPasteboard.general.string = "2 cups flour, 1 tsp salt"
        app.buttons["Week Menu"].tap()
        app.buttons["Add a Recipe"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Add a Recipe"].waitForExistence(timeout: 5), "No Add a Recipe")
        sleep(2)
        XCTAssertEqual(app.state, .runningForeground, "The app quit opening Add a Recipe with text copied")
        XCTAssertFalse(app.buttons["AddChoice-paste"].exists, "Paste offered for text that isn’t a link")
        app.navigationBars["Add a Recipe"].buttons["Cancel"].tap()
        XCTAssertTrue(waitGone(app.navigationBars["Add a Recipe"], timeout: 5))
        // The sheet finishes closing before the menu is opened again: on an iPad in landscape a
        // tap during the close opened nothing (run 39).
        sleep(1)

        // A copied link is read in one tap.
        let link = "https://recipes.invalid/quick-soup-\(suffix)"
        UIPasteboard.general.string = link
        app.buttons["Week Menu"].tap()
        let addRecipe = app.buttons["Add a Recipe"].firstMatch
        XCTAssertTrue(addRecipe.waitForExistence(timeout: 5), "The week menu didn’t open")
        addRecipe.tap()
        XCTAssertTrue(app.navigationBars["Add a Recipe"].waitForExistence(timeout: 5), "No Add a Recipe")
        let paste = app.buttons["AddChoice-paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "No Paste for the copied link")
        let copiedShot = capture(app)
        keep(copiedShot, "Add a Recipe › Copied link (\(mode))")
        assertReadablePaste(paste, in: copiedShot, "Add a Recipe")
        paste.tap()
        XCTAssertTrue(
            app.navigationBars["Import From a Website"].waitForExistence(timeout: 10), "Paste didn’t open the import")
        // Read with no Next: this link can't load, so the screen says so and offers the other ways.
        XCTAssertTrue(
            app.descendants(matching: .any)["ImportError"].waitForExistence(timeout: 60), "The pasted link wasn’t read")
        XCTAssertEqual(app.textFields["https://…"].value as? String, link, "The field doesn’t hold the pasted link")
        let readShot = capture(app)
        keep(readShot, "Add a Recipe › Pasted link read (\(mode))")
        let importPaste = app.buttons["ImportPasteLink"].firstMatch
        XCTAssertTrue(importPaste.exists, "No Paste under the link field")
        assertReadablePaste(importPaste, in: readShot, "Import From a Website")
        // Back to the choices (on the Duo the bar's first button is Next, which read the link
        // again and left the app, run 24).
        backButton(app).tap()

        // Ingredients typed several at once, then saved with only a name and those lines.
        let name = "Quick Garlic Noodles \(suffix)"
        app.buttons["AddChoice-write"].tap()
        let nameField = app.textFields["Recipe Name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText(name)
        // Done above the keyboard puts it away, as a person would: Type Several sits under the
        // keyboard otherwise, and a tap there lands on the keyboard (build 124, run 13). There is
        // one Done on screen here, the keyboard's (checked in every config, run 32).
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 3), "No Done above the keyboard")
        done.tap()
        XCTAssertTrue(waitGone(app.keyboards.firstMatch, timeout: 10), "Done didn’t put the keyboard away")
        let several = app.buttons["Type Several"]
        reveal(several, in: app)
        several.tap()
        XCTAssertTrue(app.navigationBars["Type Several"].waitForExistence(timeout: 10), "Type Several didn’t open")
        let named = app.textViews["IngredientLines"].firstMatch
        let box = named.waitForExistence(timeout: 3) ? named : app.textViews.firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 5), "Type Several has no box")
        box.tap()
        box.typeText("2 Tbsp garlic, minced\n8 oz noodles\n2 carrots")
        snap(app, "Write Your Own › Type Several (\(mode))")
        app.navigationBars["Type Several"].buttons["Add 3"].tap()
        let garlic = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] 'garlic'")).firstMatch
        XCTAssertTrue(garlic.waitForExistence(timeout: 15), "The typed lines didn’t come back as ingredients")
        reveal(garlic, in: app)
        // The lines end at Add Ingredient, shown whole above the Save bar and its fade: on the
        // Duo a white Save bar cut it in half (Hark's build 136 review, item 22).
        let addIngredient = app.buttons["Add Ingredient"].firstMatch
        bringWhole(addIngredient, in: app)
        snap(app, "Write Your Own › Typed ingredients (\(mode))")
        let typedProblems = FadeQAChecks.checkClear(
            addIngredient, what: "Add Ingredient", in: app, screen: "Write Your Own › Typed ingredients")
        XCTAssertTrue(typedProblems.isEmpty, typedProblems.joined(separator: "\n"))
        let save = recipeSaveButton(app)
        XCTAssertTrue(save.waitForExistence(timeout: 5), "No Save for the recipe")
        XCTAssertTrue(save.isHittable, "Save can’t be tapped")
        save.tap()
        XCTAssertTrue(app.buttons["More"].waitForExistence(timeout: 15), "The saved recipe didn’t open")

        // 5. Add to List from the recipe page.
        app.buttons["More"].tap()
        let pageAdd = app.buttons["Add to List"].firstMatch
        XCTAssertTrue(pageAdd.waitForExistence(timeout: 5), "No Add to List in the recipe page’s More menu")
        snap(app, "Recipe page › More › Add to List (\(mode))")
        pageAdd.tap()
        let pageTapped = Date()
        let pageToast = app.staticTexts["Added \(name) to your list"].firstMatch
        assertQuick(pageToast, since: pageTapped, "Add to List from the recipe page", missing: "No word that the recipe went on the list")
        snap(app, "Recipe page › Added to the list (\(mode))")
        // The word floats above the bottom bar's buttons, never over them (Hark's build 136
        // review, item 10: it covered Pick a Day and Add to Week, Start Cooking on the Duo).
        let undo = app.buttons["Undo"].firstMatch
        let toastBottom = max(pageToast.frame.maxY, undo.exists ? undo.frame.maxY : 0)
        for label in ["Pick a Day", "Add to Week", "Start Cooking"] {
            let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).allElementsBoundByIndex
                .filter { $0.exists && !$0.frame.isEmpty && $0.frame.minY > app.frame.midY }
            for b in button where b.frame.minY < toastBottom - 1 {
                XCTFail("The Added to your list word covers \(label) (word ends \(Int(toastBottom)), button at \(Int(b.frame.minY)))")
            }
        }
        let after = groceryItems(own)
        XCTAssertTrue(after.contains { $0.localizedCaseInsensitiveContains("noodles") }, "No noodles on the list: \(after)")
        XCTAssertEqual(after.filter { $0 == "Carrots" }.count, 1, "Carrots aren’t one line: \(after)")
    }

    /// The word that Add to List worked shows, within 3 seconds of the tap: a 7-second wait was a
    /// bug (build 124, run 14). Looked for every tenth of a second, not XCTest's once a second,
    /// so the time is the app's; it's logged for the run's record.
    private func assertQuick(_ toast: XCUIElement, since tapped: Date, _ what: String, missing: String) {
        while !toast.exists, Date().timeIntervalSince(tapped) < 10 { usleep(100_000) }
        let seconds = Date().timeIntervalSince(tapped)
        XCTAssertTrue(toast.exists, missing)
        print("QA-TIMING: \(what) said so after \(String(format: "%.1f", seconds)) s")
        XCTAssertLessThan(seconds, 3, "\(what) took \(String(format: "%.1f", seconds)) s to say so")
    }

    /// Reminders turned off for the app (the run revokes access first, scripts/qa-matrix.sh): a
    /// plain message with a way to Settings, as an alert and under the actions.
    @MainActor
    func testRemindersSaidNo() throws {
        let own = try ownHousehold("nostoreoff", recipe: "") { own in
            let bowls = try await own.addRecipe("Carrot Rice Bowls \(Int.random(in: 100...999))")
            try await own.plan(bowls, weeksAhead: 0)
        }
        let app = launchSignedIn(as: own)
        app.buttons["Shop"].firstMatch.tap()
        let sendList = app.buttons["SendList"].firstMatch
        XCTAssertTrue(sendList.waitForExistence(timeout: 15), "No Send List on Shop")
        sendList.tap()
        let summary = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'items to buy'")).firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 15), "Send List doesn’t say how many items")
        app.buttons["Add to Reminders"].firstMatch.tap()
        answerRemindersIfAsked(allow: false)
        let off = app.alerts["Reminders Access Is Off"]
        XCTAssertTrue(off.waitForExistence(timeout: 10), "No message with Reminders turned off")
        XCTAssertTrue(off.buttons["Open Settings"].exists, "The message has no way to Settings")
        snap(app, "Send List › Reminders is off (\(mode))")
        off.buttons["Not Now"].tap()
        let line = app.staticTexts["Reminders is off for this app. Turn it on in Settings."].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 5), "The message isn’t under the actions too")
    }

    /// Answers iOS's Reminders question, when it asks: the run grants or revokes access before
    /// the test, and then it doesn't.
    @MainActor
    private func answerRemindersIfAsked(allow: Bool) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let answer = springboard.buttons.matching(
            NSPredicate(format: allow ? "label BEGINSWITH 'Allow'" : "label BEGINSWITH 'Don'")
        ).firstMatch
        if answer.waitForExistence(timeout: 4) { answer.tap() }
    }

    /// Closes the share sheet: its Close button, else a tap above it (a phone) or above the
    /// Send List sheet (an iPad's popover). Done once the screen is Send List again: a popover
    /// still up took the next tap, Add to Reminders, on an upright iPad (run 33).
    @MainActor
    private func closeShareSheet(_ app: XCUIApplication, back sendList: QAShot) {
        let close = app.buttons.matching(NSPredicate(format: "label == 'Close' OR identifier == 'Close'")).firstMatch
        if close.exists, close.isHittable {
            close.tap()
        } else {
            let pad = UIDevice.current.userInterfaceIdiom == .pad
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: pad ? 0.06 : 0.25)).tap()
        }
        let started = Date()
        while !capture(app, settle: false).isSameScreen(as: sendList), Date().timeIntervalSince(started) < 8 {
            usleep(250_000)
        }
        XCTAssertTrue(capture(app, settle: false).isSameScreen(as: sendList), "The share sheet didn’t close")
        XCTAssertTrue(app.navigationBars["Send List"].waitForExistence(timeout: 10), "Send List closed with it")
    }

    /// The names on this week's grocery list, from the API.
    @MainActor
    private func groceryItems(_ own: QAOwnHousehold) -> [String] {
        let box = QABox<[String]>()
        let done = expectation(description: "This week’s list")
        Task.detached {
            do {
                box.value = .success(try await own.groceryItems(weeksAhead: 0).map(\.name))
            } catch {
                box.value = .failure(error)
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        return (try? box.value?.get()) ?? []
    }

    /// Paste is the shared primary button: the app's green with a label that reads 4.5:1 or
    /// better (Hark's build 136 review, item 2: white on dark mode's green read 3.0:1).
    @MainActor
    private func assertReadablePaste(_ paste: XCUIElement, in shot: QAShot, _ screen: String) {
        guard let image = shot.image else { return }
        let contrast = PrepPutAwayQATests.labelContrast(in: paste.frame, of: image)
        print("QA-INFO: \(screen) Paste label contrast \(String(format: "%.2f", contrast)):1 (\(mode))")
        XCTAssertGreaterThanOrEqual(
            contrast, 4.5, "\(screen)’s Paste reads \(String(format: "%.2f", contrast)):1 (\(mode))")
        let fill = PrepPutAwayQATests.fill(in: paste.frame, of: image)
        XCTAssertTrue(fill.g > fill.r && fill.g > fill.b, "\(screen)’s Paste isn’t the app’s green: \(fill)")
    }
}
