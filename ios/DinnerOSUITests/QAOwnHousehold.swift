import XCTest

/// A household of one test's own on the local development API (local Mongo only).
///
/// The screenshot tests (AppSweepQATests, ScreensQATests, StartCookingQATests,
/// BiometricSignInQATests) photograph the shared test household, the one the developer sign-in
/// opens by default. Tests that add, plan or delete recipes used to do it there too, while
/// the screenshots were being taken on the other simulators, so the Menu showed three Chicken
/// Bowls and "41 meals" in one shot and "42" in the next (build 122, Hark's review items 12
/// and 24). They now sign in as a person of their own with a household of their own, made
/// here through the API, and leave the shared one alone.
struct QAOwnHousehold {
    let subject: String
    let householdID: String
    let token: String
    let timeZone: String
    let weekStartsOn: String

    /// `QA_API_BASE` (the matrix's `TEST_RUNNER_QA_API_BASE`), else the matrix's 8082.
    static var apiBase: URL {
        let env = ProcessInfo.processInfo.environment
        let base = env["QA_API_BASE"] ?? env["QA_API_BASE_URL"] ?? "http://localhost:8082"
        return URL(string: base)!.appending(path: "api/v1")
    }

    /// Signs a new person in on the API and gives them a household with one typed recipe, so the
    /// Menu opens on a library rather than the empty-library card. The person is a realistic one
    /// ("maya-rivera-48213", shown as Maya Rivera of Rivera Kitchen; build 123: names and
    /// avatars show on screen); `prefix`, the test's name, goes in the log. An empty `recipe` adds
    /// none, for a test that brings its own; `name` replaces the household's name.
    static func make(_ prefix: String, recipe: String? = nil, name: String? = nil) async throws
        -> QAOwnHousehold
    {
        // A person new to the API: a five-digit run number comes round again after enough runs
        // (or another test's member that run), and a person already in a household opened that
        // older one in the app, not this one: "Nothing Planned Yet", another household's Mushroom
        // Risotto as tonight's meal (build 132 matrix: hannah-kim-32771, marcus-hale-11661,
        // sam-okafor-51432, jordan-avery-34696).
        var subject = ""
        var token = ""
        for attempt in 0..<8 {
            subject = QAPeople.subject()
            let displayName = QAPeople.displayName(forSubject: subject)
            let login = try await call(
                "POST", "auth/dev", token: nil,
                body: [
                    "subject": subject, "displayName": displayName, "email": QAPeople.email(for: displayName),
                ])
            token = try XCTUnwrap(login["accessToken"] as? String, "The development sign-in gave no token")
            let households = try await call("GET", "households", token: token)
            let existing = (households["items"] as? [[String: Any]]) ?? []
            if existing.isEmpty { break }
            print("QA-OWN: \(subject) is already in \(existing.count) household(s); another person (\(attempt + 1))")
        }
        print("QA-OWN: \(prefix) signs in as \(subject)")
        let timeZone = "America/Phoenix"
        let created = try await call(
            "POST", "households", token: token,
            body: ["name": name ?? QAPeople.kitchen(forSubject: subject), "timeZone": timeZone, "defaultServings": 2])
        let household = (created["household"] as? [String: Any]) ?? created
        let householdID = try XCTUnwrap(household["id"] as? String, "The new household has no id")
        let own = QAOwnHousehold(
            subject: subject, householdID: householdID, token: token, timeZone: timeZone,
            weekStartsOn: household["weekStartsOn"] as? String ?? "sun")
        if recipe != "" {
            _ = try await own.addRecipe(recipe ?? "Lemon Rice \(Int.random(in: 100...999))")
        }
        return own
    }

    /// A typed recipe with ingredients, so a week it's planned in has a grocery list. Returns
    /// its id.
    @discardableResult
    func addRecipe(_ name: String, cuisine: String = "Italian") async throws -> String {
        let recipe = try await Self.call(
            "POST", "households/\(householdID)/recipes", token: token,
            body: [
                "name": name, "servings": 2, "cuisines": [cuisine], "tags": [String](), "warnings": [String](),
                "ingredients": [
                    ["name": "Jasmine rice", "quantity": "1", "unit": "cup"],
                    ["name": "Carrots", "quantity": "6", "unit": "oz"],
                    ["name": "Lemon", "quantity": "1"],
                ],
                "steps": ["Cook the rice.", "Roast the carrots.", "Squeeze the lemon over both."],
                "fromUrl": false,
            ])
        return try XCTUnwrap(recipe["id"] as? String, "\(name) wasn’t saved")
    }

    /// A typed recipe with the given ingredients (name, quantity, unit) and steps. Returns its id.
    @discardableResult
    func addRecipe(
        _ name: String, ingredients: [(String, String, String?)], steps: [String], cuisine: String = "Italian"
    ) async throws -> String {
        let lines: [[String: String]] = ingredients.map { name, quantity, unit in
            var line = ["name": name, "quantity": quantity]
            if let unit { line["unit"] = unit }
            return line
        }
        let recipe = try await Self.call(
            "POST", "households/\(householdID)/recipes", token: token,
            body: [
                "name": name, "servings": 2, "cuisines": [cuisine], "tags": [String](), "warnings": [String](),
                "ingredients": lines, "steps": steps, "fromUrl": false,
            ])
        return try XCTUnwrap(recipe["id"] as? String, "\(name) wasn’t saved")
    }

