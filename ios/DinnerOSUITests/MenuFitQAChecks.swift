import XCTest

/// Every menu in the app fits the screen: its first and last rows whole on the screen, above the
/// tab bar with room to spare, and where a finger can reach them without scrolling the menu
/// (Hark's build 123 review, rounds 8 and 9: Change Product's "Same As Another Item…" was cut off
/// above a small iPhone's tab bar, and the Menu's week menu hid Past Weeks and Companions below
/// the bottom of the screen with no sign it scrolled).
///
/// Two kinds of menu: the app's own opaque cards (`DSMenuPopover`, identified `dsMenu.card`), and
/// the system's (`Menu`, `.contextMenu`), which the system places and scrolls itself.
enum MenuFitQAChecks {
    /// The app's menu card (`DSMenuCard`).
    static let cardID = "dsMenu.card"
    /// A card row that opens more rows in the card's place, and the row back out of them.
    static let submenuRowID = "dsMenu.submenu"
    static let backRowID = "dsMenu.back"
    /// How far above the tab bar a row's bottom must stay.
    static let tabBarMargin: CGFloat = 4

    /// What's wrong with a menu row at `frame`: off the screen, low enough to touch the tab bar
    /// (`bottom`), or outside the part of the menu that shows (`viewport`, when it scrolls).
    static func problems(
        _ what: String, frame: CGRect?, screen: CGRect, bottom: CGFloat, viewport: CGRect?, menu: String
    ) -> [String] {
        guard let frame, !frame.isEmpty else { return ["\(menu): \(what) isn’t there"] }
        var problems: [String] = []
        if !screen.contains(frame) || frame.maxY > bottom - tabBarMargin {
            problems.append("\(menu): \(what) isn’t whole above the tab bar (row \(frame), tab bar top \(bottom))")
        }
        if let viewport, !viewport.insetBy(dx: -1, dy: -1).contains(frame) {
            problems.append("\(menu): \(what) is scrolled out of the menu (row \(frame), menu shows \(viewport))")
        }
        return problems
    }

    /// The lowest a menu's rows may go: the top of a tab bar along the bottom of the screen (an
    /// iPad's tabs are at the top, the Duo's cover screen has them in its side rail), else the
    /// screen's bottom.
    @MainActor
    static func bottom(in app: XCUIApplication) -> CGFloat {
        let screen = app.frame
        let tabBar = app.tabBars.firstMatch
        return tabBar.exists && tabBar.frame.minY > screen.midY ? tabBar.frame.minY : screen.maxY
    }

    /// The open menu card, if one is up.
    @MainActor
    static func card(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: cardID).firstMatch
    }

    /// The open card as drawn: its rows top to bottom, and the part of it that shows (its own
    /// scroll view when it scrolls).
    @MainActor
    static func openCard(in app: XCUIApplication) -> (rows: [any XCUIElementSnapshot], viewport: CGRect, scrolls: Bool)?
    {
        let card = card(in: app)
        guard card.exists, let snapshot = try? card.snapshot() else { return nil }
        var rows: [any XCUIElementSnapshot] = []
        var scrollFrames: [CGRect] = []
        func visit(_ node: any XCUIElementSnapshot) {
            if node.elementType == .button {
                rows.append(node)
                return
            }
            if node.elementType == .scrollView { scrollFrames.append(node.frame) }
            node.children.forEach(visit)
        }
        visit(snapshot)
        rows.sort { $0.frame.minY < $1.frame.minY }
        let viewport = scrollFrames.min { $0.height < $1.height } ?? snapshot.frame
        return (rows, viewport, !scrollFrames.isEmpty)
    }

    /// Whether `row` shows inside the open card (always, when no card is open).
    @MainActor
    static func reachable(_ row: XCUIElement, in app: XCUIApplication) -> Bool {
        guard row.exists, !row.frame.isEmpty, app.frame.contains(row.frame) else { return false }
        guard let card = openCard(in: app) else { return true }
        return card.viewport.insetBy(dx: -1, dy: -1).contains(row.frame)
    }

    /// Every button on the screen, by label and place, to tell a system menu's rows from what was
    /// there before it opened.
    @MainActor
    static func buttons(in app: XCUIApplication) -> [(label: String, frame: CGRect)] {
        guard let snapshot = try? app.snapshot() else { return [] }
        var found: [(String, CGRect)] = []
        func visit(_ node: any XCUIElementSnapshot) {
            if node.elementType == .button || node.elementType == .menuItem, !node.frame.isEmpty {
                found.append((node.label, node.frame))
            }
            node.children.forEach(visit)
        }
        visit(snapshot)
        return found
    }

    static func key(_ label: String, _ frame: CGRect) -> String {
        "\(label)|\(Int(frame.minX.rounded())),\(Int(frame.minY.rounded()))"
    }
}

extension XCTestCase {
    /// The open menu card fits: its first row, any `rows` named, and its last row all whole on
    /// the screen above the tab bar, and inside the card (no scrolling to reach them). Attaches
    /// a screenshot when it doesn't.
    @MainActor
    func assertMenuFits(
        in app: XCUIApplication, menu: String, rows extra: [(String, XCUIElement)] = [],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let problems = menuFitProblems(in: app, menu: menu, rows: extra)
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"), file: file, line: line)
    }

    /// What `assertMenuFits` finds wrong, for a test that gathers its problems.
    @MainActor
    func menuFitProblems(in app: XCUIApplication, menu: String, rows extra: [(String, XCUIElement)] = []) -> [String] {
        let screen = app.frame
        let bottom = MenuFitQAChecks.bottom(in: app)
        var problems: [String] = []
        guard let card = MenuFitQAChecks.openCard(in: app), let first = card.rows.first, let last = card.rows.last
        else {
            problems.append("\(menu): no menu card is open")
            attachMenuShot(app, "\(menu) didn’t open")
            return problems
        }
        let viewport: CGRect? = card.viewport
        problems += MenuFitQAChecks.problems(
            "its first row (\(first.label))", frame: first.frame, screen: screen, bottom: bottom, viewport: viewport,
            menu: menu)
        for (what, row) in extra {
            problems += MenuFitQAChecks.problems(
                what, frame: row.exists ? row.frame : nil, screen: screen, bottom: bottom, viewport: viewport,
                menu: menu)
        }
        problems += MenuFitQAChecks.problems(
            "its last row (\(last.label))", frame: last.frame, screen: screen, bottom: bottom, viewport: viewport,
            menu: menu)
        if !problems.isEmpty { attachMenuShot(app, "\(menu) doesn’t fit") }
        return problems
    }

    /// A screenshot kept beside the results, whatever happens.
    @MainActor
    func attachMenuShot(_ app: XCUIApplication, _ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}
