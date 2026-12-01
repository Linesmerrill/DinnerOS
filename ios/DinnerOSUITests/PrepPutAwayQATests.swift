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
        var skipped = false
        for item in 1...total {
            keep(capture(app), "Put away › item \(item) of \(total) (\(mode))")
            // Each kind of answer once: freeze the suggestion, freeze one more bag, skip.
            let action: String
            let button: XCUIElement
            if item == 3 {
                action = "Skip This One"
                button = app.buttons["Skip This One"].firstMatch
                skipped = true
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
                    }
                }
                button = Self.primaryButton(app)
                action = button.label
            }
            XCTAssertTrue(button.exists, "No “\(action)” on item \(item)")
            let next = item < total ? Self.counter(app, item: item + 1) : app.staticTexts["All Put Away"].firstMatch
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

        // The summary reads the answers while the saves are still on their way.
        XCTAssertTrue(app.staticTexts["Everything’s put away."].exists, "The summary doesn’t say everything’s put away")
        if skipped {
            XCTAssertTrue(
                app.buttons["Go Back to the Skipped Ones"].exists, "The summary doesn’t offer the skipped one")
        }
        keep(capture(app), "Put away › all put away (\(mode))")

        // Closing the sheet doesn't stop the saves: every answer reaches the server.
        app.buttons["Close"].firstMatch.tap()
        let pending = try waitForSaves(own, items: total, timeout: Self.saveDelay * Double(total) + 30)
        XCTAssertEqual(pending, 0, "\(pending) answers never reached the server after the sheet closed")
        // Nothing left to put away, so Shop no longer offers it.
        XCTAssertFalse(app.buttons["Start"].exists, "Shop still offers to put the groceries away")
        keep(capture(app), "Put away › Shop after the saves (\(mode))")
        app.terminate()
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
}

private final class PutAwayBox: @unchecked Sendable {
    var pending: Int?
}
