import Foundation
import Testing

@testable import DinnerOS

nonisolated enum LeftoverFixtures {
    static let overviewJSON = Data(
        #"""
        {"default":"keep",
         "choices":[{"key":"rice","name":"Rice","choice":"dont_keep","updatedAt":"2026-11-30T18:30:00Z"}],
         "items":[
           {"key":"crushed tomatoes","name":"Crushed Tomatoes","choice":"ask","source":"suggested","once":null},
           {"key":"rice","name":"Rice","choice":"dont_keep","source":"yours","once":null},
           {"key":"salt","name":"Salt","choice":"keep","source":"suggested","once":"keep"},
           {"key":"thyme","name":"Thyme","choice":"later","source":"someday","once":"maybe"}],
         "keepWhatsLeft":[{"key":"crushed tomatoes","name":"Crushed Tomatoes","choice":"ask","source":"suggested","once":null}]}
        """#.utf8)

    static let mealJSON = Data(
        #"""
        {"items":[{"itemId":"p1","key":"crushed tomatoes","name":"Crushed Tomatoes","choice":"ask","source":"suggested"},
                  {"itemId":"p2","key":"rice","name":"Rice","choice":"dont_keep","source":"yours"}]}
        """#.utf8)
}

/// Keep leftovers or not (Merrill, build 124): the wire types, the calls, the store's choices
/// with changes not sent yet, and its offline queue.
@MainActor
struct LeftoversTests {
    private func store(_ transport: StubTransport, defaults: UserDefaults) async throws -> LeftoversStore {
        let client = APIClient(baseURL: try #require(URL(string: Fixtures.baseURLString)), transport: transport)
        let stored = StoredSession(tokens: Fixtures.tokens(), user: Fixtures.user)
        let session = AuthSession(api: AuthAPI(client: client), store: InMemoryTokenStore(session: stored))
        await session.restore()
        return LeftoversStore(session: session, api: PantryAPI(client: client), defaults: defaults)
    }

    private func freshDefaults() throws -> UserDefaults {
        let name = "leftovers-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // MARK: - Wire types

    @Test func decodesTheOverviewLeniently() throws {
        let overview = try JSONCoding.makeDecoder().decode(LeftoverOverview.self, from: LeftoverFixtures.overviewJSON)
        #expect(overview.defaultChoice == .keep)
        #expect(overview.choices.map(\.name) == ["Rice"])
        #expect(overview.items.count == 4)
        #expect(overview.items[2].once == .keep)
        // A value this build doesn't know falls back instead of failing the screen.
        #expect(
            overview.items[3].choice == .keep && overview.items[3].source == .suggested && overview.items[3].once == nil
        )
        #expect(overview.keepWhatsLeft.map(\.key) == ["crushed tomatoes"])
        let empty = try JSONCoding.makeDecoder().decode(LeftoverOverview.self, from: Data("{}".utf8))
        #expect(empty == LeftoverOverview())
    }

    @Test func choicesReadPlainly() {
        #expect(LeftoverChoice.allCases.map(\.title) == ["Keep in Pantry", "Ask me", "Don’t keep"])
        #expect(LeftoverChoice.dontKeep.rawValue == "dont_keep")
        #expect(!PantryLeftoversSection.footer(.dontKeep).contains("dont"))
    }

    @Test func keysMatchTheServers() {
        #expect(LeftoverKey.normalize("Crème Fraîche") == "creme fraiche")
        #expect(LeftoverKey.normalize("  Fire-Roasted   Tomatoes ") == "fire roasted tomatoes")
        #expect(LeftoverKey.normalize("Mac & Cheese") == "mac and cheese")
        #expect(LeftoverKey.normalize("Za'atar") == "za'atar")
        #expect(LeftoverKey.normalize("Jalapeño (diced)") == "jalapeno diced")
    }

    @Test func aCookedEventCarriesTheAnswers() throws {
        let entry = PlanEntry(
            id: "e1", recipe: PlanEntryRecipe(id: "r1", name: "Chili", imageURLString: nil), day: nil,
            date: "2026-11-30", servings: 2, note: "", addedBy: "u", addedAt: .now)
        let payload = RecipeCookedPayload(entry: entry, leftovers: ["crushed tomatoes": .toss, "rice": .keep])
        let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        #expect(json.contains(#""leftovers":{"#) && json.contains(#""crushed tomatoes":"toss""#))
        let plain = String(decoding: try JSONEncoder().encode(RecipeCookedPayload(entry: entry)), as: UTF8.self)
        #expect(!plain.contains("leftovers"), "no answers, no field")
    }

    @Test func madeSheetStartsFromTheChoice() {
        let ask = MealLeftover(itemID: "p1", key: "a", name: "A", choice: .ask)
        let toss = MealLeftover(itemID: "p2", key: "b", name: "B", choice: .dontKeep)
        #expect(MadeLeftoversSheet.start(ask) == nil, "Ask is asked")
        #expect(MadeLeftoversSheet.start(toss) == .toss, "Don't keep starts on Toss it")
    }

    // MARK: - Calls

    @Test func callsUseThePantryLeftoverPaths() async throws {
        let transport = StubTransport { request in
            switch (request.httpMethod, request.url?.path() ?? "") {
            case ("GET", let path) where path.hasSuffix("/meal"): (200, LeftoverFixtures.mealJSON)
            case ("DELETE", _): (204, Data())
            case ("PUT", let path) where path.hasSuffix("/items"): (200, Data("{}".utf8))
            default: (200, LeftoverFixtures.overviewJSON)
            }
        }
        let client = APIClient(baseURL: try #require(URL(string: Fixtures.baseURLString)), transport: transport)
        let api = PantryAPI(client: client)
        let base = "/api/v1/households/h1/pantry/leftovers"
        _ = try await api.leftovers(householdID: "h1", accessToken: "t")
        #expect(transport.requests.last?.url?.path() == base)
        _ = try await api.setLeftoverDefault(householdID: "h1", choice: .ask, accessToken: "t")
        #expect(transport.requests.last?.httpMethod == "PUT")
        #expect(
            String(decoding: try #require(transport.requests.last?.httpBody), as: UTF8.self) == #"{"default":"ask"}"#)
        try await api.setLeftoverChoice(householdID: "h1", name: "Rice", choice: .dontKeep, accessToken: "t")
        #expect(transport.requests.last?.url?.path() == base + "/items")
        try await api.removeLeftoverChoice(householdID: "h1", name: "Rice", accessToken: "t")
        #expect(transport.requests.last?.httpMethod == "DELETE")
        try await api.answerKeepWhatsLeft(
            householdID: "h1", request: AnswerKeepWhatsLeftRequest(name: "Rice", keep: false, remember: true),
            accessToken: "t")
        #expect(transport.requests.last?.url?.path() == base + "/answers")
        let meal = try await api.mealLeftovers(
            householdID: "h1", recipeID: "r1", entryID: "e1", servings: 2, accessToken: "t")
        #expect(meal.map(\.itemID) == ["p1", "p2"] && meal[1].choice == .dontKeep)
        #expect(transport.requests.last?.url?.query()?.contains("servings=2") == true)
    }

    // MARK: - Store

    @Test func theStoreDecidesWithTheServerAndWhatsNotSentYet() async throws {
        let transport = StubTransport { request in
            if request.httpMethod == "GET" { return (200, LeftoverFixtures.overviewJSON) }
            throw URLError(.notConnectedToInternet)
        }
        let store = try await store(transport, defaults: try freshDefaults())
        await store.load(householdID: "household-1")
        #expect(store.choice(for: "Crushed Tomatoes") == .ask)
        #expect(store.choice(for: "rice") == .dontKeep)
        #expect(store.choice(for: "Something New") == .keep)

        // Offline changes show at once.
        await store.setChoice(.keep, for: "Crushed Tomatoes")
        #expect(store.choice(for: "crushed tomatoes") == .keep)
        #expect(store.choices.map(\.name) == ["Crushed Tomatoes", "Rice"])
        await store.removeChoice(for: "Rice")
        #expect(store.choices.map(\.name) == ["Crushed Tomatoes"])
        #expect(store.choice(for: "Rice") == .keep)
        await store.setDefault(.dontKeep)
        #expect(store.defaultChoice == .dontKeep)
        #expect(store.choice(for: "Something New") == .dontKeep)
        #expect(store.choice(for: "Crushed Tomatoes") == .keep, "the item's own choice wins")
        // An answered "Keep what's left?" leaves the list.
        #expect(store.keepWhatsLeft.map(\.key) == ["crushed tomatoes"])
        await store.answer("Crushed Tomatoes", keep: false, remember: false)
        #expect(store.keepWhatsLeft.isEmpty)
        #expect(store.pending.count == 4)
    }

    /// Hark's build 136 review: removing one item from Household > Leftovers looked like it
    /// flipped another. Each row keeps its own choice by key; the removed one goes back to what
    /// Every item decides for it (a can under Keep in Pantry still asks).
    @Test func removingOneChoiceLeavesTheOthers() async throws {
        let transport = StubTransport { request in
            if request.httpMethod == "GET" { return (200, LeftoverFixtures.overviewJSON) }
            throw URLError(.notConnectedToInternet)
        }
        let store = try await store(transport, defaults: try freshDefaults())
        await store.load(householdID: "household-1")
        await store.setChoice(.dontKeep, for: "Crushed Tomatoes")
        await store.setChoice(.keep, for: "Jasmine Rice")
        await store.setChoice(.ask, for: "Jasmine Rice")
        let before = Dictionary(uniqueKeysWithValues: store.choices.map { ($0.key, $0.choice) })
        await store.removeChoice(for: "Crushed Tomatoes")
        let after = Dictionary(uniqueKeysWithValues: store.choices.map { ($0.key, $0.choice) })
        #expect(after["crushed tomatoes"] == nil)
        #expect(after["jasmine rice"] == .ask)
        #expect(after["rice"] == before["rice"])
        #expect(store.defaultChoice == .keep)
        // Under Keep in Pantry, a can goes back to asking (the server's suggestion).
        #expect(store.choice(for: "Crushed Tomatoes") == .ask)
        #expect(store.choice(for: "Jasmine Rice") == .ask)
    }

    @Test func changesMadeOfflineWaitAndThenGo() async throws {
        let online = OnlineFlag()
        let transport = StubTransport { request in
            guard online.isOn else { throw URLError(.notConnectedToInternet) }
            if request.httpMethod == "DELETE" { return (204, Data()) }
            return (200, LeftoverFixtures.overviewJSON)
        }
        let defaults = try freshDefaults()
        let store = try await store(transport, defaults: defaults)
        await store.load(householdID: "household-1")
        await store.setChoice(.dontKeep, for: "Crushed Tomatoes")
        await store.answer("Coconut Milk", keep: true, remember: true)
        #expect(store.pending.count == 2)
        #expect(store.choices.contains { $0.key == "coconut milk" && $0.choice == .keep })

        // The queue outlives the app.
        let reopened = try await self.store(transport, defaults: defaults)
        #expect(reopened.pending.count == 2)

        online.turnOn()
        await reopened.flush()
        #expect(reopened.pending.isEmpty)
        #expect(defaults.data(forKey: LeftoversStore.pendingKey) == nil)
        let base = "/api/v1/households/household-1/pantry/leftovers"
        let sent = transport.requests.filter { $0.httpMethod != "GET" }.compactMap { $0.url?.path() }
        #expect(Array(sent.suffix(2)) == [base + "/items", base + "/answers"])
    }

    @Test func aRefusedChangeIsDroppedAndSaysSo() async throws {
        let transport = StubTransport { request in
            if request.httpMethod == "GET" { return (200, LeftoverFixtures.overviewJSON) }
            return (403, Data(#"{"error":{"code":"forbidden","message":"no"}}"#.utf8))
        }
        let store = try await store(transport, defaults: try freshDefaults())
        await store.load(householdID: "household-1")
        await store.setDefault(.ask)
        #expect(store.pending.isEmpty)
        #expect(store.errorMessage == "That change didn’t save. Try again.")
        #expect(store.defaultChoice == .keep)
    }

    /// I Made It's Remember this runs before anything loaded the choices (the Menu tab): it names
    /// the household itself, and the change still goes (build 124 QA: it was dropped).
    @Test func aChoiceBeforeAnyLoadStillGoes() async throws {
        let transport = StubTransport { request in
            request.httpMethod == "GET" ? (200, LeftoverFixtures.overviewJSON) : (200, Data("{}".utf8))
        }
        let store = try await store(transport, defaults: try freshDefaults())
        #expect(store.householdID == nil)
        await store.setChoice(.keep, for: "Parmesan", householdID: "household-1")
        let put = transport.requests.filter { $0.httpMethod == "PUT" }.compactMap { $0.url?.path() }
        #expect(put == ["/api/v1/households/household-1/pantry/leftovers/items"])
        #expect(store.pending.isEmpty)
    }

    @Test func mealLeftoversAreEmptyWhenTheyCantBeHad() async throws {
        let transport = StubTransport { _ in throw URLError(.notConnectedToInternet) }
        let store = try await store(transport, defaults: try freshDefaults())
        let items = await store.mealLeftovers(householdID: "h1", recipeID: "r1", entryID: "e1", servings: 2)
        #expect(items.isEmpty)
    }
}
