import XCTest

/// Walks every tab and every screen one tap away, in light and dark, keeping a screenshot of
/// each and failing on what a person would trip over: a toolbar button with nothing on it, a
/// button with no name for VoiceOver, or a screen with no way back.
final class AppSweepQATests: XCTestCase {
    private var problems: [String] = []

    override func setUp() {
        continueAfterFailure = true
    }

    @MainActor func testSweepLight() throws { try sweep(dark: false) }
    @MainActor func testSweepDark() throws { try sweep(dark: true) }

    @MainActor
    private func sweep(dark: Bool) throws {
        let app = launchSignedIn(dark: dark)
        let mode = dark ? "dark" : "light"
        for tab in ["Menu", "Shop", "Pantry", "Household"] {
            let button = app.tabBars.buttons[tab].exists ? app.tabBars.buttons[tab] : app.buttons[tab].firstMatch
            guard button.waitForExistence(timeout: 5) else {
                problems.append("\(tab): tab missing")
                continue
            }
            button.tap()
            sleep(2)
            var opened = false
            for _ in 0..<5 where !opened {
                opened = button.isSelected || app.navigationBars[tab].exists || app.staticTexts[tab].exists
                if !opened { sleep(1) }
            }
            guard opened else {
                snap(app, "\(tab) didn’t open (\(mode))", unique: false)
                problems.append("\(tab): tapping the tab didn’t open it")
                continue
            }
            let tabShot = capture(app)
            keep(tabShot, "\(tab) (\(mode))")
            checkScreen(app, "\(tab) (\(mode))")
            // Send List near the top, in view as Shop opens, for a household with a store too.
            if tab == "Shop" { problems += ShopQAChecks.checkSendListInView(app, screen: "\(tab) (\(mode))") }
            if tab == "Pantry" { checkPantrySearch(app, mode: mode) }
            checkNothingMissing(app, tab: tab, mode: mode)
            visitRows(app, tab: tab, mode: mode)
            if let row = Self.rowsToShow[tab] { snapRow(app, row, tab: tab, mode: mode) }
            if tab == "Household" { checkVersion(app, mode: mode, tabShot: tabShot) }
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    /// A row on each of these tabs whose amount is checked in every config (Hark's build 121
    /// review, item 18): Butter's percentage and amount on Pantry, the Cream Sauce Base's flour on
    /// Shop. The sweep scrolls each up near the top of the screen; every config keeps the
    /// shot, so all have the same set.
    static let rowsToShow = ["Pantry": "Butter", "Shop": "All-Purpose Flour"]

    /// Brings `row` up near the top of the screen and keeps "Pantry › scrolled to Butter", in
    /// every config. Always scrolled, so the shot shows more of the list than the tab's own shot
    /// does, the iPads included, where the row was already in view and the two shots were the
    /// same (Hark's build 123 review, round 2, item 9).
    @MainActor
    private func snapRow(_ app: XCUIApplication, _ row: String, tab: String, mode: String) {
        let text = app.staticTexts[row].firstMatch
        if !Self.fullyInView(text, in: app) { reveal(text, in: app, maxSwipes: 12) }
        bringNearTop(text, in: app)
        // A short week's list can't lift its last row (the flour, on the upright iPad on Dec 13)
        // above 70%: then the row counts once its whole cell, amount included, is clear.
        guard text.exists, Self.fullyInView(text, in: app) || Self.rowWholeInView(text, in: app) else {
            problems.append("\(tab) (\(mode)): no \(row) row in view to show")
            return
        }
        let short = row.split(separator: " ").last.map(String.init) ?? row
        // The shot shows the row it's named for (Hark's build 123 review, round 12: two Pantry
        // shots read as swapped).
        let shot = capture(app)
        let name = "\(tab) › scrolled to \(short) (\(mode))"
        problems += Self.headerShowsNothingBehind(app, image: shot.image, tab: tab, screen: name)
        keep(shot, "\(tab) › scrolled to \(short) (\(mode))", showing: [row])
        if tab == "Shop" { checkListEnd(app, tab: tab, mode: mode) }
    }

    /// At the end of the list the fade rests between the last footer's lines, with no blank band
    /// above the bar: the Skipped Items footer was read whole and hid all three lines behind
    /// 100 points of nothing on the Duo (build 152's matrix, the Sunday the flour came last).
    /// Checked with no shot kept, so the published set doesn't change.
    @MainActor
    private func checkListEnd(_ app: XCUIApplication, tab: String, mode: String) {
        for _ in 0..<12 {
            let before = app.screenshot().pngRepresentation
            app.swipeUp()
            sleep(1)
            if app.screenshot().pngRepresentation == before { break }
        }
        sleep(1)
        guard let covers = FadeQAChecks.covers(app) else { return }
        problems += FadeQAChecks.solidBandProblems(covers, screen: "\(tab) at the end of the list (\(mode))")
    }

    /// With the list scrolled under it, the tab's header beside its title is one plain color:
    /// the bar material let the rows' text and photos show through, blurred (Hark's build 124
    /// review, Shop and Pantry on a large iPhone). Phones only: an iPad's bar holds the tabs.
    @MainActor
    static func headerShowsNothingBehind(_ app: XCUIApplication, image: QAShotImage?, tab: String, screen: String)
        -> [String]
    {
        guard UIDevice.current.userInterfaceIdiom != .pad, let image else { return [] }
        let nav = app.navigationBars.firstMatch
        let title = nav.staticTexts[tab].firstMatch
        guard nav.exists, title.exists, !title.frame.isEmpty else { return [] }
        // From past the bar's leading buttons (Pantry's Select) to just before the title.
        let before = nav.buttons.allElementsBoundByIndex.map(\.frame)
            .filter { !$0.isEmpty && $0.maxX < title.frame.minX }
        let leading = before.map(\.maxX).max() ?? nav.frame.minX
        let band = CGRect(
            x: leading + 8, y: title.frame.minY, width: title.frame.minX - 8 - (leading + 8),
            height: title.frame.height)
        guard band.width > 20 else { return [] }
        let range = QAShotCompare.brightnessRange(image, in: band)
        print("QA-INFO: \(screen) header beside the title at \(band.integral), brightness range \(range)")
        return range > maxHeaderRange
            ? ["\(screen): the list shows through the header beside the title (brightness range \(range))"] : []
    }

    /// The most a solid header's brightness may vary beside the title.
    static let maxHeaderRange = 8

    /// On a phone, Pantry's search field shows under the title as the tab opens, in light and
    /// dark (Hark's build 123 review, round 12: folded away on the Duo in dark mode). An iPad's
    /// search is a button in the bar.
    @MainActor
    private func checkPantrySearch(_ app: XCUIApplication, mode: String) {
        guard UIDevice.current.userInterfaceIdiom != .pad else { return }
        let search = app.searchFields.firstMatch
        let frame = search.exists ? search.frame : .zero
        if frame.isEmpty || !app.frame.contains(frame) || frame.height < 30 {
            problems.append("Pantry (\(mode)): the search field isn’t showing under the title (\(frame))")
        }
    }

    /// Drags the list until `element` sits a fifth of the way down the screen (or under the bars
    /// at the top, if they reach lower), as far as the list goes, coming back if a drag carries
    /// it past (the iPad in landscape once left Butter's name under the top bar). Then no row
    /// rests cut by the top bar: the first row in view starts whole under it.
    @MainActor
    private func bringNearTop(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 {
            guard element.exists else { return }
            let screen = app.frame
            let target = max(Self.topEdge(app), screen.minY + screen.height * 0.2) + 16
            let before = element.frame.minY
            let distance = before - target
            // Close enough: a short drag moves the list less than asked, and many of them only
            // creep (the iPad in landscape).
            guard abs(distance) > 24 else { break }
            MenuQAChecks.dragList(app, by: max(min(distance, screen.height * 0.4), -screen.height * 0.4))
            sleep(1)
            // The list is at its top or its end.
            if !element.exists || abs(element.frame.minY - before) < 2 { break }
        }
        // One move, down only: a row's last few points left under the bar show no text, and a
        // move up to hide the cut row cut the next one, and so on (the flour went up under the
        // iPad's week bar).
        let edge = Self.topEdge(app)
        let screen = app.frame
        guard
            let cut = app.cells.allElementsBoundByIndex.lazy.map(\.frame)
                .first(where: { !$0.isEmpty && $0.minY < edge - 2 && $0.maxY > edge + 12 && $0.maxY < screen.maxY })
        else { return }
        let down = cut.minY - (edge + 4)
        // A drag that short can land as a tap on the row: there and back instead.
        if abs(down) < 16 {
            MenuQAChecks.dragList(app, by: 60)
            sleep(1)
            MenuQAChecks.dragList(app, by: down - 60)
        } else {
            MenuQAChecks.dragList(app, by: max(down, -screen.height * 0.3))
        }
        sleep(1)
    }

    /// Where the list starts to show under what's pinned at the top: the bars the app reports,
    /// or the navigation bar, whichever reaches lower.
    @MainActor
    private static func topEdge(_ app: XCUIApplication) -> CGFloat {
        let screen = app.frame
        let bars = (FadeQAChecks.covers(app) ?? []).filter { $0.frame.midY < screen.midY }.map(\.frame.maxY)
        let nav = app.navigationBars.firstMatch
        let navBottom = nav.exists && !nav.frame.isEmpty ? nav.frame.maxY : screen.minY
        return max(bars.max() ?? screen.minY, navBottom)
    }

    /// Whether `element` rests whole on the screen, clear of the bars and fades the app reports
    /// and the tab bar.
    @MainActor
    private static func wholeInView(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists, !element.frame.isEmpty else { return false }
        let frame = element.frame
        let screen = app.frame
        let covers = (FadeQAChecks.covers(app) ?? []).map(\.frame)
        let tabBar = app.tabBars.firstMatch
        let blocking = covers + (tabBar.exists && !tabBar.frame.isEmpty ? [tabBar.frame] : [])
        return screen.contains(frame) && frame.minY > topEdge(app) - 1
            && !blocking.contains { $0.intersects(frame.insetBy(dx: 0, dy: 1)) }
    }

    /// Whether the list row holding `text` rests whole on the screen, its amount lines included,
    /// clear of the bars and fades.
    @MainActor
    private static func rowWholeInView(_ text: XCUIElement, in app: XCUIApplication) -> Bool {
        guard text.exists, !text.frame.isEmpty else { return false }
        let frame = text.frame
        guard let row = app.cells.allElementsBoundByIndex.first(where: { $0.frame.contains(frame) }) else {
            return false
        }
        return wholeInView(row, in: app)
    }

    /// Whether `element` sits in the top 70% of the screen, clear of a pinned bottom bar and the
    /// tab bar, with room under it for its amount lines.
    @MainActor
    private static func fullyInView(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        let screen = app.frame
        return !frame.isEmpty && frame.minY > screen.minY + screen.height * 0.08
            && frame.maxY < screen.minY + screen.height * 0.7
    }

    /// Build 123 (Hark: "this cannot happen again"): content that should be there and isn't. On
    /// Menu, every meal card shows its stars (a meal still ahead included, Merrill, Nov 23), the
    /// add-ons the subtitle counts have their cards, the cards line up with no empty band under
    /// them, and "Didn't make it?" sits on the left; on Menu, a recipe
    /// page, Shop and Pantry, nothing is still loading after 10 seconds (`MenuQAChecks`).
    @MainActor
    private func checkNothingMissing(_ app: XCUIApplication, tab: String, mode: String) {
        let screen = "\(tab) (\(mode))"
        switch tab {
        case "Menu":
            problems += MenuQAChecks.checkMealCardRatingRows(app, screen: screen)
            problems += MenuQAChecks.checkAddOnCards(app, screen: screen)
            problems += MenuQAChecks.checkNoBlankBandUnderMeals(app, screen: screen)
            problems += MenuQAChecks.checkMealCardsLineUp(app, screen: screen)
            problems += MenuQAChecks.checkLoaded(app, screen: screen)
            problems += MenuQAChecks.checkMealCountMatchesCards(app, screen: screen)
            problems += MenuQAChecks.checkSuggestedCardWidths(app, screen: screen)
            problems += MenuQAChecks.checkNewToYouHasNoMadeMeal(app, screen: screen)
            // The test household's add-on is made with its dinner (scripts/qa-starter-library.sh
            // menu): both say Made.
            problems += MenuMadeQAChecks.check(app, screen: screen)
            checkRecipePageLoaded(app, mode: mode)
        case "Shop", "Pantry":
            problems += MenuQAChecks.checkLoaded(app, screen: screen)
        default:
            break
        }
    }

    /// Household's last line names the build as TestFlight numbers it ("Version 1.1.0 (124)"), the
    /// number the matrix built with (BUILD_NUMBER), so a screenshot can be matched to a phone. It's
    /// a button that copies itself, read as "Version 1.1.0, build 124" (VersionAndBetaQATests).
    ///
    /// Every config has a shot with it in view (Hark's build 123 review, round 12: the SE had
    /// none): "Household › Version" scrolled to it, or, where Household fits on the screen, the
    /// Household shot itself, checked to show it whole (the publisher's SHOWN_IN).
    @MainActor
    private func checkVersion(_ app: XCUIApplication, mode: String, tabShot: QAShot) {
        let build = ProcessInfo.processInfo.environment["QA_BUILD_NUMBER"] ?? ""
        let version = app.buttons["household.version"].firstMatch
        let inTabShot = Self.wholeInView(version, in: app)
        if !inTabShot {
            reveal(version, in: app, maxSwipes: 12)
            bringWhole(version, in: app)
        }
        guard version.waitForExistence(timeout: 5) else {
            problems.append("Household (\(mode)): no version line")
            return
        }
        if inTabShot {
            print("QA-SKIP: “Household › Version (\(mode))” left out: the Household shot shows it whole")
            if !tabShot.onScreen.contains(where: { $0.hasPrefix("Version ") }) {
                problems.append("Household (\(mode)): the shot doesn’t show the version line")
            }
        } else if Self.wholeInView(version, in: app) {
            keep(capture(app), "Household › Version (\(mode))", showing: ["Version "])
        } else {
            let covers = (FadeQAChecks.covers(app) ?? []).map(\.frame)
            problems.append(
                "Household (\(mode)): the version line won’t come into view: \(version.frame), covers \(covers)")
        }
        // The marketing version too, from VERSION (scripts/version.py), so a build can't go out
        // saying the version that's already live (Hark, build 123).
        let marketing = ProcessInfo.processInfo.environment["QA_MARKETING_VERSION"] ?? ""
        let want = "Version \(marketing), build \(build)"
        if build.isEmpty || marketing.isEmpty || version.label != want {
            problems.append("Household (\(mode)): reads “\(version.label)”, want “\(want)”")
        }
    }

    /// Opens the first planned meal's recipe page from Your Meals, checks it loaded, and comes
    /// back to the Menu.
    @MainActor
    private func checkRecipePageLoaded(_ app: XCUIApplication, mode: String) {
        let cards = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MenuQAChecks.cardPrefix))
        let open = cards.buttons.firstMatch
        guard open.exists, open.isHittable else {
            problems.append("Menu (\(mode)): no meal card to open a recipe page from")
            return
        }
        let name = open.label.components(separatedBy: ",").first ?? open.label
        open.tap()
        sleep(1)
        problems += MenuQAChecks.checkLoaded(app, screen: "Recipe page › \(name) (\(mode))")
        backButton(app).tap()
        sleep(1)
    }