    /// The grocery items of the week `weeksAhead` from this one: key and name, with the
    /// component each is part of, if any.
    func groceryItems(weeksAhead: Int) async throws -> [(key: String, name: String, component: String?)] {
        let list = try await Self.call(
            "GET", "households/\(householdID)/plans/\(week(weeksAhead: weeksAhead))/grocery", token: token)
        let categories = list["categories"] as? [[String: Any]] ?? []
        return categories.flatMap { ($0["items"] as? [[String: Any]]) ?? [] }.compactMap { item in
            guard let key = item["ingredientKey"] as? String, let name = item["name"] as? String else { return nil }
            let shares = item["shares"] as? [[String: Any]] ?? []
            let component = shares.lazy.compactMap { ($0["component"] as? [String: Any])?["specialtyName"] as? String }
                .first
            return (key, name, component)
        }
    }

    /// "Have It This Week" for one grocery item.
    func haveThisWeek(key: String, name: String, weeksAhead: Int) async throws {
        _ = try await Self.call(
            "POST", "households/\(householdID)/grocery-skips", token: token,
            body: ["ingredientKey": key, "name": name, "scope": "week", "week": week(weeksAhead: weeksAhead)])
    }

    /// Adds an item to the pantry, in stock.
    func addToPantry(_ name: String, quantity: String, unit: String) async throws {
        _ = try await Self.call(
            "POST", "households/\(householdID)/pantry", token: token,
            body: ["name": name, "quantity": quantity, "unit": unit, "status": "in_stock"])
    }

    /// Adds an item to the pantry, in stock, dated `expiresOn` (`YYYY-MM-DD`). With `storedOn` it
    /// was put away in `storage` that day, so its date reads as a best-by date.
    func addToPantry(
        _ name: String, quantity: String, unit: String, expiresOn: String, storage: String? = nil,
        storedOn: String? = nil
    ) async throws {
        var body: [String: Any] = [
            "name": name, "quantity": quantity, "unit": unit, "status": "in_stock", "expiresOn": expiresOn,
        ]
        if let storage { body["storage"] = storage }
        if let storedOn { body["storedOn"] = storedOn }
        _ = try await Self.call("POST", "households/\(householdID)/pantry", token: token, body: body)
    }

    /// Stocks this pantry with the shared test household's, item for item: amount, status,
    /// where it's kept, when it was put away and its date. That pantry is the one
    /// scripts/qa-starter-library.sh stocks for the sweep's Pantry shots, so every Pantry shot,
    /// in every config, shows one set of items (Hark's build 124 review: Greek Yogurt was 32 oz
    /// in the sweep's shots and 16 oz in the expired item's). Returns the names added.
    @discardableResult
    func stockSharedPantry() async throws -> [String] {
        let login = try await Self.call("POST", "auth/dev", token: nil, body: ["subject": "dev-simulator"])
        let shared = try XCTUnwrap(login["accessToken"] as? String, "The development sign-in gave no token")
        let households = try await Self.call("GET", "households", token: shared)
        let first = (households["items"] as? [[String: Any]])?.first?["household"] as? [String: Any]
        let sharedID = try XCTUnwrap(first?["id"] as? String, "The shared test household isn’t set up")
        let pantry = try await Self.call("GET", "households/\(sharedID)/pantry", token: shared)
        let items = pantry["items"] as? [[String: Any]] ?? []
        XCTAssertFalse(items.isEmpty, "The shared test household’s pantry is empty: run qa-starter-library.sh pantry")
        var added: [String] = []
        for item in items {
            guard let name = item["displayName"] as? String else { continue }
            var body: [String: Any] = ["name": name, "status": item["status"] as? String ?? "in_stock"]
            for (from, to) in [
                ("quantity", "quantity"), ("unit", "unit"), ("expiresOn", "expiresOn"), ("storage", "storage"),
                ("storedOn", "storedOn"), ("category", "category"),
            ] {
                if let value = item[from] as? String, !value.isEmpty { body[to] = value }
            }
            if let staple = item["isStaple"] as? Bool { body["isStaple"] = staple }
            _ = try await Self.call("POST", "households/\(householdID)/pantry", token: token, body: body)
            added.append(name)
        }
        return added
    }

