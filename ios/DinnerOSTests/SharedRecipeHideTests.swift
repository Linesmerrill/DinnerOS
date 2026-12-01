import Foundation
import Testing

@testable import DinnerOS

/// Hide and Report and Hide in Shared Recipes, and Household > Hidden Recipes (build 124): kept
/// on the server per household, applied here at once, and queued while offline.
@MainActor
struct SharedRecipeHideTests {
    private struct Harness {
        let store: DiscoverStore
        let server: FakeCatalogServer
        let defaults: UserDefaults
    }

    private func makeHarness(
        hidden: [String] = [], defaults: UserDefaults? = nil
    ) async throws -> Harness {
        let page = CatalogFixtures.page([
            CatalogFixtures.summary(id: "c1", name: "Alpha Bowl"), CatalogFixtures.summary(id: "c2", name: "Beta Bowl"),
        ])
        let server = FakeCatalogServer(
            .init(
                discoverPages: [page], searchPages: [page], detail: CatalogFixtures.detail,
                addResult: CatalogFixtures.addResult(recipeID: "recipe-new", created: true), hidden: hidden))
        let transport = StubTransport { request in try server.respond(request) }
        let client = APIClient(baseURL: try #require(URL(string: Fixtures.baseURLString)), transport: transport)
        let session = AuthSession(
            api: AuthAPI(client: client),
            store: InMemoryTokenStore(session: StoredSession(tokens: Fixtures.tokens(), user: Fixtures.user)))
        await session.restore()
        let suite = defaults ?? UserDefaults(suiteName: "hide-tests-\(UUID().uuidString)")!
        let store = DiscoverStore(session: session, api: CatalogAPI(client: client), pageSize: 24, defaults: suite)
        return Harness(store: store, server: server, defaults: suite)
    }

    private func target(_ id: String) -> HiddenCatalogRecipe {
        HiddenCatalogRecipe(catalogRecipeID: id, name: "Recipe \(id)")
    }

    private func everywhere(_ store: DiscoverStore) -> [String] {
        store.items.map(\.id) + (store.home?.sections.flatMap { $0.items.map(\.id) } ?? [])
    }

    @Test func hideTakesTheRecipeOffAtOnceAndTellsTheServer() async throws {
        let h = try await makeHarness()
        await h.store.activate(householdID: "household-1")
        #expect(everywhere(h.store).contains("c1"))

        #expect(await h.store.hide(target("c1")))
        #expect(!everywhere(h.store).contains("c1"))
        #expect(h.server.hidden == ["c1"])
        #expect(h.server.requestedPaths.contains("POST /api/v1/households/household-1/catalog/recipes/c1/hide"))
        #expect(h.store.reportTitle == "Hidden")
        #expect(h.store.reportMessage == "You won’t see this recipe in Shared Recipes.")
        #expect(h.store.hiddenList?.recipes.map(\.id) == ["c1"])
        #expect(h.store.pendingHides.isEmpty)
    }

    @Test func reportAndHideSendsTheReasonAndHides() async throws {
        let h = try await makeHarness()
        await h.store.activate(householdID: "household-1")
        let photo = try #require(CatalogReportChoice.fallback.first)
        #expect(await h.store.reportAndHide(target("c2"), reason: photo))
        #expect(h.server.reports == ["c2:inappropriate_photo"])
        #expect(!everywhere(h.store).contains("c2"))
        #expect(h.store.reportTitle == "Reported")
        #expect(h.store.reportMessage == "Thanks for telling us.")
    }

    /// The server's lists don't know yet, or come from a saved answer: the hide still holds.
    @Test func aHiddenRecipeStaysOffEveryList() async throws {
        let h = try await makeHarness()
        await h.store.activate(householdID: "household-1")
        #expect(await h.store.hide(target("c1")))
        // The fake server keeps returning c1, like a page saved before the hide.
        await h.store.refresh()
        #expect(!everywhere(h.store).contains("c1"))
        #expect(h.store.items.map(\.id) == ["c2"])
        let section = try await h.store.sectionPage(id: "row", cursor: nil)
        #expect(!section.section.items.map(\.id).contains("c1"))
    }

    @Test func offlineAHideAppliesNowAndIsSentLater() async throws {
        let h = try await makeHarness()
        await h.store.activate(householdID: "household-1")
        h.server.setOffline(true)

        #expect(await h.store.hide(target("c1")))
        let photo = try #require(CatalogReportChoice.fallback.first)
        #expect(await h.store.reportAndHide(target("c2"), reason: photo))
        #expect(!everywhere(h.store).contains("c1") && !everywhere(h.store).contains("c2"))
        #expect(h.store.pendingHides.map(\.catalogID) == ["c1", "c2"])
        #expect(h.store.reportMessage == DiscoverStore.reportedOfflineMessage)
        #expect(h.server.hidden.isEmpty)

        // Kept across a relaunch.
        let relaunched = try await makeHarness(defaults: h.defaults)
        #expect(relaunched.store.pendingHides.count == 2)
        #expect(relaunched.store.hiddenIDs["household-1"] == ["c1", "c2"])

        h.server.setOffline(false)
        await h.store.flushHides()
        #expect(h.store.pendingHides.isEmpty)
        #expect(Set(h.server.hidden) == ["c1", "c2"])
        #expect(h.server.reports == ["c2:inappropriate_photo"])
        #expect(Set(h.store.hiddenList?.recipes.map(\.id) ?? []) == ["c1", "c2"])
    }

    @Test func unhideBringsTheRecipeBack() async throws {
        let h = try await makeHarness()
        await h.store.activate(householdID: "household-1")
        #expect(await h.store.hide(target("c1")))
        await h.store.loadHidden()
        let row = try #require(h.store.hiddenList?.recipes.first)

        await h.store.unhide(row)
        #expect(h.server.requestedPaths.contains("DELETE /api/v1/households/household-1/catalog/recipes/c1/hide"))
        #expect(h.server.hidden.isEmpty)
        #expect(h.store.hiddenList?.recipes.isEmpty == true)
        #expect(h.store.items.map(\.id).contains("c1"))
    }

    /// A hide this device never sent is taken back without asking the server.
    @Test func unhidingAnUnsentHideJustDropsIt() async throws {
        let h = try await makeHarness()
        await h.store.activate(householdID: "household-1")
        h.server.setOffline(true)
        #expect(await h.store.hide(target("c1")))
        let before = h.server.requestedPaths.count
        await h.store.unhide(target("c1"))
        #expect(h.store.pendingHides.isEmpty)
        #expect(h.store.hiddenIDs["household-1"]?.contains("c1") != true)
        #expect(!h.server.requestedPaths.dropFirst(before).contains { $0.contains("/hide") })
    }

    /// Offline, an unhide waits too, and goes after anything before it.
    @Test func anOfflineUnhideIsSentLater() async throws {
        let h = try await makeHarness(hidden: ["c1"])
        await h.store.activate(householdID: "household-1")
        h.server.setOffline(true)
        await h.store.unhide(target("c1"))
        #expect(h.store.pendingHides.map(\.action) == [.unhide])
        #expect(h.store.hiddenIDs["household-1"]?.contains("c1") != true)
        h.server.setOffline(false)
        await h.store.flushHides()
        #expect(h.server.hidden.isEmpty)
        #expect(h.store.pendingHides.isEmpty)
    }

    /// What another device hid is left out here too.
    @Test func hidesFromAnotherDeviceApplyHere() async throws {
        let h = try await makeHarness(hidden: ["c1"])
        await h.store.activate(householdID: "household-1")
        #expect(!everywhere(h.store).contains("c1"))
        #expect(h.store.hiddenList?.recipes.map(\.id) == ["c1"])
        #expect(h.store.hiddenList?.emptyTitle == "No Hidden Recipes")
    }

    /// Household > Hidden Recipes loads on its own, without Shared Recipes open.
    @Test func theHiddenListLoadsOnItsOwn() async throws {
        let h = try await makeHarness(hidden: ["c2"])
        await h.store.loadHidden(householdID: "household-1")
        #expect(h.store.hiddenList?.recipes.map(\.name) == ["Recipe c2"])
        #expect(!h.server.requestedPaths.contains { $0.contains("/discover") })
    }

    @Test func signingOutForgetsHides() async throws {
        let h = try await makeHarness()
        await h.store.activate(householdID: "household-1")
        h.server.setOffline(true)
        #expect(await h.store.hide(target("c1")))
        h.store.reset()
        #expect(h.store.pendingHides.isEmpty && h.store.hiddenIDs.isEmpty && h.store.hiddenList == nil)
        let relaunched = try await makeHarness(defaults: h.defaults)
        #expect(relaunched.store.pendingHides.isEmpty)
    }
}

/// Report and Hide's reasons, and the Hidden Recipes answer.
struct CatalogReportChoiceTests {
    @Test func theBuiltInChoicesMatchTheAPI() {
        #expect(
            CatalogReportChoice.fallback.map(\.value) == ["inappropriate_photo", "inappropriate_text", "spam", "other"])
        #expect(
            CatalogReportChoice.fallback.map(\.label) == ["Inappropriate photo", "Inappropriate text", "Spam", "Other"])
    }

    @Test func aRecipeCarriesTheServersChoices() throws {
        let decoder = JSONCoding.makeDecoder()
        let older = try decoder.decode(CatalogRecipe.self, from: CatalogFixtures.detail)
        #expect(older.reportChoices == CatalogReportChoice.fallback)
        var json = try #require(JSONSerialization.jsonObject(with: CatalogFixtures.detail) as? [String: Any])
        json["reportReasons"] = [["value": "spam", "label": "Spam"], ["value": "other", "label": "Something else"]]
        let recipe = try decoder.decode(CatalogRecipe.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(recipe.reportChoices.map(\.label) == ["Spam", "Something else"])
    }

    @Test func decodesTheHiddenList() throws {
        let json = Data(
            #"""
            {"recipes":[{"catalogRecipeId":"c1","name":"Lemon Pilaf","imageUrl":"https://img.example.test/a.jpg",
              "hiddenAt":"2026-11-30T12:00:00Z"},{"catalogRecipeId":"c2","name":"Soup"}],
             "title":"Hidden Recipes","footer":"F","emptyTitle":"No Hidden Recipes","emptyText":"E"}
            """#.utf8)
        let list = try JSONCoding.makeDecoder().decode(CatalogHiddenList.self, from: json)
        #expect(list.recipes.map(\.id) == ["c1", "c2"])
        #expect(list.recipes[0].imageURL?.absoluteString == "https://img.example.test/a.jpg")
        #expect(list.recipes[1].imageURL == nil)
        #expect(list.emptyTitle == "No Hidden Recipes")
    }

    @Test func decodesTheThankYou() throws {
        let result = try JSONDecoder().decode(
            CatalogReportResult.self, from: Data(#"{"hidden":true,"message":"Thanks."}"#.utf8))
        #expect(result == CatalogReportResult(hidden: true, message: "Thanks."))
    }

    /// The words people see read plainly: no em or en dashes, no codes.
    @Test func theWordsArePlain() {
        let words =
            CatalogReportChoice.fallback.map(\.label) + [
                DiscoverStore.hiddenMessage, DiscoverStore.hiddenOfflineMessage, DiscoverStore.reportedOfflineMessage,
            ]
        for text in words {
            #expect(!text.contains("—") && !text.contains("–") && !text.contains("_"), "\(text)")
        }
    }
}
