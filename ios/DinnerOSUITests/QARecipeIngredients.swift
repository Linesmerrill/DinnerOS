import XCTest

/// The ingredient names the API gives a recipe of the shared test household, as its pages show
/// them: a household's own choice for a specialty ingredient by its name ("Chicken Bouillon Base"
/// for Chicken Stock Concentrate). The screenshot tests check every one is in some shot, rather
/// than only the rows they happened to see (Hark's build 123 review, round 9, item 9: the
/// imported recipe's "17 items" with Butter in no shot went unnoticed).
enum QARecipeIngredients {
    /// The developer sign-in's default person, whose household the screenshot tests photograph.
    static let sharedSubject = "dev-simulator"

    /// The names for `recipe` (its exact name) at the household's servings, in the recipe's order.
    /// No query strings: `QAOwnHousehold.call` appends a path, which would escape a "?".
    static func names(recipe: String) async throws -> [String] {
        let login = try await QAOwnHousehold.call("POST", "auth/dev", token: nil, body: ["subject": sharedSubject])
        let token = try XCTUnwrap(login["accessToken"] as? String, "The development sign-in gave no token")
        let households = try await QAOwnHousehold.call("GET", "households", token: token)
        let first = (households["items"] as? [[String: Any]])?.first
        let household = try XCTUnwrap(
            (first?["household"] as? [String: Any])?["id"] as? String, "The shared test household has no id")
        let found = try await QAOwnHousehold.call("GET", "households/\(household)/recipes", token: token)
        let match = (found["items"] as? [[String: Any]])?.first { ($0["name"] as? String) == recipe }
        let id = try XCTUnwrap(match?["id"] as? String, "\(recipe) isn’t in the shared test household")
        let shown = try await QAOwnHousehold.call(
            "GET", "households/\(household)/recipes/\(id)/instructions", token: token)
        let lines = try XCTUnwrap(shown["ingredients"] as? [[String: Any]], "\(recipe) has no ingredients")
        return lines.compactMap { line in
            let swapped = (line["swapName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return swapped ?? line["name"] as? String
        }
    }
}

extension XCTestCase {
    /// `QARecipeIngredients.names`, for a test that isn't async. Nil, with the reason in the log,
    /// when the API can't be reached.
    @MainActor
    func apiIngredientNames(recipe: String) -> [String]? {
        final class Box: @unchecked Sendable { var value: Result<[String], Error>? }
        let box = Box()
        let done = expectation(description: "The recipe’s ingredients from the API")
        Task.detached {
            do {
                box.value = .success(try await QARecipeIngredients.names(recipe: recipe))
            } catch {
                box.value = .failure(error)
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        switch box.value {
        case .success(let names):
            print("QA-NOTE: \(recipe)’s ingredients from the API: \(names)")
            return names
        case .failure(let error):
            print("QA-NOTE: \(recipe)’s ingredients couldn’t be read from the API: \(error)")
            return nil
        case nil:
            return nil
        }
    }
}