    /// The calendar date `days` from today in the household's time zone, as `YYYY-MM-DD`.
    func date(daysFromToday days: Int, now: Date = .now) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone) ?? .current
        let day = calendar.date(byAdding: .day, value: days, to: now) ?? now
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The raw grocery items of the week `weeksAhead` from this one, as the API sends them.
    func groceryJSON(weeksAhead: Int) async throws -> [[String: Any]] {
        let list = try await Self.call(
            "GET", "households/\(householdID)/plans/\(week(weeksAhead: weeksAhead))/grocery", token: token)
        let categories = list["categories"] as? [[String: Any]] ?? []
        return categories.flatMap { ($0["items"] as? [[String: Any]]) ?? [] }
    }

    /// Saves the Walmart product for a grocery item, with its package size.
    func chooseWalmartProduct(key: String, productID: String, name: String, size: String, unit: String) async throws {
        let encoded = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
        _ = try await Self.call(
            "PUT", "households/\(householdID)/shopping/walmart/preferences/\(encoded)", token: token,
            body: [
                "productId": productID, "displayName": name, "packageSize": ["quantity": size, "unit": unit],
                "ingredientName": name,
            ])
    }

    /// Sends the week's list to Walmart, as Add to Shopping Cart does.
    func sendToWalmart(weeksAhead: Int) async throws {
        _ = try await Self.call(
            "POST", "households/\(householdID)/plans/\(week(weeksAhead: weeksAhead))/shopping/walmart/handoffs",
            token: token, body: [String: String]())
    }

    /// Shops at Walmart, as the shared test household does, so the Shop tab shows its list and
    /// export rather than the store setup.
    func shopAtWalmart() async throws {
        _ = try await Self.call(
            "PUT", "households/\(householdID)/shopping/settings", token: token, body: ["provider": "walmart"])
    }

    /// Plans `recipeID` in the week `weeksAhead` from this one (0 is this week).
    func plan(_ recipeID: String, weeksAhead: Int) async throws {
        _ = try await Self.call(
            "POST", "households/\(householdID)/plans/\(week(weeksAhead: weeksAhead))/entries", token: token,
            body: ["recipeId": recipeID, "day": NSNull(), "servings": 2])
    }

    /// Plans `recipeID` on `day` ("mon"…"sun") of the week `weeksAhead` from this one. Returns the
    /// plan entry's id and date.
    @discardableResult
    func plan(_ recipeID: String, weeksAhead: Int, day: String) async throws -> (id: String, date: String) {
        let added = try await Self.call(
            "POST", "households/\(householdID)/plans/\(week(weeksAhead: weeksAhead))/entries", token: token,
            body: ["recipeId": recipeID, "day": day, "servings": 2])
        let entry = try XCTUnwrap(added["entry"] as? [String: Any], "The planned meal came back without its entry")
        return (try XCTUnwrap(entry["id"] as? String), entry["date"] as? String ?? "")
    }

    /// Meal-kit recipes with photos, as a meal-kit import brings them: the only way a household's
    /// recipe is an add-on (garlic bread), which typing one in can't make. Returns name → id.
    @discardableResult
    func importRecipes(_ recipes: [(name: String, imageURL: String, isAddon: Bool)]) async throws -> [String: String] {
        let stamp = ISO8601DateFormatter().string(from: .now)
        let file: [String: Any] = [
            "version": 1, "source": "hellofresh", "generatedAt": stamp, "review": [[String: Any]](),
            "recipes": recipes.enumerated().map { index, recipe -> [String: Any] in
                [
                    "source": "hellofresh", "sourceRecipeId": "\(subject)-\(index)", "sourceUrl": "",
                    "name": recipe.name, "imageUrl": recipe.imageURL, "isAddon": recipe.isAddon,
                    "servings": [2, 4], "totalMinutes": QARecipeTimes.minutes(recipe.name), "cuisines": ["italian"],
                    "tags": [String](),
                    "orderWeeks": [String](),
                    "ingredients": [
                        [
                            "sourceIngredientId": "\(subject)-garlic", "name": "Garlic", "pantryStaple": false,
                            "amounts": [
                                [
                                    "servings": 2, "quantity": 2, "unit": "clove", "sourceUnit": "clove",
                                    "rawText": "2 cloves",
                                ]
                            ],
                        ]
                    ],
                    "steps": [["index": 1, "text": "Cook it, then serve."]],
                ]
            },
        ]
        _ = try await Self.call("POST", "households/\(householdID)/recipes/import", token: token, body: file)
        // A new household's first page holds them all (`appending(path:)` would escape a query).
        let listed = try await Self.call("GET", "households/\(householdID)/recipes", token: token)
        let items = listed["items"] as? [[String: Any]] ?? []
        var ids: [String: String] = [:]
        for item in items {
            if let name = item["name"] as? String, let id = item["id"] as? String { ids[name] = id }
        }
        return ids
    }

    /// A meal-kit recipe with its whole ingredient list and steps, as an import brings it, for a
    /// test that checks the cooking screen lists every ingredient. Returns its id.
    func importRecipe(_ recipe: QARecipeFixture) async throws -> String {
        let file: [String: Any] = [
            "version": 1, "source": "hellofresh", "generatedAt": ISO8601DateFormatter().string(from: .now),
            "review": [[String: Any]](),
            "recipes": [
                [
                    "source": "hellofresh", "sourceRecipeId": "\(subject)-full", "sourceUrl": "",
                    "name": recipe.name, "imageUrl": recipe.imageURL, "isAddon": false,
                    "servings": [2, 4], "totalMinutes": QARecipeTimes.minutes(recipe.name), "cuisines": ["italian"],
                    "tags": [String](),
                    "orderWeeks": [String](),
                    "ingredients": recipe.ingredients.enumerated().map { index, item -> [String: Any] in
                        var amounts: [[String: Any]] = []
                        if let quantity = item.quantity {
                            amounts = [2, 4].map { servings in
                                let scaled = quantity * Double(servings) / 2
                                // The importer's units ("oz") for the meal kit's ("ounce").
                                let units = ["unit": "count", "ounce": "oz", "tablespoon": "tbsp", "teaspoon": "tsp"]
                                return [
                                    "servings": servings, "quantity": scaled, "unit": units[item.unit] ?? item.unit,
                                    "sourceUnit": item.unit, "rawText": "\(scaled) \(item.unit)",
                                ]
                            }
                        }
                        return [
                            "sourceIngredientId": "\(subject)-\(index)", "name": item.name,
                            "pantryStaple": item.quantity == nil, "amounts": amounts,
                        ]
                    },
                    "steps": recipe.importSteps,
                ]
            ],
        ]
        _ = try await Self.call("POST", "households/\(householdID)/recipes/import", token: token, body: file)
        let listed = try await Self.call("GET", "households/\(householdID)/recipes", token: token)
        let items = listed["items"] as? [[String: Any]] ?? []
        let id = items.first { $0["name"] as? String == recipe.name }?["id"] as? String
        return try XCTUnwrap(id, "\(recipe.name) wasn’t imported")
    }

    /// Saves the person's own note on a recipe (My Notes), as typing it on the cooking screen does.
    func saveNote(recipeID: String, text: String) async throws {
        _ = try await Self.call(
            "PUT", "households/\(householdID)/recipes/\(recipeID)/note", token: token, body: ["text": text])
    }

    /// Several meal-kit recipes with their whole ingredient lists and steps, in one import, as
    /// `importRecipe` brings one. Returns name → id.
    func importRecipes(_ recipes: [QARecipeFixture]) async throws -> [String: String] {
        let file: [String: Any] = [
            "version": 1, "source": "hellofresh", "generatedAt": ISO8601DateFormatter().string(from: .now),
            "review": [[String: Any]](),
            "recipes": recipes.enumerated().map { number, recipe -> [String: Any] in
                [
                    "source": "hellofresh", "sourceRecipeId": "\(subject)-full-\(number)", "sourceUrl": "",
                    "name": recipe.name, "imageUrl": recipe.imageURL, "isAddon": false,
                    "servings": [2, 4], "totalMinutes": QARecipeTimes.minutes(recipe.name), "cuisines": ["italian"],
                    "tags": [String](), "orderWeeks": [String](),
                    "ingredients": recipe.ingredients.enumerated().map { index, item -> [String: Any] in
                        let units = ["unit": "count", "ounce": "oz", "tablespoon": "tbsp", "teaspoon": "tsp"]
                        let amounts: [[String: Any]] =
                            item.quantity.map { quantity in
                                [2, 4].map { servings in
                                    let scaled = quantity * Double(servings) / 2
                                    return [
                                        "servings": servings, "quantity": scaled, "unit": units[item.unit] ?? item.unit,
                                        "sourceUnit": item.unit, "rawText": "\(scaled) \(item.unit)",
                                    ]
                                }
                            } ?? []
                        return [
                            "sourceIngredientId": "\(subject)-\(number)-\(index)", "name": item.name,
                            "pantryStaple": item.quantity == nil, "amounts": amounts,
                        ]
                    },
                    "steps": recipe.importSteps,
                ]
            },
        ]
        _ = try await Self.call("POST", "households/\(householdID)/recipes/import", token: token, body: file)
        let listed = try await Self.call("GET", "households/\(householdID)/recipes", token: token)
        var ids: [String: String] = [:]
        for item in listed["items"] as? [[String: Any]] ?? [] {
            if let name = item["name"] as? String, let id = item["id"] as? String { ids[name] = id }
        }
        if let missing = recipes.first(where: { ids[$0.name] == nil }) {
            throw NSError(
                domain: "QAOwnHousehold", code: 0,
                userInfo: [NSLocalizedDescriptionKey: "\(missing.name) wasn’t imported"])
        }
        return ids
    }

    /// Skip › "This Dish, Always" for one of a recipe's ingredients, as the recipe page does it:
    /// the skip is made with the key the recipe's instructions give that ingredient.
    func skipInDish(_ ingredient: String, recipeID: String) async throws {
        let instructions = try await Self.call(
            "GET", "households/\(householdID)/recipes/\(recipeID)/instructions", token: token)
        let states = instructions["ingredients"] as? [[String: Any]] ?? []
        let state = try XCTUnwrap(
            states.first { ($0["name"] as? String)?.caseInsensitiveCompare(ingredient) == .orderedSame },
            "\(ingredient) isn’t in the recipe")
        let key = try XCTUnwrap(state["ingredientKey"] as? String, "\(ingredient) has no key")
        _ = try await Self.call(
            "POST", "households/\(householdID)/grocery-skips", token: token,
            body: ["ingredientKey": key, "name": ingredient, "scope": "recipe", "recipeId": recipeID])
    }

    /// Says a planned meal was made, as "I Made It" does: the plan then carries the answer, and the
    /// Menu asks how it was.
    func markMade(entryID: String, recipeID: String, date: String, weeksAhead: Int) async throws {
        let event: [String: Any] = [
            "clientEventId": UUID().uuidString, "type": "recipe.cooked", "recipeId": recipeID,
            "week": week(weeksAhead: weeksAhead), "occurredAt": ISO8601DateFormatter().string(from: .now),
            "payload": ["entryId": entryID, "date": date, "servings": 2],
        ]
        _ = try await Self.call("POST", "households/\(householdID)/events", token: token, body: ["events": [event]])
    }

    /// The ISO week the app shows `weeksAhead` weeks from today: today's date in the household's
    /// time zone, moved back to its first day (`planning.WeekOfOn`).
    func week(weeksAhead: Int, now: Date = .now) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone) ?? .current
        let day = now.addingTimeInterval(Double(weeksAhead) * 7 * 24 * 3600)
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = TimeZone(identifier: "UTC")!
        let date = iso.date(from: parts)!
        let order = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
        let index = order.firstIndex(of: weekStartsOn) ?? 0
        let offset = index > 3 ? index - 7 : index
        let shifted = iso.date(byAdding: .day, value: -offset, to: date)!
        return String(
            format: "%04d-W%02d", iso.component(.yearForWeekOfYear, from: shifted),
            iso.component(.weekOfYear, from: shifted))
    }

    @discardableResult
    static func call(_ method: String, _ path: String, token: String?, body: [String: Any]? = nil) async throws
        -> [String: Any]
    {
        var request = URLRequest(url: apiBase.appending(path: path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw NSError(
                domain: "QAOwnHousehold", code: status,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "\(method) \(path) answered \(status): \(String(decoding: data, as: UTF8.self))"
                ])
        }
        guard !data.isEmpty else { return [:] }
        return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}