    /// Opens each row on the screen that leads somewhere, checks it, and comes back.
    @MainActor
    private func visitRows(_ app: XCUIApplication, tab: String, mode: String) {
        let rows = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch.cells : app.cells
        let count = min(rows.count, 25)
        var seen = Set<String>()
        let screen = app.frame
        for index in 0..<count {
            // A snapshot rather than the live row: the list can change while the sweep walks it
            // (a row loads in, or coming back re-renders it), and asking a vanished row for its
            // label fails the test. A snapshot just throws, and the row is skipped.
            guard let row = try? rows.element(boundBy: index).snapshot() else { continue }
            let center = CGPoint(x: row.frame.midX, y: row.frame.midY)
            guard !row.frame.isEmpty, screen.insetBy(dx: 0, dy: screen.height * 0.1).contains(center) else { continue }
            let firstText = row.children.first { $0.elementType == .staticText }?.label ?? ""
            let label = row.label.isEmpty ? firstText : row.label
            guard !label.isEmpty, seen.insert(label).inserted else { continue }
            // Rows that act right away (sign out, delete) aren't part of a sweep.
            let lower = label.lowercased()
            // Nor are ones that hand off to a store or another app.
            if ["sign out", "delete", "leave", "remove", "reset", "walmart", "instacart", "open in"]
                .contains(where: lower.contains)
            {
                continue
            }
            let before = app.navigationBars.firstMatch.identifier
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: center.x, dy: center.y)).tap()
            sleep(1)
            let name = "\(tab) › \(label) (\(mode))"
            // A full-screen cover hides the tab bar without a new bar title or sheet.
            let tabBarCovered = !app.buttons[tab].firstMatch.isHittable
            let opened = app.navigationBars.firstMatch.identifier != before || app.sheets.count > 0 || tabBarCovered
            if opened {
                snap(app, name)
                checkScreen(app, name)
                goBack(app, name)
                // Back on the tab, or the rest of this sweep would be checking the wrong screen.
                if !app.tabBars.firstMatch.waitForExistence(timeout: 3) && !app.buttons[tab].firstMatch.isHittable {
                    problems.append("\(name): no way back to \(tab)")
                    app.terminate()
                    _ = launchSignedIn(dark: mode == "dark")
                    app.buttons[tab].firstMatch.tap()
                    return
                }
            }
        }
    }

    @MainActor
    private func checkScreen(_ app: XCUIApplication, _ name: String) {
        let screen = app.frame
        // On screen, without asking XCTest whether it can be tapped: that throws for the
        // off-screen items of a lazy row.
        func shown(_ element: XCUIElement) -> Bool {
            // Gone since the list was taken (a toast going away): nothing to check.
            guard element.exists else { return false }
            let frame = element.frame
            return !frame.isEmpty && screen.intersects(frame)
        }
        func blank(_ element: XCUIElement) -> Bool {
            element.label.trimmingCharacters(in: .whitespaces).isEmpty
        }
        for bar in app.navigationBars.allElementsBoundByIndex {
            for button in bar.buttons.allElementsBoundByIndex where shown(button) && blank(button) {
                problems.append("\(name): a toolbar button has no label (blank slot?)")
            }
        }
        // A menu's button is an empty wrapper around its label, so its name sits on the text or
        // icon inside it. VoiceOver reads that one.
        func namedInside(_ element: XCUIElement) -> Bool {
            element.descendants(matching: .any).allElementsBoundByIndex.contains { !blank($0) }
        }
        let unnamed = app.buttons.allElementsBoundByIndex.filter {
            shown($0) && blank($0) && $0.identifier.isEmpty && !namedInside($0)
        }
        if !unnamed.isEmpty {
            let places = unnamed.map {
                "at \(Int($0.frame.midX)),\(Int($0.frame.midY)) size \(Int($0.frame.width))x\(Int($0.frame.height))"
            }
            problems.append("\(name): \(unnamed.count) button(s) with no name, \(places.joined(separator: "; "))")
        }
    }

    @MainActor
    private func goBack(_ app: XCUIApplication, _ name: String) {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        for title in ["Cancel", "Done", "Close"] where app.buttons[title].firstMatch.isHittable {
            app.buttons[title].firstMatch.tap()
            sleep(1)
            return
        }
        if back.exists, back.isHittable {
            back.tap()
            sleep(1)
        } else {
            pullDown(app)
            sleep(1)
            if app.navigationBars.count > 1 { problems.append("\(name): no way back") }
        }
    }
}
