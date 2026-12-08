import XCTest

/// Hide and Report and Hide in Shared Recipes, unhiding from Household > Hidden Recipes, and a
/// photo the explicit-image check held back (Merrill, Nov 30, build 124), in every config.
///
/// A cook of the test's own shares three typed recipes through the API; the local API checks
/// shared photos with its stand-in, which flags an address containing "qa-explicit". The person
/// signed in has a household of their own, so simulators can run this at once against one API.
/// The recipes end in the run's number, so the rows leave them out and search finds them.
final class SharedRecipeHideQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    /// This run's family name and number. Search matches any one word, and another run's "QA
    /// Other Pilaf" once came up beside a pilaf here, so every recipe this run shares carries a
    /// family name made from its number ("Koruneiva Family Kohlrabi Slaw 24421"), and the search
    /// is that name and the number: words only this run's recipes have. The number stays because
    /// Shared Recipes leaves a run's recipes out of its rows, and out of a search that doesn't end
    /// in one.
    private var family = ""
    private var n = 0
    private var searchText: String { "\(family) \(n)" }

    @MainActor
    func testHideReportAndHideThenUnhide() throws {
        let me = try ownHousehold("SharedRecipeHideQATests")
        (family, n) = try run { [me] in try await Self.unusedFamily(as: me) }
        // Local copies: the setup closures below are Sendable and can't capture the test.
        let n = n
        let family = family
        // A word of its own, not "Koruneiva’s": the search index may not split a curly apostrophe.
        let owner = "\(family) Family"
        let hidden = "\(owner) Freekeh Tabbouleh \(n)"
        let reported = "\(owner) Kohlrabi Slaw \(n)"
        let flagged = "\(owner) Sorrel Frittata \(n)"
        let clean = "\(owner) Fennel Gratin \(n)"
        _ = try ownHousehold("SharedRecipeHideQATests cook", recipe: "") { cook in
            try await Self.share(cook, hidden)
            try await Self.share(cook, reported)
            try await Self.share(cook, flagged, photo: "https://photos.example.com/qa-explicit-frittata-\(n).jpg")
            try await Self.share(cook, clean, photo: "https://photos.example.com/fennel-gratin-\(n).jpg")
        }

        // The server checked both photos: the clean one shows, the flagged one never does.
        let photos = try run {
            try await Self.waitForCheck(of: clean, flagged: flagged, as: me)
        }
        XCTAssertNotNil(photos.clean, "\(clean)’s photo never passed the check")
        XCTAssertNil(photos.flagged, "\(flagged)’s flagged photo is served: \(photos.flagged ?? "")")

        let app = launchSignedIn(as: me)
        openSharedRecipes(app)

        // 1. The flagged photo shows placeholder art.
        let card = search(flagged, in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 10), "Search didn’t find \(flagged)")
        assertOnlyThisRun(app, expecting: 4)
        let placeholder = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ AND label == %@", "photo.placeholder", flagged)).firstMatch
        XCTAssertTrue(placeholder.waitForExistence(timeout: 5), "\(flagged) doesn’t show placeholder art")
        dismissKeyboard(app)
        snap(app, "Shared Recipes › photo held back (\(mode))")

        // 2. Hide one recipe from its page's More menu: it says so and is gone.
        open(hidden, in: app)
        app.buttons["catalogRecipe.more"].firstMatch.tap()
        let hide = app.buttons["Hide"].firstMatch
        XCTAssertTrue(hide.waitForExistence(timeout: 5), "No Hide in the recipe’s More menu")
        XCTAssertTrue(app.buttons["Report and Hide"].firstMatch.exists, "No Report and Hide in the More menu")
        snap(app, "Shared Recipes › More › Hide (\(mode))")
        hide.tap()
        let hiddenAlert = app.alerts["Hidden"]
        XCTAssertTrue(hiddenAlert.waitForExistence(timeout: 10), "No message after hiding")
        XCTAssertTrue(
            hiddenAlert.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Hidden Recipes'")).firstMatch.exists,
            "The message doesn’t say where to show it again")
        snap(app, "Shared Recipes › Hidden (\(mode))")
        hiddenAlert.buttons["OK"].tap()
        XCTAssertFalse(found(hidden, in: app), "\(hidden) still shows after hiding it")
        assertOnlyThisRun(app, expecting: 3)

        // 3. Report and Hide with a reason: it thanks and is gone.
        open(reported, in: app)
        app.buttons["catalogRecipe.more"].firstMatch.tap()
        let reportAndHide = app.buttons["Report and Hide"].firstMatch
        XCTAssertTrue(reportAndHide.waitForExistence(timeout: 5), "No Report and Hide in the More menu")
        reportAndHide.tap()
        for reason in ["Inappropriate photo", "Inappropriate text", "Spam", "Other"] {
            XCTAssertTrue(app.buttons[reason].firstMatch.waitForExistence(timeout: 5), "No “\(reason)” reason")
        }
        snap(app, "Shared Recipes › Report and Hide reasons (\(mode))")
        app.buttons["Inappropriate photo"].firstMatch.tap()
        let reportedAlert = app.alerts["Reported"]
        XCTAssertTrue(reportedAlert.waitForExistence(timeout: 10), "No thank-you after Report and Hide")
        snap(app, "Shared Recipes › Reported (\(mode))")
        reportedAlert.buttons["OK"].tap()
        XCTAssertFalse(found(reported, in: app), "\(reported) still shows after reporting it")
        assertOnlyThisRun(app, expecting: 2)
        dismissKeyboard(app)

        // 4. Household > Hidden Recipes lists both; Unhide shows each again, then it's empty.
        let tab = app.buttons["Household"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "No Household tab")
        tab.tap()
        let row = app.descendants(matching: .any)["household.hiddenRecipes"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "No Hidden Recipes row on the Household tab")
        reveal(row, in: app, maxSwipes: 10)
        row.tap()
        XCTAssertTrue(app.navigationBars["Hidden Recipes"].waitForExistence(timeout: 10), "Hidden Recipes didn’t open")
        waitForPushToSettle(app)
        let unhideHidden = app.buttons["Unhide \(hidden)"].firstMatch
        let unhideReported = app.buttons["Unhide \(reported)"].firstMatch
        XCTAssertTrue(unhideHidden.waitForExistence(timeout: 10), "\(hidden) isn’t in Hidden Recipes")
        XCTAssertTrue(unhideReported.waitForExistence(timeout: 5), "\(reported) isn’t in Hidden Recipes")
        let filledShot = capture(app)
        keep(filledShot, "Household › Hidden Recipes (\(mode))")
        unhideHidden.tap()
        XCTAssertTrue(waitGone(unhideHidden, timeout: 10), "\(hidden) stayed in Hidden Recipes after Unhide")
        unhideReported.tap()
        let empty = app.staticTexts["No Hidden Recipes"].firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 10), "No empty state once nothing is hidden")
        let emptyShot = capture(app)
        keep(emptyShot, "Household › Hidden Recipes › empty (\(mode))")
        // Empty, the page is the same gray as with recipes, edge to edge: no white panel between
        // gray strips on an iPad (Hark's build 136 review, item 17).
        if let filled = filledShot.image, let empty = emptyShot.image {
            let gray = Self.color(atX: 0.01, y: 0.8, in: filled)
            for (x, y) in [(0.01, 0.3), (0.5, 0.3), (0.99, 0.3), (0.01, 0.7), (0.5, 0.7), (0.99, 0.7)] {
                let here = Self.color(atX: x, y: y, in: empty)
                XCTAssertTrue(
                    Self.close(here, gray),
                    "The empty page at (\(x), \(y)) is \(here), not the list’s gray \(gray)")
            }
        }

        // Both are back in this household's Shared Recipes, on the server.
        let back = try run { try await Self.searchNames(hidden, as: me) + Self.searchNames(reported, as: me) }
        XCTAssertTrue(back.contains(hidden), "\(hidden) isn’t back in Shared Recipes: \(back)")
        XCTAssertTrue(back.contains(reported), "\(reported) isn’t back in Shared Recipes: \(back)")
    }

    // MARK: - The app

    /// From the Menu to Shared Recipes, past the pinned week strip on a small phone.
    @MainActor
    private func openSharedRecipes(_ app: XCUIApplication) {
        let entry = app.staticTexts["Shared Recipes"].firstMatch
        reveal(entry, in: app, maxSwipes: 10)
        let strip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'This Week'")).firstMatch
        let links = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Shared Recipes'"))
        // On a small phone the entry can stop half under the pinned week strip, where a tap lands
        // on the strip (small-dark, build 124): bring it down clear of the strip first.
        var link: XCUIElement?
        for _ in 0..<3 {
            let stripBottom = strip.exists ? strip.frame.maxY : 0
            link = links.allElementsBoundByIndex.first { $0.frame.minY > stripBottom + 8 && $0.isHittable }
            if link != nil || !entry.exists { break }
            MenuQAChecks.dragList(app, by: entry.frame.minY - (stripBottom + app.frame.height * 0.2))
            sleep(1)
        }
        (link ?? entry).tap()
        XCTAssertTrue(app.navigationBars["Shared Recipes"].waitForExistence(timeout: 10), "Shared Recipes didn’t open")
    }

    @MainActor
    private func open(_ name: String, in app: XCUIApplication) {
        let hit = search(name, in: app)
        XCTAssertTrue(hit.waitForExistence(timeout: 10), "Search didn’t find \(name)")
        // The keyboard down first, or it comes back over the list's alert when the page closes.
        dismissKeyboard(app)
        hit.tap()
        XCTAssertTrue(app.buttons["catalogRecipe.more"].firstMatch.waitForExistence(timeout: 10), "\(name) didn’t open")
        waitForPushToSettle(app)
    }

    @MainActor
    private func found(_ name: String, in app: XCUIApplication) -> Bool {
        let hit = search(name, in: app)
        sleep(3)
        return hit.exists
    }

    @MainActor
    private func search(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let field = app.textFields["DiscoverSearch"].firstMatch
        reveal(field, in: app, maxSwipes: 6)
        field.tap()
        let clear = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Clear search")).firstMatch
        if clear.exists { clear.tap() }
        if !app.keyboards.firstMatch.exists { field.tap() }
        // Words only this run's recipes have.
        field.typeText(searchText)
        let browse = app.descendants(matching: .any)["DiscoverBrowseAll"].firstMatch
        return browse.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    /// Every card in the results is one of this run's recipes, and there are `count` of them.
    @MainActor
    private func assertOnlyThisRun(_ app: XCUIApplication, expecting count: Int) {
        let browse = app.descendants(matching: .any)["DiscoverBrowseAll"].firstMatch
        let cards = browse.descendants(matching: .any).matching(identifier: "DiscoverCard")
        let settled = expectation(for: NSPredicate(format: "count == %d", count), evaluatedWith: cards)
        _ = XCTWaiter.wait(for: [settled], timeout: 10)
        let labels = cards.allElementsBoundByIndex.map(\.label)
        XCTAssertEqual(labels.count, count, "Search shows \(labels.count) recipes, want \(count): \(labels)")
        for label in labels {
            XCTAssertTrue(
                label.contains(family) && label.contains(String(n)), "Search shows another run’s recipe: \(label)")
        }
    }

    /// The keyboard down, so the shot shows the results.
    @MainActor
    private func dismissKeyboard(_ app: XCUIApplication) {
        guard app.keyboards.firstMatch.exists else { return }
        let search = app.keyboards.buttons["search"].firstMatch
        if search.exists { search.tap() } else { app.keyboards.buttons["Return"].firstMatch.tap() }
        _ = waitGone(app.keyboards.firstMatch, timeout: 3)
    }

    // MARK: - The API

    /// Runs async API work from this synchronous test.
    @MainActor
    private func run<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        let box = QABox<T>()
        let done = expectation(description: "API work")
        Task.detached {
            do { box.value = .success(try await work()) } catch { box.value = .failure(error) }
            done.fulfill()
        }
        wait(for: [done], timeout: 90)
        return try XCTUnwrap(box.value, "The API work didn’t finish in time").get()
    }

    /// Types a recipe in `cook`'s household and shares it to Shared Recipes. Made-up text only.
    private static func share(_ cook: QAOwnHousehold, _ name: String, photo: String? = nil) async throws {
        _ = try await QAOwnHousehold.call(
            "PATCH", "households/\(cook.householdID)", token: cook.token, body: ["catalogSharing": "chosen"])
        var body: [String: Any] = [
            "name": name, "servings": 2, "cuisines": ["Italian"], "tags": [String](), "warnings": [String](),
            "ingredients": [
                ["name": "Rice", "quantity": "1", "unit": "cup"], ["name": "Peas", "quantity": "1", "unit": "cup"],
            ],
            "steps": ["Cook the rice.", "Stir in the peas."], "fromUrl": false,
        ]
        if let photo { body["imageUrl"] = photo }
        let recipe = try await QAOwnHousehold.call(
            "POST", "households/\(cook.householdID)/recipes", token: cook.token, body: body)
        let id = try XCTUnwrap(recipe["id"] as? String, "\(name) wasn’t saved")
        let shared = try await QAOwnHousehold.call(
            "PUT", "households/\(cook.householdID)/recipes/\(id)/sharing", token: cook.token,
            body: ["sharedToCatalog": true])
        XCTAssertEqual(shared["inCatalog"] as? Bool, true, "\(name) didn’t reach Shared Recipes")
    }

    /// Shared Recipes' search for `text`, as `household`: each hit's name and photo.
    private static func searchHits(_ text: String, as household: QAOwnHousehold) async throws -> [(String, String?)] {
        var components = URLComponents(
            url: QAOwnHousehold.apiBase.appending(path: "households/\(household.householdID)/catalog/recipes"),
            resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "q", value: text), URLQueryItem(name: "limit", value: "20")]
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(household.token)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let items = json?["items"] as? [[String: Any]] ?? []
        return items.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            return (name, item["imageUrl"] as? String)
        }
    }

    private static func searchNames(_ text: String, as household: QAOwnHousehold) async throws -> [String] {
        try await searchHits(text, as: household).map(\.0)
    }

    /// A family name made from a run number, three letters' worth of syllables per digit group:
    /// 24421 is "Koruneiva". It reads as a surname and is the same for the same number.
    static func family(for n: Int) -> String {
        let first = ["Bar", "Del", "Kor", "Lin", "Mar", "Nev", "Ros", "Sil", "Tam", "Vel"]
        let middle = ["a", "e", "i", "o", "u", "an", "en", "in", "on", "ar"]
        let last = ["ko", "va", "ra", "lo", "ne", "ta", "mi", "si", "da", "no"]
        let digits = String(format: "%05d", n).compactMap(\.wholeNumberValue)
        return first[digits[0]] + middle[digits[1]] + last[digits[2]] + middle[digits[3]] + last[digits[4]]
    }

    /// A family name and number no shared recipe has yet, so this run's search finds only its own.
    private static func unusedFamily(as household: QAOwnHousehold) async throws -> (String, Int) {
        for _ in 0..<10 {
            let n = Int.random(in: 10000...99999)
            let family = family(for: n)
            if try await searchNames("\(family) \(n)", as: household).isEmpty { return (family, n) }
        }
        throw NSError(
            domain: "SharedRecipeHideQATests", code: 1, userInfo: [NSLocalizedDescriptionKey: "No unused family name"])
    }

    /// Waits up to 30 seconds for the clean photo to pass the check, then reads both photos.
    private static func waitForCheck(
        of clean: String, flagged: String, as household: QAOwnHousehold
    ) async throws -> (clean: String?, flagged: String?) {
        for _ in 0..<30 {
            let cleanHit = try await searchHits(clean, as: household).first { $0.0 == clean }
            if let photo = cleanHit?.1 {
                let flaggedHit = try await searchHits(flagged, as: household).first { $0.0 == flagged }
                return (photo, flaggedHit?.1)
            }
            try await Task.sleep(for: .seconds(1))
        }
        let flaggedHit = try await searchHits(flagged, as: household).first { $0.0 == flagged }
        return (nil, flaggedHit?.1)
    }

    /// The color at a share of the screen's width and height.
    static func color(atX x: Double, y: Double, in image: QAShotImage) -> (r: Int, g: Int, b: Int) {
        let px = min(max(Int(Double(image.width) * x), 0), image.width - 1)
        let py = min(max(Int(Double(image.height) * y), 0), image.height - 1)
        let i = (py * image.width + px) * 4
        return (Int(image.pixels[i]), Int(image.pixels[i + 1]), Int(image.pixels[i + 2]))
    }

    /// Within a few levels on every channel.
    static func close(_ a: (r: Int, g: Int, b: Int), _ b: (r: Int, g: Int, b: Int)) -> Bool {
        abs(a.r - b.r) <= 6 && abs(a.g - b.g) <= 6 && abs(a.b - b.b) <= 6
    }
}