/// Carries a result out of a detached task.
final class QABox<T>: @unchecked Sendable {
    var value: Result<T, Error>?
}

extension XCTestCase {
    /// `QAOwnHousehold.make`, for a test that isn't async (an async test can't use XCTest's
    /// waits). `setup` plans or adds whatever else the test needs.
    @MainActor
    func ownHousehold(
        _ prefix: String, recipe: String? = nil, name: String? = nil,
        setup: @escaping @Sendable (QAOwnHousehold) async throws -> Void = { _ in }
    ) throws -> QAOwnHousehold {
        let box = QABox<QAOwnHousehold>()
        let done = expectation(description: "A household of the test’s own")
        Task.detached {
            do {
                let own = try await QAOwnHousehold.make(prefix, recipe: recipe, name: name)
                try await setup(own)
                box.value = .success(own)
            } catch {
                box.value = .failure(error)
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 90)
        return try XCTUnwrap(box.value, "The household wasn’t made in time").get()
    }

    /// `launchSignedIn()`, signed in as `household`'s person instead of the shared test household:
    /// the developer sign-in starts on their subject (`QA_DEV_SUBJECT`). A new household's
    /// one-time welcome is closed. `environment` is added to the app's launch environment
    /// (`QA_FAKE_WALMART`).
    @MainActor
    func launchSignedIn(as household: QAOwnHousehold, environment: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        applyOrientation()
        for (key, value) in ProcessInfo.processInfo.environment where key.hasPrefix("QA_APP_") {
            app.launchEnvironment[String(key.dropFirst("QA_APP_".count))] = value
        }
        app.launchEnvironment["QA_DEV_SUBJECT"] = household.subject
        app.launchEnvironment["QA_MARKERS"] = "1"
        app.launchEnvironment.merge(environment) { _, new in new }
        app.launch()
        assertFullScreen(app)
        let devSignIn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Developer sign-in'")).firstMatch
        if devSignIn.waitForExistence(timeout: 8) {
            devSignIn.tap()
        } else {
            // Still signed in from an earlier test in this session: sign out and in as them.
            if app.buttons["Thanks"].waitForExistence(timeout: 3) { app.buttons["Thanks"].tap() }
            signOut(app)
            signIn(app, subject: household.subject)
        }
        if app.buttons["Thanks"].waitForExistence(timeout: 4) { app.buttons["Thanks"].tap() }
        if app.buttons["Start Planning"].waitForExistence(timeout: 10) { app.buttons["Start Planning"].tap() }
        // A tap the moment the sign-in screen appears can be lost (the Duo's cover screen, build
        // 133 matrix: the app sat on the sign-in screen). Still there with no Menu: tap it again.
        if !app.buttons["Week Menu"].waitForExistence(timeout: 5), devSignIn.exists, devSignIn.isHittable {
            print("QA-OWN: the sign-in tap didn’t take; tapping it again")
            devSignIn.tap()
            if app.buttons["Thanks"].waitForExistence(timeout: 4) { app.buttons["Thanks"].tap() }
            if app.buttons["Start Planning"].waitForExistence(timeout: 10) { app.buttons["Start Planning"].tap() }
        }
        XCTAssertTrue(app.buttons["Week Menu"].waitForExistence(timeout: 30), "The Menu tab didn’t open after sign-in")
        closeNewsBanner(app)
        return app
    }
}

/// A whole recipe for `QAOwnHousehold.importRecipe`: each ingredient with its amount for 2 (none
/// for a pantry staple), and the steps.
/// One time per meal-kit recipe in every test household (Hark's build 121 review, round 3): the
/// Menu read 20 min for Chicken Penne al Limone from the shared household's meal kit, Your Meals
/// 30 and the cooking screen 35 from the tests' own imports. These are the shared household's.
enum QARecipeTimes {
    static let known = ["Chicken Penne al Limone": 20, "Garlic Bread": 15]

