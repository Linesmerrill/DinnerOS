import Foundation
import Testing

@testable import DinnerOS

/// Add to List (decision 769): a recipe's ingredients on the week's list without planning the
/// meal. The request, the offline queue it rides on, the line it makes on the list, and what the
/// planner says.
@MainActor
struct AddToListTests {
    private nonisolated static let addedRecipeJSON = Data(
        #"""
        {"items":[{"id":"r1","week":"2026-W38","ingredientKey":"recipe:recipe-1","name":"Test Kitchen Tacos",
                   "count":1,"fromUsuals":false,"recipeId":"recipe-1","servings":4,"addedBy":"u1",
                   "addedAt":"2026-09-15T18:30:00Z"}]}
        """#.utf8)

    private func freshDefaults() throws -> UserDefaults {
        let name = "add-to-list-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func session(_ client: APIClient) async -> AuthSession {
        let stored = StoredSession(tokens: Fixtures.tokens(), user: Fixtures.user)
        let session = AuthSession(api: AuthAPI(client: client), store: InMemoryTokenStore(session: stored))
        await session.restore()
        return session
    }

    // MARK: - Wire

    @Test func aRecipeIsSentByIDWithItsServingsAndNoNameIsNeeded() throws {
        let item = NewGroceryItem(recipeID: "recipe-1", name: "Test Kitchen Tacos", servings: 4)
        let body = try JSONEncoder().encode(AddGroceryItemsRequest(items: [item], fromUsuals: false))
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let sent = try #require((json["items"] as? [[String: Any]])?.first)

        #expect(sent["recipeId"] as? String == "recipe-1")
        #expect(sent["servings"] as? Int == 4)
        #expect(sent["count"] as? Int == 1)
    }

    @Test func aPlainItemSendsNoRecipeFields() throws {
        let body = try JSONEncoder().encode(NewGroceryItem(name: "Eggs", count: 2))
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])

        #expect(json["recipeId"] == nil)
        #expect(json["servings"] == nil)
    }

    @Test func addsQueuedBeforeAddToListStillLoad() throws {
        // Saved by an earlier build, before items could carry a recipe.
        let saved = Data(
            #"""
            [{"id":"8C2C4A8E-5B1D-4D59-9E8C-0D0A3C2B1A00","householdID":"household-1","week":"2026-W38",
              "request":{"items":[{"name":"Eggs","count":2}],"fromUsuals":false}}]
            """#.utf8)

        let pending = try JSONDecoder().decode([PendingGroceryAdd].self, from: saved)

        #expect(pending.first?.request.items == [NewGroceryItem(name: "Eggs", count: 2)])
    }

    @Test func aListedRecipesLineCanBeTakenOffButIsntAnAddedItem() throws {
        let json = Data(
            #"""
            {"ingredientKey":"i-peas","name":"Frozen Peas","amounts":[],"quantityText":"1 cup","unquantified":false,
             "status":"toBuy","recipes":[{"id":"recipe-1","name":"Shepherd's Pie"}],
             "extras":[{"id":"r1","origin":"listedRecipe","text":"For Shepherd's Pie"}]}
            """#.utf8)
        let item = try JSONDecoder().decode(GroceryItem.self, from: json)

        #expect(item.listedRecipeExtras.map(\.id) == ["r1"])
        #expect(item.addedExtras.isEmpty)
        #expect(item.pairingExtras.isEmpty)
        // Sent and shared like any line, with its amount and its note.
        #expect(GroceryListText.line(for: item, checked: false) == "- [ ] Frozen Peas, 1 cup\n    For Shepherd's Pie")
    }

    // MARK: - Offline

    @Test func addToListMadeOfflineWaitsAndThenGoes() async throws {
        let online = OnlineFlag()
        let transport = StubTransport { request in
            guard online.isOn else { throw URLError(.notConnectedToInternet) }
            return request.httpMethod == "GET" ? (200, UsualsFixtures.usualsJSON) : (200, Self.addedRecipeJSON)
        }
        let client = APIClient(baseURL: try #require(URL(string: Fixtures.baseURLString)), transport: transport)
        let store = UsualsStore(
            session: await session(client), api: ShoppingAPI(client: client), defaults: try freshDefaults())
        let week = try #require(ISOWeek("2026-W38"))

        let outcome = try await store.addRecipe(
            id: "recipe-1", name: "Test Kitchen Tacos", servings: 4, week: week, householdID: "household-1")

        #expect(outcome == .queued)
        let pending = store.pendingItems(for: week, householdID: "household-1")
        #expect(pending == [NewGroceryItem(recipeID: "recipe-1", name: "Test Kitchen Tacos", servings: 4)])

        online.turnOn()
        await store.flush()

        #expect(store.pending.isEmpty)
        let sent = try #require(
            transport.requests(to: "/api/v1/households/household-1/shopping/weeks/2026-W38/items").last?.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect((json["items"] as? [[String: Any]])?.first?["recipeId"] as? String == "recipe-1")
    }

    // MARK: - Planner

    private struct Harness {
        let planner: MealPlanner
        let plans: PlanStore
        let transport: StubTransport
    }

    private func makeHarness() async throws -> Harness {
        let planServer = FakePlanServer()
        let recipeServer = FakeRecipeServer(
            .init(recipes: ["household-1": [.init(id: "recipe-1", name: "Test Kitchen Tacos")]]))
        let transport = StubTransport { request in
            let path = request.url?.path() ?? ""
            if path.contains("/shopping/") {
                return request.httpMethod == "POST" ? (200, Self.addedRecipeJSON) : (204, Data())
            }
            return path.contains("/plans") ? planServer.handle(request) : recipeServer.handle(request)
        }
        let client = APIClient(baseURL: try #require(URL(string: Fixtures.baseURLString)), transport: transport)
        let session = await session(client)
        let plans = PlanStore(session: session, api: PlansAPI(client: client), checks: InMemoryGroceryChecks())
        let library = RecipeLibrary(session: session, api: RecipesAPI(client: client))
        let households = HouseholdPreviewData.store(session: session)
        await plans.activate(householdID: "household-1", timeZone: .gmt, weekStartsOn: .mon)
        await library.activate(householdID: "household-1")
        let planner = MealPlanner(plans: plans, library: library, households: households)
        planner.usuals = UsualsStore(session: session, api: ShoppingAPI(client: client), defaults: try freshDefaults())
        return Harness(planner: planner, plans: plans, transport: transport)
    }

    private func itemsPath(_ week: ISOWeek) -> String {
        "/api/v1/households/\(HouseholdPreviewData.household.id)/shopping/weeks/\(week.description)/items"
    }

    @Test func addToListSendsTheRecipeAndUndoTakesItOff() async throws {
        let harness = try await makeHarness()
        let planner = harness.planner
        let week = harness.plans.week

        await planner.addToList(recipeID: "recipe-1", name: "Test Kitchen Tacos", servings: nil, week: week)

        // Nothing is planned: only the list changes.
        #expect(harness.plans.plan?.entries.isEmpty != false)
        #expect(planner.toast?.message == "Added Test Kitchen Tacos to your list")
        #expect(planner.toast?.undo == .removeFromList(itemID: "r1", householdID: HouseholdPreviewData.household.id))
        let post = try #require(harness.transport.requests(to: itemsPath(week)).last?.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: post) as? [String: Any])
        let sent = try #require((json["items"] as? [[String: Any]])?.first)
        #expect(sent["recipeId"] as? String == "recipe-1")
        // The household's usual size (4 in the preview household), as Add to Week picks it.
        #expect(sent["servings"] as? Int == 4)
        #expect(planner.listingRecipeIDs.isEmpty)

        await planner.undo()

        #expect(harness.transport.requests.last?.httpMethod == "DELETE")
        #expect(harness.transport.requests.last?.url?.path() == itemsPath(week) + "/r1")
    }

    @Test func aRecipeAlreadyPlannedThisWeekIsntAddedTwice() async throws {
        let harness = try await makeHarness()
        let planner = harness.planner
        let week = harness.plans.week
        _ = await planner.add(recipeID: "recipe-1", name: "Test Kitchen Tacos", to: week)

        await planner.addToList(recipeID: "recipe-1", name: "Test Kitchen Tacos", servings: nil, week: week)

        #expect(planner.toast?.message == "Test Kitchen Tacos is already on this week’s list.")
        #expect(planner.toast?.undo == nil)
        #expect(harness.transport.requests(to: itemsPath(week)).isEmpty)
    }

    /// The usuals' reload waits on a sleeper only the test wakes, so this never times a real
    /// wait: Add to List must answer while the reload is still asleep (it ran 34 s under a
    /// parallel run when it timed a 3 s server against the clock, build 124).
    @Test func addToListSaysSoWithoutWaitingForTheUsualsToReload() async throws {
        let slow = OnlineFlag()
        let sleeper = ManualSleeper()
        let transport = StubTransport { request in
            let path = request.url?.path() ?? ""
            if path.hasSuffix("/usuals") {
                // A big week's list, worked out on the server before the usuals answer.
                if slow.isOn { try await sleeper.sleep(.seconds(3)) }
                return (200, UsualsFixtures.usualsJSON)
            }
            return request.httpMethod == "POST" ? (200, Self.addedRecipeJSON) : (204, Data())
        }
        let client = APIClient(baseURL: try #require(URL(string: Fixtures.baseURLString)), transport: transport)
        let store = UsualsStore(
            session: await session(client), api: ShoppingAPI(client: client), defaults: try freshDefaults())
        let week = try #require(ISOWeek("2026-W38"))
        await store.load(week: week, householdID: "household-1")
        slow.turnOn()

        let result = AddResult()
        let adding = Task {
            result.outcome = try await store.addRecipe(
                id: "recipe-1", name: "Test Kitchen Tacos", servings: 4, week: week, householdID: "household-1")
        }
        // Said and done while the usuals are still reloading.
        #expect(await eventually { result.outcome != nil }, "Add to List waited for the usuals to reload")
        #expect(result.outcome != .queued)
        #expect(await eventually { sleeper.sleeping == 1 }, "The usuals didn’t reload after the add")
        sleeper.wakeAll()
        _ = try? await adding.value
    }

    @MainActor private final class AddResult {
        var outcome: UsualsStore.AddOutcome?
    }

    @Test func aToastWhoseWaitIsCancelledStays() async {
        var dismissed = false
        let waiting = Task { @MainActor in
            await PlannerToastView.expire(after: .seconds(5)) { dismissed = true }
        }
        waiting.cancel()
        await waiting.value

        #expect(!dismissed)

        await PlannerToastView.expire(after: .milliseconds(10)) { dismissed = true }
        #expect(dismissed)
    }

    @Test func addToListWordsArePlain() {
        #expect(AddToListText.added("Tacos") == "Added Tacos to your list")
        #expect(AddToListText.queued("Tacos") == "Saved. Tacos goes on your list when you’re back online.")
        #expect(AddToListText.alreadyPlanned("Tacos") == "Tacos is already on this week’s list.")
    }
}
