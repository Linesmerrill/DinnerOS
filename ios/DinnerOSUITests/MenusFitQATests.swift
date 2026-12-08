import XCTest

/// Every menu the QA household can open fits the screen: its last row whole on the screen, above
/// the tab bar, where a finger can reach it, and the same for any menu a row opens in its place
/// (Hark's build 123 review, round 9: on a small iPhone the Menu's ⋯ menu hid Past Weeks and
/// Companions below the bottom of the screen with no sign it scrolled).
///
/// The app's own menu cards (`DSMenuPopover`) must fit without scrolling. The system's menus
/// (`Menu`, `.contextMenu`) are placed and scrolled by the system: their last row must be
/// reachable, scrolling the menu if the system lets it. The log says which kind each menu is
/// (QA-MENU lines), and a picture of each is kept.
final class MenusFitQATests: XCTestCase {
    private var problems: [String] = []
    /// One line per menu: its kind, rows, and whether it fit.
    private var report: [String] = []

    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 1200
    }

    /// The seeded household has a second store, so the Shop shows its store picker.
    private var hasSecondStore = false

    /// What the seeding found, carried out of its task.
    private final class SeedBox: @unchecked Sendable {
        var hasSecondStore = false
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    /// The shared QA household, as the screenshot runs see it.
    @MainActor
    func testEveryMenuFits() {
        let app = launchSignedIn()
        app.buttons["Menu"].firstMatch.tap()
        sleep(2)
        checkEveryScreen(app, seeded: false, screens: [.menu, .recipe])
    }

    /// The shared household's Shop, Pantry and Household menus: a test of their own, as all five
    /// screens in one ran 540 to 600 s and past the matrix's 10-minute cap on four configs
    /// (build 124).
    @MainActor
    func testEveryMenuFitsOnShopPantryAndHousehold() {
        let app = launchSignedIn()
        sleep(2)
        checkEveryScreen(app, seeded: false, screens: [.shop, .pantry, .household])
    }

    enum Screen { case menu, recipe, shop, pantry, household }

    /// A household of the test's own with what the rest of the menus need: a meal with no day
    /// (Pick a Day), a typed recipe whose ingredients can be skipped, a second store (the Shop's
    /// store picker), Walmart products on the list (each line's own menu), a second member and an
    /// invitation still open (Household's menus). Each of those menus must open and fit.
    @MainActor
    func testEveryMenuFitsWithAWeekThatNeedsThem() throws {
        let box = SeedBox()
        let own = try ownHousehold("menusfit", recipe: "") { own in
            try await own.shopAtWalmart()
            // Only when the API offers a second store: the local one may have only Walmart.
            box.hasSecondStore = await own.addStore()
            let today = MenuCardsQATests.nightsFromToday()[0]
            let tacos = try await own.addRecipe(
                "Chicken Tacos",
                ingredients: [
                    ("Chicken thighs", "1", "lb"), ("Salsa", "8", "oz"), ("Flour tortillas", "6", nil),
                    ("Lime", "1", nil), ("Cilantro", "1", "bunch"),
                ],
                steps: ["Cook the chicken.", "Fill the tortillas."], cuisine: "Mexican")
            try await own.plan(tacos, weeksAhead: 0, day: today)
            for (name, items) in Self.moreMeals {
                let id = try await own.addRecipe(
                    name, ingredients: items, steps: ["Prep everything.", "Cook and serve."], cuisine: "American")
                try await own.plan(id, weeksAhead: 0, day: today)
            }
            // No day: "Pick a Day" on its card.
            let soup = try await own.addRecipe("Tomato Soup")
            try await own.plan(soup, weeksAhead: 0)
            for item in try await own.groceryItems(weeksAhead: 0) {
                try await own.chooseWalmartProduct(
                    key: item.key, productID: "900000002", name: "Great Value \(item.name)", size: "16", unit: "oz")
            }
            try await own.addMember()
            try await own.invite(email: QAPeople.email(for: "Owen Price"))
        }
        hasSecondStore = box.hasSecondStore
        if !hasSecondStore { report.append("Shop › Store: not reached (the API offers no second store)") }
        let app = launchSignedIn(as: own, environment: ["QA_FAKE_WALMART": "1"])
        sleep(2)
        checkEveryScreen(app, seeded: true)
    }

    /// Three more dinners, so the Shop list runs past the screen.
    private static let moreMeals: [(String, [(String, String, String?)])] = [
        (
            "Sheet Pan Sausage and Peppers",
            [("Italian sausage", "1", "lb"), ("Bell peppers", "3", nil), ("Yellow onion", "1", nil)]
        ),
        ("Lemon Garlic Salmon", [("Salmon fillets", "4", nil), ("Garlic", "3", "clove"), ("Asparagus", "1", "lb")]),
        (
            "Mushroom Risotto",
            [("Arborio rice", "1", "cup"), ("Cremini mushrooms", "8", "oz"), ("Parmesan", "2", "oz")]
        ),
    ]

    @MainActor
    private func checkEveryScreen(
        _ app: XCUIApplication, seeded: Bool, screens: Set<Screen> = [.menu, .recipe, .shop, .pantry, .household]
    ) {
        if screens.contains(.menu) { menuTab(app, seeded: seeded) }
        if screens.contains(.recipe) { recipePage(app, seeded: seeded) }
        if screens.contains(.shop) { shopTab(app, seeded: seeded) }
        if screens.contains(.pantry) { pantryTab(app) }
        if screens.contains(.household) { householdTab(app, seeded: seeded) }

        for line in report { print("QA-MENU: \(line)") }
        let summary = XCTAttachment(string: report.joined(separator: "\n"))
        summary.name = "Menus (\(mode))"
        summary.lifetime = .keepAlways
        add(summary)
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    // MARK: - Screens

    @MainActor
    private func menuTab(_ app: XCUIApplication, seeded: Bool) {
        // The week menu, and Autopilot's rows inside it.
        checkMenu("Menu › ⋯", app.buttons["Week Menu"], in: app, required: true)
        let autopilot = app.buttons.matching(identifier: MenuFitQAChecks.submenuRowID).firstMatch
        if !report.contains(where: { $0.hasPrefix("Menu › ⋯ › Autopilot") }) {
            problems.append("Menu › ⋯ (\(mode)): no Autopilot row opened its own (\(autopilot.exists))")
        }

        // A meal's card: held down, its own menu, and the days it can move to.
        let cards = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MenuQAChecks.cardPrefix))
        let card = cards.buttons.firstMatch
        checkMenu(
            "Menu › a meal, held", card, in: app, longPress: true, required: seeded, nativeSubmenus: ["Move To…"])
        // The chip sits on the card's photo, inside the card's own button, so it's tapped where
        // it's drawn: top left of the card that says "Pick a day".
        let pickADay = cards.buttons.matching(NSPredicate(format: "label CONTAINS 'Pick a day'")).firstMatch
        if seeded { showInYourMeals(pickADay, in: app) }
        checkMenu("Menu › Pick a Day", pickADay, in: app, required: seeded, at: CGVector(dx: 50, dy: 19))
        if seeded {
            // Back to the first card, for the recipe page.
            for _ in 0..<6 {
                guard let card = cards.buttons.allElementsBoundByIndex.first(where: { onScreen($0, in: app) })
                else { break }
                card.swipeRight()
            }
        }
        scrollBack(app, upTo: 4) { cardOnScreen(app) }

        // All Meals' sort and filter chips, further down.
        let sort = app.buttons["Sort by"].firstMatch
        reveal(sort, in: app, maxSwipes: 10)
        checkMenu("Menu › All Meals › Sort by", sort, in: app)
        // The chips scroll sideways: the time chip may be past the screen's edge.
        let time = app.buttons["Time"].firstMatch
        // Past the content's right edge counts as off screen: the Duo's cover screen keeps a rail
        // of buttons there, so a chip half under it took the tap (build 131 run).
        let contentEdge = app.textFields["Search meals"].firstMatch.frame.maxX
        let pastEdge = time.exists && contentEdge > 0 && time.frame.maxX > contentEdge + 1
        if time.exists, !onScreen(time, in: app) || pastEdge, sort.exists { sort.swipeLeft() }
        checkMenu("Menu › All Meals › Time", time, in: app)
        scrollBack(app, upTo: 8) { cardOnScreen(app) }
    }

    @MainActor
    private func recipePage(_ app: XCUIApplication, seeded: Bool) {
        let cards = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MenuQAChecks.cardPrefix))
        _ = cards.buttons.firstMatch.waitForExistence(timeout: 5)
        // A dinner's page, not an add-on's: Garlic Bread has one ingredient and no Skip menu to
        // rest clear of the bars. The card's identifier sits on the card, so a dinner's card is
        // one without the add-on prefix, and its own button is the one whose label lists the
        // meal's facts ("Name, Monday, 30 minutes, …"): a past night's card also holds
        // "Didn’t make Garlic Bread", which opened no page (build 133 check of fix132-a2).
        let dinnerCards = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier BEGINSWITH %@ AND NOT (identifier BEGINSWITH %@)",
                MenuQAChecks.cardPrefix, MenuQAChecks.addOnPrefix))
        func dinners() -> [XCUIElement] {
            dinnerCards.buttons.matching(
                NSPredicate(format: "label CONTAINS ', ' AND NOT (label CONTAINS[c] 'add-on')")
            ).allElementsBoundByIndex
        }
        // Whole below the pinned search: a card half under it takes its tap in the search field
        // (the Duo's cover screen after All Meals' chips, build 132).
        let search = app.textFields["Search meals"].firstMatch
        func clear(_ card: XCUIElement) -> Bool {
            guard onScreen(card, in: app) else { return false }
            guard search.exists, !search.frame.isEmpty else { return true }
            return card.frame.minY >= search.frame.maxY - 2
        }
        for _ in 0..<6 where !dinners().contains(where: clear) {
            if dinners().contains(where: { onScreen($0, in: app) }) {
                app.swipeDown(velocity: .slow)
            } else {
                scrollBack(app)
            }
            sleep(1)
        }
        let open = dinners().first(where: clear) ?? dinners().first { onScreen($0, in: app) } ?? cards.buttons.firstMatch
        guard onScreen(open, in: app) else {
            report.append("Recipe page: not reached (no meal card)")
            if seeded { problems.append("Recipe page (\(mode)): no meal card to open it from") }
            return
        }
        open.tap()
        waitForPushToSettle(app)
        sleep(2)
        checkMenu("Recipe › More", app.buttons["More"].firstMatch, in: app, required: true)
        checkMenu("Recipe › Day", app.buttons["Day"].firstMatch, in: app, required: seeded)
        // Each ingredient's Skip menu is on the Ingredients tab.
        let tab = app.descendants(matching: .any)["recipeTab.ingredients"].firstMatch
        if tab.exists { tab.tap() }
        sleep(1)
        let skips = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Skip '"))
        reveal(skips.firstMatch, in: app, maxSwipes: 6)
        // One that rests clear of the pinned tab picker and the bottom bar: `reveal` only keeps
        // the first off the screen's top 8%, and on the Duo's short cover screen a swipe left it
        // under the picker, where the tap picked the Nutrition tab and no menu opened (build 123
        // round 11). The rows under the picker are still in the tree.
        // Build 124 (Duo, the shared household's recipe, its tab picker low under the photo): the
        // swipe left every Skip under the plan bar or the picker, the tap on the first one landed
        // on Start Cooking, and the cooking screen's own Skip read as the menu's row. Short drags,
        // up and then down, until one rests clear; never a tap on one under a bar.
        var clear = clearOfBars(skips, in: app)
        for attempt in 0..<4 where clear == nil && skips.firstMatch.exists {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.6))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: attempt < 2 ? 0.42 : 0.85))
            from.press(forDuration: 0.05, thenDragTo: to)
            sleep(1)
            clear = clearOfBars(skips, in: app)
        }
        if clear == nil, skips.firstMatch.exists {
            problems.append("Recipe › Skip an ingredient (\(mode)): no Skip button rests clear of the bars")
            attachMenuShot(app, "Recipe › Skip an ingredient: none clear of the bars")
        }
        let skip = clear ?? app.buttons["No Skip button clear of the bars"]
        if skip.exists, let under = coveringTop(skip.frame, in: app) {
            problems.append("Recipe › Skip an ingredient (\(mode)): its button rests under the bar at \(Int(under))")
            attachMenuShot(app, "Recipe › Skip an ingredient: under the bar")
        }
        checkMenu("Recipe › Skip an ingredient", skip, in: app, required: seeded)
        // The way back may sit where it can't be asked about (the Duo's rail, an iPad's split):
        // the Menu tab takes the page back to the Menu either way.
        let back = backButton(app)
        if onScreen(back, in: app) { back.tap() } else { app.buttons["Menu"].firstMatch.tap() }
        sleep(1)
    }

    @MainActor
    private func shopTab(_ app: XCUIApplication, seeded: Bool) {
        app.buttons["Shop"].firstMatch.tap()
        sleep(3)
        checkMenu("Shop › Options", app.buttons["Shop Options"].firstMatch, in: app, required: true)
        let store = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Shopping at'")).firstMatch
        checkMenu("Shop › Store", store, in: app, required: seeded && hasSecondStore)

        // A line's menu (`DSMenuPopover`, flipping above a low line), near the top of the list and
        // as low on the screen as a line goes. Only a week shopped at Walmart has them;
        // `ChangeProductQATests` checks the same menu with a meal-by-meal product.
        let lines = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Options for'"))
        _ = lines.firstMatch.waitForExistence(timeout: 10)
        checkMenu("Shop › a line, high", lines.firstMatch, in: app, required: seeded)
        // The lowest line a finger can reach, in the lower part of the screen: its card opens
        // above it. A drag brings one down there if none is yet.
        // On the Duo's cover screen the list shows only a line or two: the lowest one below the
        // first will do there.
        func lowLine() -> XCUIElement? {
            let shown = lines.allElementsBoundByIndex.filter { onScreen($0, in: app) }
            guard let lowest = shown.max(by: { $0.frame.minY < $1.frame.minY }) else { return nil }
            let first = shown.min { $0.frame.minY < $1.frame.minY }
            let isLow = lowest.frame.minY > app.frame.midY * 0.9
            let belowFirst = shown.count > 1 && lowest.frame.minY > (first?.frame.maxY ?? 0)
            return isLow || belowFirst ? lowest : nil
        }
        if lowLine() == nil, lines.count > 1 {
            app.swipeUp(velocity: .slow)
            sleep(1)
        }
        if let low = lowLine() {
            checkMenu("Shop › a line, low", low, in: app)
        } else {
            report.append("Shop › a line, low: not reached (no line in the lower half)")
            if seeded { problems.append("Shop › a line, low (\(mode)): no line in the lower half of the screen") }
        }
        let removes = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove '"))
        scrollBack(app, upTo: 4) { removes.allElementsBoundByIndex.contains { onScreen($0, in: app) } }
        let remove = removes.allElementsBoundByIndex.first { onScreen($0, in: app) } ?? removes.firstMatch
        checkMenu("Shop › Remove a line", remove, in: app)
    }

    @MainActor
    private func pantryTab(_ app: XCUIApplication) {
        app.buttons["Pantry"].firstMatch.tap()
        sleep(2)
        checkMenu("Pantry › More", app.buttons["More"].firstMatch, in: app, required: true)
    }

    @MainActor
    private func householdTab(_ app: XCUIApplication, seeded: Bool) {
        app.buttons["Household"].firstMatch.tap()
        sleep(2)
        // Members and invitations are on the Members page.
        let members = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Members'")).firstMatch
        let onMembers = onScreen(members, in: app)
        if onMembers {
            members.tap()
            waitForPushToSettle(app)
            sleep(2)
        }
        let member = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Manage ' AND NOT (label BEGINSWITH 'Manage invitation')")
        ).firstMatch
        reveal(member, in: app, maxSwipes: 6)
        checkMenu("Household › a member", member, in: app, required: seeded)
        let invitation = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Manage invitation for'"))
            .firstMatch
        reveal(invitation, in: app, maxSwipes: 6)
        checkMenu("Household › an invitation", invitation, in: app, required: seeded)
        if onMembers {
            let back = backButton(app)
            scrollBack(app, upTo: 6) { onScreen(back, in: app) }
            if onScreen(back, in: app) { back.tap() }
        }
    }

    // MARK: - Checking one menu

    /// Opens the menu `trigger` opens (held down for a context menu), checks it fits, opens and
    /// checks each menu a row opens in its place, then closes it. `required`: the screen always
    /// has this menu, so not finding it is a failure; others depend on the week's data and are
    /// only noted.
    @MainActor
    private func checkMenu(
        _ name: String, _ trigger: XCUIElement, in app: XCUIApplication, longPress: Bool = false,
        required: Bool = false, nativeSubmenus: [String] = [], at offset: CGVector? = nil
    ) {
        let menu = "\(name) (\(mode))"
        guard onScreen(trigger, in: app) else {
            report.append("\(name): not reached")
            if required {
                problems.append("\(menu): its button isn’t on the screen")
                attachMenuShot(app, "\(name): no button")
            }
            return
        }
        let shown = MenuFitQAChecks.buttons(in: app)
        let before = Set(shown.map { MenuFitQAChecks.key($0.label, $0.frame) } + shown.map { "label:" + $0.label })
        if let offset {
            trigger.coordinate(withNormalizedOffset: .zero).withOffset(offset).tap()
        } else if longPress {
            trigger.press(forDuration: 1.2)
        } else {
            trigger.tap()
        }
        let card = MenuFitQAChecks.card(in: app)
        if card.waitForExistence(timeout: 2) {
            checkCard(name, in: app)
            let area = card.frame
            closeMenu(app, avoiding: area)
            // Gone by the time the tap is done: a card still in the tree after it would trap
            // VoiceOver (it's modal). Judged at once, then for at most 2 s more; not with an
            // expectation, which on the Menu's big tree polls only every second or so.
            if !cardGone(card, within: 2) {
                attachMenuShot(app, "\(name): still open after a tap outside")
                problems.append("\(menu): a tap outside didn’t close it, or it stayed in the accessibility tree")
                closeMenu(app, avoiding: area)
            }
        } else {
            checkSystemMenu(name, before: before, in: app, submenus: nativeSubmenus)
        }
        sleep(1)
    }

    /// The app's card, then each Autopilot-like row's own rows, and back.
    @MainActor
    private func checkCard(_ name: String, in app: XCUIApplication) {
        let menu = "\(name) (\(mode))"
        sleep(1)
        problems += menuFitProblems(in: app, menu: menu)
        attachMenuShot(app, "Menus › \(name) (\(mode))")
        let shown = MenuFitQAChecks.openCard(in: app)
        report.append(
            "\(name): the app’s card, \(shown?.rows.count ?? 0) rows, last “\(shown?.rows.last?.label ?? "?")”, "
                + (shown?.scrolls == true ? "SCROLLS" : "fits"))
        let submenus = app.buttons.matching(identifier: MenuFitQAChecks.submenuRowID)
        for index in 0..<submenus.count {
            let row = submenus.element(boundBy: index)
            let title = row.label
            row.tap()
            let back = app.buttons.matching(identifier: MenuFitQAChecks.backRowID).firstMatch
            guard back.waitForExistence(timeout: 3) else {
                problems.append("\(menu): \(title) didn’t open its rows")
                continue
            }
            sleep(1)
            problems += menuFitProblems(in: app, menu: "\(menu) › \(title)")
            attachMenuShot(app, "Menus › \(name) › \(title) (\(mode))")
            let inner = MenuFitQAChecks.openCard(in: app)
            report.append(
                "\(name) › \(title): the app’s card, \(inner?.rows.count ?? 0) rows (back included), last “\(inner?.rows.last?.label ?? "?")”, "
                    + (inner?.scrolls == true ? "SCROLLS" : "fits"))
            if back.label != "Back" { problems.append("\(menu) › \(title): the row back reads “\(back.label)”") }
            back.tap()
            if !app.buttons.matching(identifier: MenuFitQAChecks.submenuRowID).firstMatch.waitForExistence(timeout: 3) {
                problems.append("\(menu) › \(title): the row back didn’t go back")
            }
        }
    }

    /// A system menu: the rows that weren't on the screen before it opened. Its last row must be
    /// whole on the screen and tappable, after scrolling the menu if the system lets it.
    @MainActor
    private func checkSystemMenu(
        _ name: String, before: Set<String>, in app: XCUIApplication, submenus: [String]
    ) {
        let menu = "\(name) (\(mode))"
        sleep(1)
        var rows = newRows(before: before, in: app)
        guard !rows.isEmpty else {
            problems.append("\(menu): no menu opened")
            attachMenuShot(app, "\(name): no menu")
            return
        }
        attachMenuShot(app, "Menus › \(name) (\(mode))")
        let (last, scrolled) = reachLastRow(name, before: before, in: app)
        report.append(
            "\(name): a system menu, \(rows.count) rows showing, last “\(last ?? "?")”, "
                + (scrolled > 0 ? "reached after \(scrolled) scrolls" : "fits"))
        for title in submenus {
            let row = app.buttons.matching(NSPredicate(format: "label == %@", title)).allElementsBoundByIndex
                .first { onScreen($0, in: app) }
            guard let row else {
                report.append("\(name) › \(title): not reached")
                continue
            }
            row.tap()
            sleep(1)
            attachMenuShot(app, "Menus › \(name) › \(title) (\(mode))")
            let (inner, innerScrolls) = reachLastRow("\(name) › \(title)", before: before, in: app)
            report.append(
                "\(name) › \(title): a system menu, last “\(inner ?? "?")”, "
                    + (innerScrolls > 0 ? "reached after \(innerScrolls) scrolls" : "fits"))
        }
        rows = newRows(before: before, in: app)
        let area = rows.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        closeMenu(app, avoiding: area)
        if let any = rows.first {
            let still = app.buttons.matching(NSPredicate(format: "label == %@", any.label)).allElementsBoundByIndex
                .contains { $0.exists && $0.frame == any.frame }
            if still {
                problems.append("\(menu): a tap outside didn’t close it")
                closeMenu(app, avoiding: area)
            }
        }
    }

    /// Scrolls a system menu until its lowest row is whole and tappable, at most four times.
    /// Returns that row's label and how many scrolls it took; a problem if it's never reached.
    @MainActor
    private func reachLastRow(_ name: String, before: Set<String>, in app: XCUIApplication) -> (String?, Int) {
        let screen = app.frame
        for scrolls in 0...4 {
            let rows = newRows(before: before, in: app)
            guard let lowest = rows.max(by: { $0.frame.maxY < $1.frame.maxY }) else { break }
            let element = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", lowest.label)).allElementsBoundByIndex
                .first { $0.exists && abs($0.frame.minY - lowest.frame.minY) < 2 }
            if screen.contains(lowest.frame), element?.isHittable == true { return (lowest.label, scrolls) }
            guard scrolls < 4 else {
                problems.append(
                    "\(name) (\(mode)): its last row “\(lowest.label)” isn’t reachable (at \(lowest.frame), screen \(screen))"
                )
                attachMenuShot(app, "\(name): last row out of reach")
                return (lowest.label, scrolls)
            }
            // Swipe the menu's rows up from its middle row: a slow press-and-drag on a system
            // menu slides across its rows to pick one rather than scrolling it.
            let visible = rows.filter { screen.contains($0.frame) }.sorted { $0.frame.minY < $1.frame.minY }
            guard visible.count > 1 else { break }
            let middle = visible[visible.count / 2]
            let row = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", middle.label)).allElementsBoundByIndex
                .first { $0.exists && abs($0.frame.minY - middle.frame.minY) < 2 }
            guard let row else { break }
            row.swipeUp(velocity: .slow)
            sleep(1)
        }
        let rows = newRows(before: before, in: app)
        let label = rows.max(by: { $0.frame.maxY < $1.frame.maxY })?.label
        problems.append("\(name) (\(mode)): couldn’t reach its last row “\(label ?? "?")”")
        attachMenuShot(app, "\(name): last row out of reach")
        return (label, 4)
    }

    /// Whether `element` is on the screen to be tapped, judged by its frame: asking an element
    /// past the screen's edge whether it's hittable fails the test outright ("Activation point
    /// invalid", the All Meals time chip on a small iPhone).
    @MainActor
    private func onScreen(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        guard !frame.isEmpty, app.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return false }
        // Not under a pinned bar either (Open in Walmart): XCTest calls a button there hittable,
        // and a tap on it opens Walmart instead.
        guard frame.midY < pageBottom(in: app) else { return false }
        return element.isHittable
    }

    /// The lowest a tappable thing on the page sits: above the tab bar along the bottom and above
    /// Shop's Open in Walmart bar.
    @MainActor
    private func pageBottom(in app: XCUIApplication) -> CGFloat {
        var bottom = MenuFitQAChecks.bottom(in: app)
        let bar = app.buttons["Open in Walmart"].firstMatch
        if bar.exists, !bar.frame.isEmpty, bar.frame.minY > app.frame.midY { bottom = min(bottom, bar.frame.minY) }
        return bottom - 8
    }

    /// Where what's pinned over the top of the screen (a bar, the recipe page's tab picker and
    /// its fade) ends, when it lies over the middle of `frame`: a tap there lands on the bar.
    @MainActor
    private func coveringTop(_ frame: CGRect, in app: XCUIApplication) -> CGFloat? {
        let screen = app.frame
        let top = (FadeQAChecks.covers(app) ?? []).filter { $0.frame.midY < screen.midY }.map(\.frame.maxY).max()
        guard let top, frame.midY < top else { return nil }
        return top
    }

    /// The first of `elements` that rests between what's pinned over the top of the screen and
    /// what's pinned along its bottom, where a tap reaches it. `nil` when none does.
    @MainActor
    private func clearOfBars(_ elements: XCUIElementQuery, in app: XCUIApplication) -> XCUIElement? {
        let screen = app.frame
        let covers = FadeQAChecks.covers(app) ?? []
        let top = covers.filter { $0.frame.midY < screen.midY }.map(\.frame.maxY).max() ?? screen.minY
        let bottom = min(
            covers.filter { $0.frame.midY >= screen.midY }.map(\.frame.minY).min() ?? screen.maxY, pageBottom(in: app))
        return elements.allElementsBoundByIndex.first { element in
            guard element.exists else { return false }
            let frame = element.frame
            return !frame.isEmpty && frame.minY >= top && frame.maxY <= bottom
                && screen.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
    }

    /// Drags the page back toward its top, at most `times`, stopping as soon as `done` holds. Each
    /// drag waits for the app to go idle (about 5 s on these big trees), and drags made only out
    /// of habit ran the test with a week past its 10-minute allowance on a small iPhone and an
    /// iPad (build 124, once the Shop line's Pantry row added its own check).
    @MainActor
    private func scrollBack(_ app: XCUIApplication, upTo times: Int, until done: () -> Bool) {
        for _ in 0..<times where !done() { scrollBack(app) }
    }

    /// Whether Your Meals' first card shows whole, clear of the top: the Menu is back at its top.
    /// Not just any button of a card: three drags left only a card's bottom on the screen, its
    /// "Didn’t make" chip, and the recipe page check tapped that (build 124 matrix).
    @MainActor
    private func cardOnScreen(_ app: XCUIApplication) -> Bool {
        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MenuQAChecks.cardPrefix)).buttons.firstMatch
        guard onScreen(card, in: app) else { return false }
        let frame = card.frame
        return frame.minY > app.frame.minY + app.frame.height * 0.08 && frame.maxY <= pageBottom(in: app) + 8
    }

    /// Whether the card is out of the accessibility tree now, or within `seconds`.
    @MainActor
    private func cardGone(_ card: XCUIElement, within seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if !card.exists { return true }
            usleep(200_000)
        } while Date() < deadline
        return !card.exists
    }

    /// Pages Your Meals' cards sideways until `element` (on a card further along) is on the screen.
    @MainActor
    private func showInYourMeals(_ element: XCUIElement, in app: XCUIApplication) {
        let cards = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MenuQAChecks.cardPrefix))
        for _ in 0..<8 where !onScreen(element, in: app) {
            let card = cards.buttons.allElementsBoundByIndex.first { onScreen($0, in: app) }
            guard let card else { return }
            card.swipeLeft()
            sleep(1)
        }
    }

    /// The buttons on the screen now that weren't before the menu opened: its rows.
    @MainActor
    private func newRows(before: Set<String>, in app: XCUIApplication) -> [(label: String, frame: CGRect)] {
        let fresh = MenuFitQAChecks.buttons(in: app).filter {
            !$0.label.isEmpty && !before.contains(MenuFitQAChecks.key($0.label, $0.frame))
        }
        // A page button that only moved isn't a row: rows are the labels the screen didn't have
        // (the Shop's list shifts as a menu opens, and "Open Walmart" read as its last row).
        let unseen = fresh.filter { !before.contains("label:" + $0.label) }
        return unseen.isEmpty ? fresh : unseen
    }

    /// Closes the open menu with a tap away from it (`area`, where it's drawn).
    @MainActor
    private func closeMenu(_ app: XCUIApplication, avoiding area: CGRect) {
        let screen = app.frame
        let spots = [
            CGVector(dx: 0.06, dy: 0.5), CGVector(dx: 0.94, dy: 0.5), CGVector(dx: 0.5, dy: 0.12),
            CGVector(dx: 0.06, dy: 0.2),
        ]
        let spot =
            spots.first { vector in
                let point = CGPoint(x: screen.width * vector.dx, y: screen.height * vector.dy)
                return area.isNull || !area.insetBy(dx: -12, dy: -12).contains(point)
            } ?? spots[0]
        app.coordinate(withNormalizedOffset: spot).tap()
        sleep(1)
    }
}

