import Foundation
import Synchronization
import Testing

@testable import DinnerOS

/// "Pick Ingredients to Use Up": the API's answer, which pantry items can be picked, search and
/// its no-results state, the chips, and the store's save, clear and suggest-again.
struct UseIngredientsTests {
    // 2026-12-05 12:00 UTC.
    private static let today = Date(timeIntervalSince1970: 1_796_472_000)
    private static let gmt = TimeZone.gmt

    private static func item(
        _ id: String, _ name: String, status: PantryStatus = .inStock, expiresOn: String? = nil,
        storedOn: String? = nil
    ) -> PantryItem {
        var item = PantryFixtures.item(id: id, name: name, status: status, expiresOn: expiresOn)
        item.storedOn = storedOn
        return item
    }

    private static let pantry: [PantryItem] = [
        item("p-chives", "Chives", expiresOn: "2026-12-09"),
        item("p-asparagus", "Asparagus", expiresOn: "2026-12-07"),
        item("p-jalapeno", "Jalapeño"),
        item("p-milk", "Whole Milk", expiresOn: "2026-12-01"),
        item("p-spinach", "Spinach", expiresOn: "2026-12-03", storedOn: "2026-11-28"),
        item("p-lemon", "Lemon", status: .low),
        item("p-rice", "Rice", status: .out),
    ]

    // MARK: Decoding