    static func minutes(_ name: String) -> Int { known[name] ?? 30 }
}

struct QARecipeFixture {
    struct Ingredient {
        let name: String
        let quantity: Double?
        let unit: String
    }

    let name: String
    let imageURL: String
    let ingredients: [Ingredient]
    var steps: [String]
    /// Each step's own photo, in order; `nil` or missing for a step without one.
    var stepImageURLs: [String?] = []

    /// The steps as the import file has them, with their photos.
    var importSteps: [[String: Any]] {
        steps.enumerated().map { offset, text in
            var step: [String: Any] = ["index": offset + 1, "text": text]
            if stepImageURLs.indices.contains(offset), let url = stepImageURLs[offset] { step["imageUrl"] = url }
            return step
        }
    }

    private static let photos = "https://img.hellofresh.com/f_auto,fl_lossy,q_auto,w_1200/hellofresh_s3/image/"

    /// Merrill's dinner on Nov 24 (build 122, iPad in landscape), cut down: cilantro and a lime
    /// that the week's later dinners use too, and a pack of crispy fried onions shared with the
    /// pork bowls. The steps are written for the test, in the meal kit's style.
    static let stirFryTacos = QARecipeFixture(
        name: "One-Pan Beef Stir-Fry Tacos", imageURL: photos + "6267fa613f1203a0fa0c0004-bcdc9530.jpg",
        ingredients: [
            .init(name: "Cilantro", quantity: 0.25, unit: "ounce"),
            .init(name: "Lime", quantity: 1, unit: "unit"),
            .init(name: "Ground Beef", quantity: 10, unit: "ounce"),
            .init(name: "Flour Tortillas", quantity: 6, unit: "unit"),
            .init(name: "Crispy Fried Onions", quantity: 1, unit: "unit"),
        ],
        steps: [
            "Roughly chop ¼ oz cilantro. Halve 1 lime.",
            "Cook 10 oz ground beef in a large pan until browned, 5 minutes.",
            "Warm 6 tortillas. Fill with beef, then top with cilantro, crispy fried onions, and a squeeze of lime.",
        ])

