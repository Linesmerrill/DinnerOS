import Foundation
import Testing

@testable import DinnerOS

/// Type Several, the fast way to write a recipe in (build 124): ingredient lines typed one per
/// line, read by the same parser as pasted text, added for review.
struct TypeSeveralTests {
    private nonisolated static let parsedJSON = Data(
        #"""
        {"name":"","headline":null,"description":"","sourceUrl":null,"imageUrl":null,
         "servings":0,"prepMinutes":0,"totalMinutes":0,"cuisines":[],"tags":[],
         "ingredients":[
           {"name":"Garlic","quantity":"2","unit":"tbsp","rawText":"2 Tbsp garlic, minced","note":"minced",
            "pantryStaple":false},
           {"name":"Sugar","quantity":"1","unit":"cup","rawText":"1 cup sugar","pantryStaple":false}],
         "steps":[],"warnings":[],"fromUrl":false}
        """#.utf8)

    private func store(online: Bool) async throws -> (RecipeDraftStore, StubTransport) {
        let transport = StubTransport { request in
            guard online else { throw URLError(.notConnectedToInternet) }
            return request.url?.path().hasSuffix("/recipes/parse") == true
                ? (200, Self.parsedJSON) : (404, Data())
        }
        let client = APIClient(baseURL: try #require(URL(string: Fixtures.baseURLString)), transport: transport)
        let session = AuthSession(
            api: AuthAPI(client: client),
            store: InMemoryTokenStore(session: StoredSession(tokens: Fixtures.tokens(), user: Fixtures.user)))
        await session.restore()
        let store = RecipeDraftStore(session: session, api: RecipesAPI(client: client), householdID: "household-1")
        store.startBlank()
        return (store, transport)
    }

    @Test func linesDropBlanksBulletsAndExtraSpaces() {
        let text = "  - 2 Tbsp  garlic, minced \n\n• 1 cup sugar\n*   oats\n   \n"

        #expect(IngredientLines.lines(in: text) == ["2 Tbsp garlic, minced", "1 cup sugar", "oats"])
        #expect(IngredientLines.lines(in: " \n \n").isEmpty)
    }

    @Test func theParserIsToldEveryLineIsAnIngredient() {
        #expect(IngredientLines.parserText(["2 Tbsp garlic", "oats"]) == "Ingredients\n2 Tbsp garlic\noats")
    }

    @Test func typedLinesAreReadIntoAmountsAndAddedAfterWhatsThere() async throws {
        let (store, transport) = try await store(online: true)
        store.draft.ingredients = [RecipeDraftIngredient(name: "Butter")]

        let added = await store.addIngredientLines("2 Tbsp garlic, minced\n1 cup sugar")

        #expect(added == 2)
        #expect(store.draft.ingredients.map(\.name) == ["Butter", "Garlic", "Sugar"])
        #expect(store.draft.ingredients[1].quantity == "2" && store.draft.ingredients[1].unit == "tbsp")
        let body = try #require(transport.requests.last?.jsonBody)
        #expect(body["text"] == "Ingredients\n2 Tbsp garlic, minced\n1 cup sugar")
        // Still a draft to review and save: nothing was saved.
        #expect(store.step == .review)
    }

    @Test func offlineEachLineIsKeptAsTyped() async throws {
        let (store, _) = try await store(online: false)

        let added = await store.addIngredientLines("2 Tbsp garlic\noats")

        #expect(added == 2)
        #expect(store.draft.ingredients.map(\.name) == ["2 Tbsp garlic", "oats"])
        #expect(store.draft.ingredients.map(\.rawText) == ["2 Tbsp garlic", "oats"])
    }

    @Test func aNameAndTypedLinesAreEnoughToSave() async throws {
        let (store, _) = try await store(online: true)
        store.draft.name = "Grandma’s Cookies"

        await store.addIngredientLines("1 cup sugar")

        #expect(store.canSave)
    }
}
