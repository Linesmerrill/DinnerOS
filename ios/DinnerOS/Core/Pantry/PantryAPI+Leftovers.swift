import Foundation

/// Whether the household keeps what's left of each ingredient (`.../pantry/leftovers`).
nonisolated extension PantryAPI {
    /// The household default, its own choices, every ingredient it knows, and what putting the
    /// groceries away asks about. A `GET`, so it's saved for offline use.
    func leftovers(householdID: String, accessToken: String) async throws -> LeftoverOverview {
        try await client.send(APIRequest.get(Self.path(householdID) + "/leftovers").authorized(with: accessToken))
    }

    /// Sets the household default. Requires `pantry.edit`.
    func setLeftoverDefault(
        householdID: String, choice: LeftoverChoice, accessToken: String
    ) async throws -> LeftoverOverview {
        try await client.send(
            try APIRequest.put(Self.path(householdID) + "/leftovers", body: SetLeftoverDefaultRequest(default: choice))
                .authorized(with: accessToken))
    }

    /// Sets the household's choice for one item. Safe to repeat.
    func setLeftoverChoice(householdID: String, name: String, choice: LeftoverChoice, accessToken: String)
        async throws
    {
        try await client.sendIgnoringBody(
            try APIRequest.put(
                Self.path(householdID) + "/leftovers/items", body: SetLeftoverChoiceRequest(name: name, choice: choice)
            ).authorized(with: accessToken))
    }

    /// Forgets the household's choice for one item. Safe to repeat.
    func removeLeftoverChoice(householdID: String, name: String, accessToken: String) async throws {
        try await client.sendIgnoringBody(
            try APIRequest.delete(
                Self.path(householdID) + "/leftovers/items", body: RemoveLeftoverChoiceRequest(name: name)
            ).authorized(with: accessToken))
    }

    /// "Keep what's left?" from putting the groceries away. Safe to repeat.
    func answerKeepWhatsLeft(
        householdID: String, request: AnswerKeepWhatsLeftRequest, accessToken: String
    ) async throws {
        try await client.sendIgnoringBody(
            try APIRequest.post(Self.path(householdID) + "/leftovers/answers", body: request)
                .authorized(with: accessToken))
    }

    /// The pantry items a planned meal will leave some of that aren't simply kept.
    func mealLeftovers(
        householdID: String, recipeID: String, entryID: String, servings: Int, accessToken: String
    ) async throws -> [MealLeftover] {
        var request = APIRequest.get(Self.path(householdID) + "/leftovers/meal")
        request.queryItems = [
            URLQueryItem(name: "recipeId", value: recipeID), URLQueryItem(name: "entryId", value: entryID),
            URLQueryItem(name: "servings", value: String(servings)),
        ]
        let response: MealLeftoversResponse = try await client.send(request.authorized(with: accessToken))
        return response.items
    }
}