    /// Merrill's dinner on Dec 8 (build 137, iPad in landscape), cut down: step 1 cooks all the
    /// rice with no amount in its words, a later step puts ⅓ cup of the cooked rice on each
    /// tortilla, and the pork bowls later in the week use jasmine rice too. Step 2 heats the pan
    /// with no time of its own. The steps are written for the test, in the meal kit's style.
    static let poblanoBurritos = QARecipeFixture(
        name: "Black Bean & Poblano Burritos", imageURL: photos + "61b0ce0f809c10443510ca79-4a350b59-b64de001.jpg",
        ingredients: [
            .init(name: "Jasmine Rice", quantity: 0.5, unit: "cup"),
            .init(name: "Long Green Pepper", quantity: 1, unit: "unit"),
            .init(name: "Black Beans", quantity: 1, unit: "unit"),
            .init(name: "Flour Tortillas", quantity: 2, unit: "unit"),
        ],
        steps: [
            "In a small pot, combine rice, ¾ cup water, and a big pinch of salt. Bring to a boil, then cover and cook until rice is tender, 15-18 minutes.",
            "Heat a drizzle of oil in a large pan over medium-high heat. Add sliced poblano; cook until softened, 5-7 minutes. Stir in beans.",
            "To the bottom third of each tortilla, add ⅓ cup rice in a line. Top with the filling and roll up.",
            "Serve the burritos with remaining rice.",
        ])

    /// The week's second dinner: the same cilantro, lime and crispy fried onions.
    static let sesamePorkBowls = QARecipeFixture(
        name: "Sesame-Soy Pork Bowls", imageURL: photos + "5fa06a5f20b9661c0d5e342f-9d881539-9859fadd.jpg",
        ingredients: [
            .init(name: "Cilantro", quantity: 0.25, unit: "ounce"),
            .init(name: "Lime", quantity: 1, unit: "unit"),
            .init(name: "Ground Pork", quantity: 10, unit: "ounce"),
            .init(name: "Jasmine Rice", quantity: 0.75, unit: "cup"),
            .init(name: "Crispy Fried Onions", quantity: 1, unit: "unit"),
        ],
        steps: [
            "Cook ¾ cup jasmine rice. Roughly chop ¼ oz cilantro. Quarter 1 lime.",
            "Cook 10 oz ground pork in a large pan until browned, 5 minutes.",
            "Serve the pork over the rice, topped with cilantro, crispy fried onions, and a squeeze of lime.",
        ])

    /// The week's third dinner: cilantro and lime again, so the pork bowls keep some for it.
    static let lettuceCups = QARecipeFixture(
        name: "Thai Chicken Lettuce Cups", imageURL: photos + "6267fa613f1203a0fa0c0004-bcdc9530.jpg",
        ingredients: [
            .init(name: "Cilantro", quantity: 0.25, unit: "ounce"),
            .init(name: "Lime", quantity: 1, unit: "unit"),
            .init(name: "Ground Chicken", quantity: 10, unit: "ounce"),
            .init(name: "Butter Lettuce", quantity: 1, unit: "unit"),
        ],
        steps: [
            "Roughly chop ¼ oz cilantro. Halve 1 lime. Separate 1 butter lettuce into leaves.",
            "Cook 10 oz ground chicken in a large pan until cooked through, 6 minutes.",
            "Fill the lettuce leaves with chicken and top with cilantro and a squeeze of lime.",
        ])

