import XCTest

/// "Put the Groceries Away" moves to the next item the moment an answer is tapped (Merrill,
/// build 123 on 1.0: each Done took about 30 seconds, grayed out, while the save and a pantry
/// reload ran). The app is launched with every put-away save held 5 seconds
/// (`QA_PREP_SAVE_DELAY_SECONDS`, Debug builds only), so a checklist that waited on the network
/// would take 5 seconds a step; each step must show the next item within a second. The answers
/// still all reach the server after the sheet is closed.
final class PrepPutAwayQATests: XCTestCase {
    /// How long each save is held.
    static let saveDelay: TimeInterval = 5
    /// The longest a step may take, from the tap to the next item on screen, by the app's clock.
    static let stepLimit: TimeInterval = 1
    /// The same, by XCTest's clock, which adds 1.5 to 3.75 seconds of its own to each tap and
    /// wait (measured on a bag change, which never touches the network). Under the 5 seconds
    /// each save is held, so a sheet that waited on a save still fails.
    static let xctestLimit: TimeInterval = 4.5

    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    @MainActor
    func testEachAnswerShowsTheNextItemAtOnce() throws {
        let meats = [
            ("Ground Pork", "Sesame Pork Bowls", "Asian"),
            ("Ground Beef", "Beef Tacos", "Mexican"),
            ("Chicken Thighs", "Chicken Tikka Masala", "Indian"),
            ("Ground Turkey", "Turkey Chili", "American"),
            ("Salmon Fillets", "Teriyaki Salmon", "Japanese"),
        ]
        let own = try ownHousehold("putaway") { own in
            try await own.shopAtWalmart()
            for (meat, recipe, cuisine) in meats {
                let id = try await own.addRecipe(
                    recipe, ingredients: [(meat, "10", "oz"), ("Jasmine rice", "1", "cup")],
                    steps: ["Cook the \(meat.lowercased()).", "Serve it over the rice."], cuisine: cuisine)
                try await own.plan(id, weeksAhead: 0)
            }
            let items = try await own.groceryItems(weeksAhead: 0)
            for (index, meat) in meats.map(\.0).enumerated() {
                let key = try XCTUnwrap(
                    items.first { $0.name.caseInsensitiveCompare(meat) == .orderedSame }?.key, "No \(meat) to buy")
                // A 2 lb pack for a 10 oz dinner: plenty left to put away.
                try await own.chooseWalmartProduct(
                    key: key, productID: "90000031\(index)", name: meat, size: "32", unit: "oz")
            }
            try await own.sendToWalmart(weeksAhead: 0)
        }
        let app = launchSignedIn(
            as: own, environment: ["QA_PREP_SAVE_DELAY_SECONDS": String(Int(Self.saveDelay))])
        app.buttons["Shop"].firstMatch.tap()

        let start = app.buttons["Start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 30), "No Put the Groceries Away on Shop")
        if !start.isHittable { app.swipeUp() }
        start.tap()

        let first = Self.counter(app, item: 1)
        XCTAssertTrue(first.waitForExistence(timeout: 10), "The checklist didn’t open on its first item")
        let total = try XCTUnwrap(Self.total(in: first.label), "No item count in “\(first.label)”")
        XCTAssertGreaterThanOrEqual(total, 4, "Only \(total) items to put away; the test needs 4 or more")

        var steps: [String] = []
        var slow: [String] = []
        var skippedName: String?
        var layout: [String] = []
        /// The bag count the test changed on item 2, said on the summary's shot so its count adds
        /// up (Hark's build 136 review: "9 bags" read wrong against five shots of Freeze 2 Bags).
        var bagChange: String?
        for item in 1...total {
            let shot = capture(app)
            keep(shot, "Put away › item \(item) of \(total) (\(mode))")
            // The main button is the app's green with a readable label, in both modes, never the
            // system blue (Hark's build 123 review, round 12: white on blue read 3.4:1).
            if let image = shot.image {
                let primary = Self.primaryButton(app)
                let contrast = Self.labelContrast(in: primary.frame, of: image)
                print(
                    "QA-INFO: put away, item \(item) “\(primary.label)” label contrast \(String(format: "%.2f", contrast)):1"
                )
                XCTAssertGreaterThanOrEqual(
                    contrast, 4.5, "Item \(item)’s “\(primary.label)” label reads \(String(format: "%.2f", contrast)):1"
                )
                let fill = Self.fill(in: primary.frame, of: image)
                XCTAssertFalse(
                    Self.isSystemBlue(fill), "Item \(item)’s “\(primary.label)” is blue (\(fill)), not the app’s green")
            }
            // Nothing in the sheet rests part way under its bar, and the pack's leftover shows
            // above it (Hark's build 123 review, round 12: "Write on Each Bag" half under the bar,
            // the 2 oz left over below it). Judged against the sheet's own bar: the screen-wide
            // check also sees the fades of the Shop screen behind the sheet.
            layout += Self.barProblems(app, screen: "Put away item \(item)")
            // Each kind of answer once: freeze the suggestion, freeze one more bag, skip.
            let action: String
            let button: XCUIElement
            if item == 3 {
                action = "Skip This One"
                button = app.buttons["Skip This One"].firstMatch
                skippedName = Self.itemName(app)
            } else {
                if item == 2 {
                    // A bag more, or a bag fewer when the card is at its most. The time this
                    // round trip takes is XCTest's own overhead: nothing here touches the network.
                    let add = app.buttons["Add a bag"].firstMatch
                    let remove = app.buttons["Remove a bag"].firstMatch
                    let change = add.exists && add.isEnabled ? add : remove
                    if change.exists, change.isEnabled {
                        let before = Self.primaryButton(app).label
                        let started = Date()
                        change.tap()
                        let changed = NSPredicate(format: "label != %@", before)
                        _ = XCTWaiter.wait(
                            for: [XCTNSPredicateExpectation(predicate: changed, object: Self.primaryButton(app))],
                            timeout: 5)
                        let overhead = String(format: "%.2f", Date().timeIntervalSince(started))
                        print("QA-INFO: put away, “\(change.label)” (no network) took \(overhead) s by XCTest’s clock")
                        // The changed count, captured: the summary's bag total counts it.
                        let changedTo = Self.primaryButton(app).label
                        bagChange = "item 2 changed from \(before) to \(changedTo)"
                        keep(capture(app), "Put away › bag count changed (\(change.label), now \(changedTo)) (\(mode))")
                    }
                }
                button = Self.primaryButton(app)
                action = button.label
            }
            XCTAssertTrue(button.exists, "No “\(action)” on item \(item)")
            let next =
                item < total
                ? Self.counter(app, item: item + 1)
                : app.staticTexts[skippedName == nil ? "All Put Away" : "Done for Now"].firstMatch
            let tapped = Date()
            button.tap()
            let shown = next.waitForExistence(timeout: Self.saveDelay * 3)
            let seconds = Date().timeIntervalSince(tapped)
            XCTAssertTrue(shown, "After “\(action)” on item \(item), the next step never showed")
            // The app's own clock, from the tap to the next item on screen (a QA marker).
            let marker = app.descendants(matching: .any)
                .matching(identifier: "prep.step")
                .matching(NSPredicate(format: "label BEGINSWITH %@", "step \(item):"))
                .firstMatch
            XCTAssertTrue(marker.waitForExistence(timeout: 5), "The app didn’t time step \(item)")
            let milliseconds = Self.milliseconds(in: marker.label) ?? Int.max
            let step =
                "item \(item) “\(action)”: \(milliseconds) ms in the app, "
                + "\(String(format: "%.2f", seconds)) s by XCTest’s clock"
            steps.append(step)
            print("QA-INFO: put away, \(step)")
            // Over a second in the app is slow. By XCTest's clock, which adds its own second or
            // so to every tap, a sheet that waited on the held save would take 5 seconds or more.
            if Double(milliseconds) / 1000 > Self.stepLimit || seconds >= Self.xctestLimit { slow.append(step) }
        }
        print("QA-INFO: put away step times (saves held \(Int(Self.saveDelay)) s): \(steps.joined(separator: "; "))")
        XCTAssertTrue(slow.isEmpty, "Steps over \(Self.stepLimit) s: \(slow.joined(separator: "; "))")

        XCTAssertTrue(layout.isEmpty, layout.joined(separator: "\n"))

        // The summary reads the answers while the saves are still on their way: the skipped
        // item by name, and the way back to it.
        let skipped = try XCTUnwrap(skippedName, "No item was skipped")
        XCTAssertTrue(
            app.staticTexts["You skipped \(skipped)."].exists, "The summary doesn’t say \(skipped) was skipped")
        let goBack = app.buttons["Go Back to \(skipped)"].firstMatch
        XCTAssertTrue(goBack.exists, "The summary doesn’t offer to go back to \(skipped)")
        assertOneWayOut(app, screen: "the summary with a skipped item")
        goBack.tap()
        XCTAssertTrue(Self.counter(app, item: 3).waitForExistence(timeout: 5), "Go Back didn’t show the skipped item")
        XCTAssertEqual(Self.itemName(app), skipped, "Go Back didn’t show \(skipped)")
        Self.primaryButton(app).tap()

        // Everything put away: said once, no Go Back, one way out.
        XCTAssertTrue(
            app.staticTexts["All Put Away"].waitForExistence(timeout: 5), "No All Put Away after the last item")
        XCTAssertFalse(
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Go Back'")).firstMatch.exists,
            "The summary offers Go Back with nothing skipped")
        XCTAssertFalse(
            app.staticTexts["Everything’s put away."].exists,
            "The summary says “put away” twice, in the title and under it")
        // Where it all went, in one line (Hark's build 124 review: the screen was nearly empty).
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label MATCHES %@", "^\\d+ (bag|bags|item|items) in the (freezer|fridge).*\\.$")
            ).firstMatch.exists,
            "The summary doesn’t say where things went (“3 bags in the freezer, …”)")
        assertOneWayOut(app, screen: "the summary")
        keep(
            capture(app),
            "Put away › all put away" + (bagChange.map { " (\($0))" } ?? "") + " (\(mode))")