extension QAOwnHousehold {
    /// Sets up another store beside Walmart, so a week can pick which it shops at: the first
    /// the API offers. False when it offers none (the local API may have only Walmart).
    func addStore() async -> Bool {
        for provider in ["instacart", "kroger"] {
            let added = try? await Self.call(
                "PUT", "households/\(householdID)/shopping/settings", token: token,
                body: ["provider": provider, "makeDefault": false])
            if added != nil { return true }
        }
        return false
    }

    /// A second person joins the household as a member, by an invitation's code.
    func addMember(name: String = "Hannah Kim") async throws {
        let subject = QAPeople.subject(name)
        let email = QAPeople.email(for: name)
        let invited = try await Self.call(
            "POST", "households/\(householdID)/invitations", token: token, body: ["email": email, "role": "member"])
        let code = try XCTUnwrap(invited["code"] as? String, "The invitation came back with no code")
        let login = try await Self.call(
            "POST", "auth/dev", token: nil, body: ["subject": subject, "displayName": name, "email": email])
        let theirs = try XCTUnwrap(login["accessToken"] as? String, "The second person got no token")
        _ = try await Self.call("POST", "invitations/accept", token: theirs, body: ["code": code])
    }

    /// An invitation nobody has taken up yet.
    func invite(email: String) async throws {
        _ = try await Self.call(
            "POST", "households/\(householdID)/invitations", token: token, body: ["email": email, "role": "member"])
    }
}
