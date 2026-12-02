import XCTest

/// Checks on the Shop tab's rows.
enum ShopQAChecks {
    /// Rows whose Choose Product must stay beside the name on every device: the Lemon row's long
    /// note pushed it onto a line of its own on the iPhones and the Duo (Hark's review, build 121).
    static let besideNameRequired: Set<String> = ["Lemon"]

    /// The most lines a name or amount beside Choose Product may wrap to: "All-Purpose Flour /
    /// 2 Tbsp + 2 tsp" took 5 lines beside it on an iPhone SE (Hark's review, build 121).
    static let maxLinesBesideButton = 2

    /// Each Choose Product button on screen starts on its item's first line, beside the name, as
    /// in every other row, with the name and the amount beside it two lines at most each. A row
    /// whose text would need more puts the button on a line of its own under the text, which
    /// is fine except for the rows in `besideNameRequired`.
    @MainActor
    static func checkChooseProductBesideName(_ app: XCUIApplication, screen: String) -> [String] {
        let buttons = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Choose Product for '"))
        guard buttons.firstMatch.waitForExistence(timeout: 15) else {
            return ["\(screen): no Choose Product button to check"]
        }
        var problems: [String] = []
        // How far each button beside its name starts below the name's top: the same in every
        // row, so Choose Product doesn't sit higher in one row than the next (Hark's build 124
        // review, iPhone SE).
        var offsets: [(name: String, offset: CGFloat)] = []
        // And every button ends at the same x, a row's buttons under its text included: on an
        // iPhone SE "Ground Beef" had Choose Product at the left under its amount.
        var ends: [(name: String, maxX: CGFloat)] = []
        for button in buttons.allElementsBoundByIndex where button.isHittable {
            let name = String(button.label.dropFirst("Choose Product for ".count))
            let frame = button.frame
            ends.append((name, frame.maxX))
            // The row's text: the name alone, or the name with its amount and note read together.
            let named = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", name, name + ","))
                .allElementsBoundByIndex.map(\.frame)
            // The button on a line of its own, just under the row's text (at the row's trailing
            // edge, in the same column as the others, since build 124).
            let above = named.contains { $0.maxY <= frame.minY + 1 && frame.minY - $0.maxY < 40 }
            if above, !besideNameRequired.contains(name) { continue }
            let text =
                named
                .filter { $0.maxX <= frame.minX + 1 && $0.minY <= frame.maxY }
                .max { $0.minY < $1.minY }
            guard let text else {
                attachScreenshot(app, name: "\(screen): \(name) row")
                problems.append(
                    "\(screen): no text beside \(name)’s Choose Product button at \(frame.integral); "
                        + "named \(named.map { "\($0.integral)" })")
                continue
            }
            // On the name's line: the button starts no lower than a line under the name's top.
            if frame.minY > text.minY + 30 {
                problems.append(
                    "\(screen): \(name)’s Choose Product button is \(Int(frame.minY - text.minY)) points "
                        + "under the top of its text, not beside the name")
            }
            offsets.append((name, frame.minY - text.minY))
            problems += wrapProblems(app, name: name, nameFrame: text, button: frame, screen: screen)
        }
        if let high = offsets.min(by: { $0.offset < $1.offset }), let low = offsets.max(by: { $0.offset < $1.offset }),
            low.offset - high.offset > maxOffsetSpread
        {
            attachScreenshot(app, name: "\(screen): Choose Product out of line")
            problems.append(
                "\(screen): Choose Product sits \(Int(high.offset)) points below \(high.name)’s name but "
                    + "\(Int(low.offset)) below \(low.name)’s: not the same place in each row")
        }
        if let left = ends.min(by: { $0.maxX < $1.maxX }), let right = ends.max(by: { $0.maxX < $1.maxX }),
            right.maxX - left.maxX > maxOffsetSpread
        {
            attachScreenshot(app, name: "\(screen): Choose Product out of column")
            problems.append(
                "\(screen): \(left.name)’s Choose Product ends at x \(Int(left.maxX)) but \(right.name)’s at "
                    + "\(Int(right.maxX)): not in one column")
        }
        return problems
    }

    /// How much the buttons' places beside their names may differ, in points.
    static let maxOffsetSpread: CGFloat = 4

    /// The name and the amount under it, when they sit beside the button as texts of their
    /// own: each wraps to `maxLinesBesideButton` lines at most.
    @MainActor
    private static func wrapProblems(
        _ app: XCUIApplication, name: String, nameFrame: CGRect, button: CGRect, screen: String
    ) -> [String] {
        // The name alone (a phone row); a label read together with its notes is a wide row.
        let nameText = app.staticTexts.matching(NSPredicate(format: "label == %@", name))
            .allElementsBoundByIndex.map(\.frame)
            .first { abs($0.minX - nameFrame.minX) < 1 && abs($0.minY - nameFrame.minY) < 1 }
        guard let nameText else { return [] }
        var problems: [String] = []
        // Body text is about 22 points a line at the default size, the amount's about 20.
        let nameLines = lines(nameText.height, lineHeight: 22)
        if nameLines > maxLinesBesideButton {
            attachScreenshot(app, name: "\(screen): \(name) name wraps")
            problems.append(
                "\(screen): \(name)’s name wraps to \(nameLines) lines beside its Choose Product button")
        }
        let amount = app.staticTexts.allElementsBoundByIndex.map(\.frame).first {
            abs($0.minX - nameText.minX) < 1 && $0.minY >= nameText.maxY - 1 && $0.minY - nameText.maxY < 8
                && $0.maxX <= button.minX + 1
        }
        if let amount {
            let amountLines = lines(amount.height, lineHeight: 20)
            if amountLines > maxLinesBesideButton {
                attachScreenshot(app, name: "\(screen): \(name) amount wraps")
                problems.append(
                    "\(screen): \(name)’s amount wraps to \(amountLines) lines beside its Choose Product button")
            }
        }
        return problems
    }

    private static func lines(_ height: CGFloat, lineHeight: CGFloat) -> Int {
        max(1, Int((height / lineHeight).rounded()))
    }

    /// Send List rests whole in view as Shop opens, with no scrolling, clear of the week bar,
    /// the store's bar and the tab bar: under a store household's list Merrill couldn't find it
    /// (build 123).
    @MainActor
    static func checkSendListInView(_ app: XCUIApplication, screen: String) -> [String] {
        let sendList = app.buttons["SendList"].firstMatch
        guard sendList.waitForExistence(timeout: 15) else { return ["\(screen): no Send List on Shop"] }
        let frame = sendList.frame
        let bars = (FadeQAChecks.covers(app) ?? []).map(\.frame)
        let tabBar = app.tabBars.firstMatch
        let blocking = bars + (tabBar.exists && !tabBar.frame.isEmpty ? [tabBar.frame] : [])
        let nav = app.navigationBars.firstMatch
        let top = nav.exists && !nav.frame.isEmpty ? nav.frame.maxY : app.frame.minY
        if frame.isEmpty || !app.frame.contains(frame) || frame.minY < top - 1
            || blocking.contains(where: { $0.intersects(frame.insetBy(dx: 0, dy: 1)) }) || !sendList.isHittable
        {
            attachScreenshot(app, name: "\(screen): Send List not in view")
            return ["\(screen): Send List isn’t whole in view as Shop opens (at \(frame.integral))"]
        }
        return []
    }

    @MainActor
    private static func attachScreenshot(_ app: XCUIApplication, name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        XCTContext.runActivity(named: name) { $0.add(shot) }
    }
}