    /// Merrill's dinner on Nov 23 (TestFlight 120): a pasta with a photo, 13 ingredients, salt
    /// and pepper with no amount, and butter that a late step adds "to the pan with the sauce".
    /// The steps are written for the test, in the meal kit's style.
    static let lemonPenne = QARecipeFixture(
        name: "Chicken Penne al Limone",
        imageURL: "https://img.hellofresh.com/f_auto,fl_lossy,q_auto,w_1200/hellofresh_s3/image/"
            + "63853599929fb724f40ed140-e3d4003e.jpg",
        ingredients: [
            .init(name: "Garlic", quantity: 1, unit: "clove"),
            .init(name: "Lemon", quantity: 1, unit: "unit"),
            .init(name: "Penne Pasta", quantity: 6, unit: "ounce"),
            .init(name: "Cream Sauce Base", quantity: 4, unit: "ounce"),
            .init(name: "Zucchini", quantity: 1, unit: "unit"),
            .init(name: "Parsley", quantity: 0.25, unit: "ounce"),
            .init(name: "Chicken Breast Strips", quantity: 10, unit: "ounce"),
            .init(name: "Parmesan Cheese", quantity: 3, unit: "tablespoon"),
            .init(name: "Olive Oil", quantity: 1, unit: "teaspoon"),
            .init(name: "Butter", quantity: 2, unit: "tablespoon"),
            .init(name: "Salt", quantity: nil, unit: ""),
            .init(name: "Pepper", quantity: nil, unit: ""),
            .init(name: "Cooking Oil", quantity: 2, unit: "teaspoon"),
        ],
        steps: [
            "Bring a large pot of salted water to a boil. Thinly slice 1 clove garlic. Quarter 1 zucchini "
                + "lengthwise, then cut into pieces. Zest and quarter 1 lemon. Chop ¼ oz parsley.",
            "Warm a drizzle of olive oil in a large pan over medium heat. Add garlic and cook until golden, "
                + "1 minute. Move garlic to a plate.",
            "Add 6 oz penne to the boiling water and cook until al dente, 9 to 11 minutes. Keep 1 cup pasta "
                + "cooking water, then drain. Meanwhile, heat a drizzle of oil in the same pan. Add zucchini "
                + "and cook until golden, 5 minutes. Season with salt and pepper.",
            "Pat 10 oz chicken dry and season with salt and pepper. Heat a drizzle of oil in the pan. Add "
                + "chicken and cook until cooked through, 4 to 6 minutes.",
            "Stir in 4 oz cream sauce base, ¼ cup pasta cooking water, and a squeeze of lemon. Cook until "
                + "thickened, 2 minutes.",
            "Add drained penne, garlic, zucchini, 1 ½ Tbsp Parmesan, half the parsley, and 2 Tbsp butter "
                + "to the pan with the sauce. Toss and season with salt and pepper. Top with the rest of "
                + "the Parmesan and parsley.",
        ])

    /// Timers that share a name (issue 5, build 150): two steps cook the pasta, and one step has
    /// two times and nothing named, so both are that step's. Every tapped time is its own timer.
    static let timerTwins = QARecipeFixture(
        name: "Buttered Penne",
        imageURL: lemonPenne.imageURL,
        ingredients: [
            .init(name: "Penne Pasta", quantity: 6, unit: "ounce"),
            .init(name: "Butter", quantity: 2, unit: "tablespoon"),
            .init(name: "Salt", quantity: nil, unit: ""),
        ],
        steps: [
            "Bring a pot of salted water to a boil. Add the pasta and cook, 8 minutes. Drain.",
            "Melt the butter in the pot. Return the pasta and toss to coat, 2 minutes.",
            "Cover and let it sit off the heat, 3 minutes. Stir, then let it rest, 4 minutes more.",
        ])

    /// A long recipe for the recipe card (build 144): six steps, the fifth long, in paragraphs,
    /// with a list of what it stirs in and "Taste and season with", like the pork chop recipes
    /// whose step was cut on Merrill's iPad (build 143). Its fourth step has no photo.
    static let recipeCardLongPork: QARecipeFixture = {
        var pork = QARecipeFixture(
            name: "Pork Chops with Pan Gravy",
            imageURL: "https://img.hellofresh.com/f_auto,fl_lossy,q_auto,w_1200/hellofresh_s3/image/"
                + "6267fa613f1203a0fa0c0004-bcdc9530.jpg",
            ingredients: [
                .init(name: "Potatoes", quantity: 12, unit: "ounce"),
                .init(name: "Shallot", quantity: 1, unit: "unit"),
                .init(name: "Garlic", quantity: 2, unit: "clove"),
                .init(name: "Green Beans", quantity: 6, unit: "ounce"),
                .init(name: "Butter", quantity: 3, unit: "tablespoon"),
                .init(name: "Sour Cream", quantity: 4, unit: "tablespoon"),
                .init(name: "Pork Chops", quantity: 12, unit: "ounce"),
                .init(name: "Chicken Stock Concentrate", quantity: 1, unit: "unit"),
                .init(name: "Cream Cheese", quantity: 2, unit: "tablespoon"),
                .init(name: "Dijon Mustard", quantity: 1, unit: "teaspoon"),
                .init(name: "Salt", quantity: nil, unit: ""),
                .init(name: "Pepper", quantity: nil, unit: ""),
                .init(name: "Cooking Oil", quantity: 2, unit: "teaspoon"),
            ],
            steps: [
                "Bring a large pot of salted water to a boil. Peel and dice 12 oz potatoes into ½-inch pieces. "
                    + "Halve, peel, and finely chop 1 shallot. Mince 2 cloves garlic. Trim 6 oz green beans.",
                "Add potatoes to the boiling water and cook until tender, 12 to 15 minutes. Drain and return "
                    + "to pot. Mash with 2 Tbsp butter and 4 Tbsp sour cream until smooth. Taste and season "
                    + "with salt and pepper. Keep covered.",
                "Pat 12 oz pork chops dry and season all over with salt and pepper. Heat a drizzle of oil in "
                    + "a large pan over medium-high heat. Add pork and cook until browned and cooked through, "
                    + "4 to 6 minutes per side. Move to a plate.",
                "Heat a drizzle of oil in a second pan over medium-high heat. Add green beans and cook, "
                    + "stirring, until browned and tender, 5 to 7 minutes. Add half the garlic and cook until "
                    + "fragrant, 1 minute. Season with salt and pepper.",
                "Heat a drizzle of oil in pan used for pork over medium-low heat. Add shallot and remaining "
                    + "garlic and cook, stirring, until lightly browned, 1 to 2 minutes.\nStir in ¼ cup water, "
                    + "1 chicken stock concentrate, 2 Tbsp cream cheese, and 1 tsp Dijon mustard. Cook, "
                    + "whisking constantly, until gravy is smooth and has slightly thickened, 2 to 3 minutes."
                    + "\nStir in 1 Tbsp butter and any resting juices from the plate. Taste and season with "
                    + "salt and pepper.",
                "Divide pork, mashed potatoes, and green beans between plates. Spoon gravy over pork and serve.",
            ])
        pork.stepImageURLs = [
            photos + "6267fa613f1203a0fa0c0004-bcdc9530.jpg",
            photos + "61b0ce0f809c10443510ca79-4a350b59-b64de001.jpg",
            photos + "5fa06a5f20b9661c0d5e342f-9d881539-9859fadd.jpg",
            nil,
            photos + "63853599929fb724f40ed140-e3d4003e.jpg",
            photos + "6267fa613f1203a0fa0c0004-bcdc9530.jpg",
        ]
        return pork
    }()