    @Test func decodesTheAnswerWithAndWithoutAmounts() throws {
        let json = Data(
            #"""
            {"items":[
              {"pantryItemId":"p-asparagus","name":"Asparagus","quantity":"1","unit":"lb"},
              {"pantryItemId":"p-chives","name":"Chives","quantity":null,"unit":null},
              {"pantryItemId":"p-lemon","name":"Lemon","quantity":"","unit":""},
              {"pantryItemId":"p-salt","name":"Salt"}
            ]}
            """#.utf8)
        let decoded = try JSONCoding.makeDecoder().decode(AutopilotUseIngredients.self, from: json)
        #expect(decoded.pantryItemIDs == ["p-asparagus", "p-chives", "p-lemon", "p-salt"])
        let expected = AutopilotUseIngredient(
            pantryItemID: "p-asparagus", name: "Asparagus", quantity: "1", unit: "lb")
        #expect(decoded.items[0] == expected)
        #expect(decoded.items[1].quantity == nil && decoded.items[1].unit == nil)
        #expect(decoded.items[2].quantity == nil && decoded.items[2].unit == nil)
        #expect(decoded.items[3].quantity == nil)
        #expect(decoded.summary == "Using up: asparagus, chives, lemon, salt")
    }

    @Test func anEmptyOrMissingListIsNothingPicked() throws {
        let decoder = JSONCoding.makeDecoder()
        let empty = try decoder.decode(AutopilotUseIngredients.self, from: Data(#"{"items":[]}"#.utf8))
        let missing = try decoder.decode(AutopilotUseIngredients.self, from: Data("{}".utf8))
        #expect(empty == .empty && missing == .empty)
        #expect(empty.summary == nil)
    }

    @Test func theRequestSendsPantryItemIDs() throws {
        let data = try JSONEncoder().encode(AutopilotUseIngredientsRequest(pantryItemIDs: ["a", "b"]))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["pantryItemIds"] as? [String] == ["a", "b"])
    }

    // MARK: What can be picked

    @Test func onlyInStockItemsWithinTheirDateArePickable() {
        let names = UseIngredientsSelection.selectable(Self.pantry, today: Self.today, timeZone: Self.gmt)
            .map(\.displayName)
        // Expired milk, spinach past its best-by date, low lemon and out-of-stock rice aren't offered.
        #expect(names == ["Asparagus", "Chives", "Jalapeño"])
    }

    @Test func anItemDatedTodayIsStillPickable() {
        let item = Self.item("p-1", "Cream", expiresOn: "2026-12-05")
        #expect(item.canBeUsedUp(today: Self.today, timeZone: Self.gmt))
        let yesterday = Self.item("p-2", "Cream", expiresOn: "2026-12-04")
        #expect(!yesterday.canBeUsedUp(today: Self.today, timeZone: Self.gmt))
    }

    // MARK: Search

    @Test func searchFindsPickableItemsIgnoringCaseAndAccents() {
        var selection = UseIngredientsSelection()
        selection.search = "ASP"
        #expect(selection.results(in: Self.pantry, today: Self.today, timeZone: Self.gmt).map(\.id) == ["p-asparagus"])
        selection.search = "jalapeno"
        #expect(selection.results(in: Self.pantry, today: Self.today, timeZone: Self.gmt).map(\.id) == ["p-jalapeno"])
        #expect(selection.noResultsQuery(in: Self.pantry, today: Self.today, timeZone: Self.gmt) == nil)
    }

    @Test func aSearchWithNoMatchOffersToAddIt() {
        var selection = UseIngredientsSelection()
        selection.search = "  zucchini "
        #expect(selection.results(in: Self.pantry, today: Self.today, timeZone: Self.gmt).isEmpty)
        #expect(selection.noResultsQuery(in: Self.pantry, today: Self.today, timeZone: Self.gmt) == "zucchini")
    }

    @Test func anExpiredItemDoesntCountAsAMatch() {
        var selection = UseIngredientsSelection()
        selection.search = "milk"
        #expect(selection.noResultsQuery(in: Self.pantry, today: Self.today, timeZone: Self.gmt) == "milk")
    }

    @Test func aBlankSearchShowsEverythingPickable() {
        var selection = UseIngredientsSelection()
        selection.search = "   "
        #expect(selection.results(in: Self.pantry, today: Self.today, timeZone: Self.gmt).count == 3)
        #expect(selection.noResultsQuery(in: Self.pantry, today: Self.today, timeZone: Self.gmt) == nil)
        #expect(selection.noResultsQuery(in: [], today: Self.today, timeZone: Self.gmt) == nil)
    }

    // MARK: Chips

    @Test func chipsFollowPicksInOrderAndComeOff() throws {
        var selection = UseIngredientsSelection()
        let asparagus = try #require(Self.pantry.first { $0.id == "p-asparagus" })
        let chives = try #require(Self.pantry.first { $0.id == "p-chives" })
        selection.select(chives)
        selection.toggle(asparagus)
        selection.select(chives)
        #expect(selection.chips(in: Self.pantry).map(\.name) == ["Chives", "Asparagus"])
        #expect(selection.isSelected("p-asparagus"))

        selection.remove("p-chives")
        let chip = UseIngredientsSelection.Chip(id: "p-asparagus", name: "Asparagus")
        #expect(selection.chips(in: Self.pantry) == [chip])
        selection.toggle(asparagus)
        #expect(selection.chips(in: Self.pantry).isEmpty)
        #expect(!selection.isSelected("p-asparagus"))
    }

    @Test func savedPicksShowBeforeThePantryLoads() {
        let saved = AutopilotUseIngredients(items: [
            AutopilotUseIngredient(pantryItemID: "p-asparagus", name: "Asparagus", quantity: "1", unit: "lb"),
            AutopilotUseIngredient(pantryItemID: "p-gone", name: "Leeks"),
        ])
        let selection = UseIngredientsSelection(saved: saved)
        #expect(selection.chips(in: []).map(\.name) == ["Asparagus", "Leeks"])
        // The pantry's current name wins once it's loaded.
        let renamed = [Self.item("p-asparagus", "Green Asparagus")]
        #expect(selection.chips(in: renamed).map(\.name) == ["Green Asparagus", "Leeks"])
        #expect(!selection.differs(from: saved))
        #expect(selection.differs(from: .empty))
    }

    @Test func atMostTenCanBePicked() {
        var selection = UseIngredientsSelection()
        for index in 0..<12 {
            selection.select(Self.item("p-\(index)", "Item \(index)"))
        }
        #expect(selection.selectedIDs.count == AutopilotUseIngredients.maxItems)
        #expect(selection.isFull)
        selection.remove("p-0")
        #expect(!selection.isFull)
    }

    @Test func picksInAnotherOrderAreTheSame() {
        let saved = AutopilotUseIngredients(items: [
            AutopilotUseIngredient(pantryItemID: "a", name: "A"), AutopilotUseIngredient(pantryItemID: "b", name: "B"),
        ])
        var selection = UseIngredientsSelection(saved: saved)
        selection.remove("a")
        selection.select(Self.item("a", "A"))
        #expect(selection.selectedIDs == ["b", "a"])
        #expect(!selection.differs(from: saved))
    }

    // MARK: Store

    /// The Autopilot fake plus the use-ingredients routes, and a switch that makes the phone
    /// offline.
    nonisolated private final class Server: Sendable {
        let autopilot = FakeAutopilotServer()
        private let state = Mutex<(picks: [String: [String]], offline: Bool, log: [String])>(([:], false, []))
        static let names = ["p-asparagus": "Asparagus", "p-chives": "Chives"]

        var log: [String] { state.withLock { $0.log } }
        func goOffline(_ offline: Bool = true) { state.withLock { $0.offline = offline } }

        func handle(_ request: URLRequest) throws -> (status: Int, body: Data) {
            let path = request.url?.path() ?? ""
            let method = request.httpMethod ?? "GET"
            let offline = state.withLock { state -> Bool in
                let prefix = "/api/v1/households/household-1/autopilot"
                state.log.append("\(method) \(path.replacingOccurrences(of: prefix, with: ""))")
                return state.offline
            }
            if offline { throw URLError(.notConnectedToInternet) }
            guard path.hasSuffix("/use-ingredients") else { return autopilot.handle(request) }
            let week = path.split(separator: "/").dropLast().last.map(String.init) ?? ""
            switch method {
            case "PUT":
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                let ids = (body?["pantryItemIds"] as? [String] ?? []).filter { Self.names[$0] != nil }
                state.withLock { $0.picks[week] = ids }
                return (200, Self.json(ids))
            case "DELETE":
                state.withLock { $0.picks[week] = nil }
                return (204, Data())
            default:
                return (200, Self.json(state.withLock { $0.picks[week] ?? [] }))
            }
        }

        private static func json(_ ids: [String]) -> Data {
            let items = ids.map { ["pantryItemId": $0, "name": names[$0] ?? "", "quantity": "1", "unit": "lb"] }
            return (try? JSONSerialization.data(withJSONObject: ["items": items])) ?? Data()
        }
    }

    private let week = ISOWeek("2026-W38") ?? .current(in: .gmt, weekStartsOn: .mon)

    @MainActor
    private func store(_ server: Server) async throws -> AutopilotStore {
        let transport = StubTransport { request in try server.handle(request) }
        let client = APIClient(baseURL: try #require(URL(string: Fixtures.baseURLString)), transport: transport)
        let stored = StoredSession(tokens: Fixtures.tokens(), user: Fixtures.user)
        let session = AuthSession(api: AuthAPI(client: client), store: InMemoryTokenStore(session: stored))
        await session.restore()
        let store = AutopilotStore(
            session: session, api: AutopilotAPI(client: client), prompts: InMemoryAutopilotPrompts())
        store.now = { Date(timeIntervalSince1970: 1_789_300_800) }
        store.timeZone = { .gmt }
        await store.activate(householdID: "household-1")
        await store.showWeek(week, householdID: "household-1")
        return store
    }

    @MainActor
    @Test func savingPicksSuggestsTheWeekAgainAndKeepsThem() async throws {
        let server = Server()
        let store = try await store(server)
        await store.loadUseIngredients(week: week)
        #expect(store.useIngredients(for: week) == .empty)

        // An unknown item is dropped by the server; the answer is what's shown.
        try await store.useIngredientsAndSuggest(["p-asparagus", "p-chives", "p-unknown"], week: week)
        #expect(store.useIngredients(for: week).pantryItemIDs == ["p-asparagus", "p-chives"])
        #expect(store.useIngredients(for: week).summary == "Using up: asparagus, chives")
        let tail = server.log.suffix(2)
        #expect(Array(tail) == ["PUT /weeks/2026-W38/use-ingredients", "POST /weeks/2026-W38/generate"])
        #expect(store.pendingProposal != nil)

        // Kept for the week: loading again reads them back; another week has none.
        await store.loadUseIngredients(week: week)
        #expect(store.useIngredients(for: week).items.count == 2)
        let other = ISOWeek("2026-W39") ?? week
        #expect(store.useIngredients(for: other) == .empty)
    }

    @MainActor
    @Test func clearingPicksSuggestsTheWeekAgainWithoutThem() async throws {
        let server = Server()
        let store = try await store(server)
        try await store.saveUseIngredients(["p-asparagus"], week: week)
        try await store.clearUseIngredientsAndSuggest(week: week)
        #expect(store.useIngredients(for: week) == .empty)
        #expect(
            Array(server.log.suffix(2)) == ["DELETE /weeks/2026-W38/use-ingredients", "POST /weeks/2026-W38/generate"])
    }

    @MainActor
    @Test func offlineSavingFailsAndChangesNothing() async throws {
        let server = Server()
        let store = try await store(server)
        try await store.saveUseIngredients(["p-asparagus"], week: week)
        server.goOffline()
        await #expect(throws: (any Error).self) {
            try await store.useIngredientsAndSuggest(["p-asparagus", "p-chives"], week: week)
        }
        #expect(store.useIngredients(for: week).pantryItemIDs == ["p-asparagus"])
        do {
            try await store.useIngredientsAndSuggest(["p-chives"], week: week)
        } catch {
            #expect(HouseholdStore.message(for: error).contains("offline"))
        }
        // A failed load keeps what's shown.
        await store.loadUseIngredients(week: week)
        #expect(store.useIngredients(for: week).pantryItemIDs == ["p-asparagus"])
    }

    @MainActor
    @Test func anOlderServerWithoutTheRouteHasNoPicks() async throws {
        let transport = StubTransport { request in
            request.url?.path().hasSuffix("/use-ingredients") == true
                ? (404, Fixtures.errorJSON(code: "not_found")) : FakeAutopilotServer().handle(request)
        }
        let client = APIClient(baseURL: try #require(URL(string: Fixtures.baseURLString)), transport: transport)
        let stored = StoredSession(tokens: Fixtures.tokens(), user: Fixtures.user)
        let session = AuthSession(api: AuthAPI(client: client), store: InMemoryTokenStore(session: stored))
        await session.restore()
        let store = AutopilotStore(
            session: session, api: AutopilotAPI(client: client), prompts: InMemoryAutopilotPrompts())
        await store.activate(householdID: "household-1")
        await store.loadUseIngredients(week: week)
        #expect(store.useIngredientsWeek == week)
        #expect(store.useIngredients(for: week) == .empty)
    }
}