        // Closing the sheet doesn't stop the saves: every answer reaches the server.
        app.navigationBars.buttons["Done"].firstMatch.tap()
        // Every item in the order is put away, so Shop no longer asks "Did You Order These?",
        // at once, while the saves are still on their way (Hark's build 123 review, round 12).
        XCTAssertTrue(app.buttons["Shop"].firstMatch.waitForExistence(timeout: 5), "The sheet didn’t close")
        XCTAssertFalse(
            app.staticTexts["Did You Order These?"].exists || app.buttons["Review Order"].exists,
            "Shop still asks “Did You Order These?” right after everything was put away")
        let pending = try waitForSaves(own, items: total, timeout: Self.saveDelay * Double(total + 1) + 30)
        XCTAssertEqual(pending, 0, "\(pending) answers never reached the server after the sheet closed")
        // Nothing left to put away, so Shop no longer offers it, and still doesn't ask about the
        // order once the server has the answers.
        XCTAssertFalse(app.buttons["Start"].exists, "Shop still offers to put the groceries away")
        XCTAssertFalse(
            app.staticTexts["Did You Order These?"].exists || app.buttons["Review Order"].exists,
            "Shop asks “Did You Order These?” after everything was put away")
        XCTAssertFalse(
            app.buttons["Did You Order These?"].exists, "Shop’s bar asks “Did You Order These?” after the put-away")
        assertChooseStackedOverNote(app)
        keep(capture(app), "Put away › Shop after the saves (\(mode))")
        app.terminate()
    }

    /// After putting one pack away and skipping the other, "Did You Order These?" asks only
    /// about the skipped one: the put-away pack is already in the pantry, and listing it again
    /// would add it twice (Hark's build 123 review, round 12).
    @MainActor
    func testTheOrderReviewLeavesOutWhatWasPutAway() throws {
        let meats = [("Ground Pork", "Sesame Pork Bowls", "Asian"), ("Ground Beef", "Beef Tacos", "Mexican")]
        let own = try ownHousehold("putawayreview") { own in
            try await own.shopAtWalmart()
            for (meat, recipe, cuisine) in meats {
                let id = try await own.addRecipe(
                    recipe, ingredients: [(meat, "10", "oz")],
                    steps: ["Cook the \(meat.lowercased()).", "Serve it."], cuisine: cuisine)
                try await own.plan(id, weeksAhead: 0)
            }
            let items = try await own.groceryItems(weeksAhead: 0)
            for (index, meat) in meats.map(\.0).enumerated() {
                let key = try XCTUnwrap(
                    items.first { $0.name.caseInsensitiveCompare(meat) == .orderedSame }?.key, "No \(meat) to buy")
                try await own.chooseWalmartProduct(
                    key: key, productID: "90000032\(index)", name: meat, size: "32", unit: "oz")
            }
            try await own.sendToWalmart(weeksAhead: 0)
        }
        let app = launchSignedIn(as: own)
        app.buttons["Shop"].firstMatch.tap()
        let start = app.buttons["Start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 30), "No Put the Groceries Away on Shop")
        if !start.isHittable { app.swipeUp() }
        start.tap()
        XCTAssertTrue(Self.counter(app, item: 1).waitForExistence(timeout: 10), "The checklist didn’t open")

        // Put the first away, skip the second.
        let putAway = try XCTUnwrap(Self.itemName(app), "No item name on the first card")
        Self.primaryButton(app).tap()
        XCTAssertTrue(Self.counter(app, item: 2).waitForExistence(timeout: 5), "No second item")
        let skipped = try XCTUnwrap(Self.itemName(app), "No item name on the second card")
        app.buttons["Skip This One"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Done for Now"].waitForExistence(timeout: 5), "No summary after the skip")
        app.navigationBars.buttons["Done"].firstMatch.tap()

        // Shop asks about the skipped one only.
        let recipeOf = Dictionary(uniqueKeysWithValues: meats.map { ($0.0, $0.1) })
        let review = app.buttons["Review Order"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 10), "Shop doesn’t ask about the skipped \(skipped)")
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '1 item went to'")).firstMatch.exists,
            "Shop’s order card doesn’t count just the skipped item")
        if !review.isHittable { app.swipeUp() }
        review.tap()
        let title = app.navigationBars["Did You Order These?"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), "Review Order didn’t open")
        let listed = app.descendants(matching: .any)
        XCTAssertTrue(
            listed.matching(NSPredicate(format: "label CONTAINS %@", recipeOf[skipped] ?? skipped)).firstMatch.exists,
            "The review doesn’t list the skipped \(skipped)")
        XCTAssertFalse(
            listed.matching(NSPredicate(format: "label CONTAINS %@", recipeOf[putAway] ?? putAway)).firstMatch.exists,
            "The review lists \(putAway), which was put away")
        // One item: "I Ordered It", not "Ordered All 1" (Hark's build 124 review).
        XCTAssertTrue(app.buttons["I Ordered It"].exists, "The review’s button for one item isn’t “I Ordered It”")
        XCTAssertFalse(app.buttons["Ordered All 1"].exists, "The review’s button says “Ordered All 1”")
        keep(capture(app), "Put away › Did You Order These? after one is put away (\(mode))")
        app.buttons["Not Yet"].firstMatch.tap()
        app.terminate()
    }

    /// The sheet's one way out is the bar's Done: no Close button beside it.
    @MainActor
    func assertOneWayOut(_ app: XCUIApplication, screen: String) {
        XCTAssertTrue(app.navigationBars.buttons["Done"].firstMatch.exists, "No Done on \(screen)")
        XCTAssertFalse(app.buttons["Close"].exists, "Both Done and Close on \(screen)")
    }

    /// The meats the test puts away.
    static let meatNames = ["Ground Pork", "Ground Beef", "Chicken Thighs", "Ground Turkey", "Salmon Fillets"]

    /// The card's item name: the first thing under the progress line that starts with one of
    /// the meats (the header reads as one element, "Ground Beef, 32 oz pack, ...").
    @MainActor
    static func itemName(_ app: XCUIApplication) -> String? {
        let counter = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Item '"))
            .firstMatch
        guard counter.exists else { return nil }
        let top = counter.frame.maxY
        let predicate = NSCompoundPredicate(
            orPredicateWithSubpredicates: meatNames.map { NSPredicate(format: "label BEGINSWITH %@", $0) })
        let found = app.descendants(matching: .any).matching(predicate).allElementsBoundByIndex
            .filter { $0.exists && $0.frame.minY >= top }
            .min { $0.frame.minY < $1.frame.minY }
        guard let found else { return nil }
        return meatNames.first { found.label.hasPrefix($0) }
    }

    /// The sheet's bar: its top edge, the main button's top less the bar's 16 point padding.
    @MainActor
    static func barTop(_ app: XCUIApplication) -> CGFloat {
        primaryButton(app).frame.minY - 16
    }

    /// Text, buttons and the bag cards in the sheet (the main button's width) that the bar cuts
    /// across, and a leftover line that isn't wholly above the bar.
    @MainActor
    static func barProblems(_ app: XCUIApplication, screen: String) -> [String] {
        let primary = primaryButton(app).frame
        let top = barTop(app)
        guard let root = try? app.snapshot() else { return ["\(screen): no snapshot"] }
        var problems: [String] = []
        var stack = [root]
        while let element = stack.popLast() {
            stack.append(contentsOf: element.children)
            let frame = element.frame
            let label = element.label.trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty, frame.height > 0, frame.height < 240,
                frame.midX > primary.minX, frame.midX < primary.maxX,
                [.staticText, .button, .other].contains(element.elementType)
            else { continue }
            if frame.minY < top - 1, frame.maxY > top + 1 {
                problems.append(
                    "\(screen): “\(label)” is cut by the bar at y \(Int(top)) (\(Int(frame.minY))–\(Int(frame.maxY)))")
            }
            if label.contains(" left over."), frame.maxY > top + 1 {
                problems.append(
                    "\(screen): “\(label)” isn’t above the bar (ends at y \(Int(frame.maxY)), bar at \(Int(top)))")
            }
        }
        return problems
    }

    /// The button's fill: the commonest color inside it, its rounded ends left out.
    static func fill(in frame: CGRect, of image: QAShotImage) -> (r: Int, g: Int, b: Int) {
        let pixels = pixels(in: frame, of: image)
        var counts: [Int: Int] = [:]
        for p in pixels { counts[(p.r / 8) << 10 | (p.g / 8) << 5 | (p.b / 8), default: 0] += 1 }
        guard let key = counts.max(by: { $0.value < $1.value })?.key else { return (0, 0, 0) }
        let match = pixels.filter { ($0.r / 8) << 10 | ($0.g / 8) << 5 | ($0.b / 8) == key }
        let n = max(match.count, 1)
        return (
            match.reduce(0) { $0 + $1.r } / n, match.reduce(0) { $0 + $1.g } / n, match.reduce(0) { $0 + $1.b } / n
        )
    }

    /// iOS's system blue, light (#0088FF) or dark (#0091FF): blue well over red and green.
    static func isSystemBlue(_ color: (r: Int, g: Int, b: Int)) -> Bool {
        color.b > 200 && color.r < 60 && color.g > 100 && color.g < 180
    }

    /// The WCAG contrast between the button's fill and the label color furthest from it.
    static func labelContrast(in frame: CGRect, of image: QAShotImage) -> Double {
        let fill = fill(in: frame, of: image)
        let base = luminance(fill)
        let best = pixels(in: frame, of: image).map { luminance($0) }.max { ratio($0, base) < ratio($1, base) }
        return best.map { ratio($0, base) } ?? 0
    }

    private static func pixels(in frame: CGRect, of image: QAShotImage) -> [(r: Int, g: Int, b: Int)] {
        let box = frame.insetBy(dx: frame.height / 2, dy: 4).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !box.isNull, box.width >= 1, box.height >= 1 else { return [] }
        var out: [(r: Int, g: Int, b: Int)] = []
        for y in Int(box.minY)..<Int(box.maxY) {
            for x in Int(box.minX)..<Int(box.maxX) {
                let i = (y * image.width + x) * 4
                out.append((Int(image.pixels[i]), Int(image.pixels[i + 1]), Int(image.pixels[i + 2])))
            }
        }
        return out
    }

    private static func luminance(_ c: (r: Int, g: Int, b: Int)) -> Double {
        func channel(_ v: Int) -> Double {
            let s = Double(v) / 255
            return s <= 0.039_28 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
    }

    private static func ratio(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// The progress line, "Item 2 of 5".
    @MainActor
    static func counter(_ app: XCUIApplication, item: Int) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Item \(item) of "))
            .firstMatch
    }

    /// "step 2: 34 ms" → 34.
    static func milliseconds(in label: String) -> Int? {
        guard let colon = label.firstIndex(of: ":") else { return nil }
        return Int(label[label.index(after: colon)...].trimmingCharacters(in: .whitespaces).prefix { $0.isNumber })
    }

    static func total(in label: String) -> Int? {
        guard let range = label.range(of: " of ") else { return nil }
        return Int(label[range.upperBound...].prefix { $0.isNumber })
    }

    /// The card's main button ("Freeze 2 Bags", or "Done" when nothing freezes), not the
    /// toolbar's Done that closes the sheet.
    @MainActor
    static func primaryButton(_ app: XCUIApplication) -> XCUIElement {
        let toolbar = app.navigationBars.buttons["Done"].firstMatch
        let candidates = app.buttons
            .matching(NSPredicate(format: "label BEGINSWITH 'Freeze ' OR label == 'Done'"))
            .allElementsBoundByIndex
            .filter { $0.exists && $0.frame != toolbar.frame }
        return candidates.max { $0.frame.minY < $1.frame.minY } ?? app.buttons["Done"].firstMatch
    }

    /// Polls the server's checklist until it has no unanswered item, or `timeout` passes.
    /// Returns how many items are still unanswered.
    @MainActor
    func waitForSaves(_ own: QAOwnHousehold, items: Int, timeout: TimeInterval) throws -> Int {
        let box = PutAwayBox()
        let done = expectation(description: "Every answer saved")
        Task.detached {
            let deadline = Date().addingTimeInterval(timeout)
            var pending = items
            while Date() < deadline {
                if let session = try? await QAOwnHousehold.call(
                    "GET", "households/\(own.householdID)/prep/weeks/\(own.week(weeksAhead: 0))", token: own.token),
                    let left = session["pending"] as? Int
                {
                    pending = left
                    if left == 0 { break }
                }
                try? await Task.sleep(for: .seconds(1))
            }
            box.pending = pending
            done.fulfill()
        }
        wait(for: [done], timeout: timeout + 15)
        return box.pending ?? items
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    /// With the rest in the cart, Choose N Products sits in the pinned bar over its note: the
    /// note never lies over it and no fade washes it out (Hark's build 136 review, Duo: the
    /// button cut and faded under the bar's fade, the note over it).
    @MainActor
    private func assertChooseStackedOverNote(_ app: XCUIApplication) {
        let note = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "What you picked")).firstMatch
        guard note.exists else { return }
        let choose = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Choose ", " in Walmart")
        ).firstMatch
        XCTAssertTrue(choose.exists, "The bar says to choose a product, with no Choose button")
        guard choose.exists else { return }
        XCTAssertLessThanOrEqual(
            choose.frame.maxY, note.frame.minY + 1,
            "The Choose button (\(choose.frame)) isn’t stacked above the bar’s note (\(note.frame))")
        XCTAssertTrue(
            app.frame.contains(choose.frame), "The Choose button is partly off the screen, at \(choose.frame)")
        if let covers = FadeQAChecks.covers(app), let cover = FadeQAChecks.cover(over: choose.frame, in: covers) {
            XCTFail("The Choose button (\(choose.frame)) rests part way under a fade or bar (\(cover.frame))")
        }
    }
}

private final class PutAwayBox: @unchecked Sendable {
    var pending: Int?

}