    /// The same six steps with two long ones, one in each row: the card in issue 33's screenshots.
    static let recipeCardTwoLong: QARecipeFixture = {
        var pork = recipeCardLongPork
        pork.steps[1] =
            "Add potatoes to the boiling water and cook until tender, 12 to 15 minutes. Drain and return "
            + "to pot. Cover and keep warm.\nHeat a drizzle of oil in a small pan over medium heat. Add half "
            + "the garlic and cook, stirring, until fragrant, 1 minute. Take the pan off the heat.\nMash "
            + "potatoes with 2 Tbsp butter, 4 Tbsp sour cream, and the garlic from the pan until smooth. If "
            + "they seem stiff, stir in a splash of water. Taste and season with salt and pepper. Keep covered "
            + "until it's time to serve."
        return pork
    }()

    /// Seven steps with two long ones (4 and 5, three short paragraphs each): the printed card's
    /// 4 by 2 grid, with the side panel as its first box (issue 33).
    static let recipeCardSeven: QARecipeFixture = {
        var pork = recipeCardTwoLong
        pork.steps = [
            pork.steps[0],
            pork.steps[1],
            "Pat 12 oz pork chops dry and season all over with salt and pepper.",
            "Heat a drizzle of oil in a large pan over medium-high heat. Add pork and cook until browned, "
                + "4 to 6 minutes per side.\nMove to a plate and keep warm.\nWipe the pan out and put it back on "
                + "the heat for the gravy.",
            pork.steps[4],
            "Heat a drizzle of oil in a second pan over medium-high heat. Add green beans and cook, stirring, "
                + "until browned and tender, 5 to 7 minutes. Season with salt and pepper.",
            pork.steps[5],
        ]
        pork.stepImageURLs = (0..<7).map { pork.stepImageURLs.indices.contains($0) ? pork.stepImageURLs[$0] : nil }
        return pork
    }()

    /// The step of `recipeCardVeryLong` that's too long for its box at the smallest text.
    static let veryLongStep = 4

    /// A made-up recipe whose fourth step is about 450 words, taller than a 13-inch iPad at the
    /// largest text, so its box scrolls inside; the rest are ordinary (issue 33).
    static let recipeCardVeryLong = QARecipeFixture(
        name: "Imaginary Sunday Stew",
        imageURL: lemonPenne.imageURL,
        ingredients: [
            .init(name: "Carrots", quantity: 3, unit: "unit"),
            .init(name: "Potatoes", quantity: 12, unit: "ounce"),
            .init(name: "Butter", quantity: 2, unit: "tablespoon"),
            .init(name: "Salt", quantity: nil, unit: ""),
        ],
        steps: [
            "Peel and slice 3 carrots. Peel 12 oz potatoes and cut them into 1-inch pieces.",
            "Melt 2 Tbsp butter in a large pot over medium heat. Add the carrots and cook, stirring, 5 minutes.",
            "Add the potatoes and a big pinch of salt. Pour in enough water to cover everything.",
            Array(
                repeating: "Stir the pot slowly from the bottom so nothing sticks, then taste the broth and add a "
                    + "little salt if it needs it. Lower the heat when it bubbles hard, and raise it when it stops.",
                count: 12
            ).joined(separator: " "),
            "Cover and let it rest off the heat, 10 minutes. Skim anything that has risen to the top.",
            "Spoon the stew into bowls and serve.",
        ])

    /// The recipe card (build 139): Chicken Penne al Limone's six steps, each with a photo of its
    /// own but the fourth, so a step without one is laid out beside the rest.
    static let recipeCardPenne: QARecipeFixture = {
        var penne = lemonPenne
        penne.stepImageURLs = [
            photos + "63853599929fb724f40ed140-e3d4003e.jpg",
            photos + "6267fa613f1203a0fa0c0004-bcdc9530.jpg",
            photos + "61b0ce0f809c10443510ca79-4a350b59-b64de001.jpg",
            nil,
            photos + "5fa06a5f20b9661c0d5e342f-9d881539-9859fadd.jpg",
            photos + "63853599929fb724f40ed140-e3d4003e.jpg",
        ]
        return penne
    }()
}
