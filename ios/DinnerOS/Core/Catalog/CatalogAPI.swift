import Foundation

/// Typed wrappers for the discovery and global-catalog endpoints
/// (`/api/v1/households/{householdId}/discover` and `.../catalog/recipes`).
/// Use them through `AuthSession.authorized`.
nonisolated struct CatalogAPI: Sendable {
    let client: APIClient

    /// Shared Recipes: catalog recipes the household does not already have.
    func discover(
        householdID: String, query: CatalogQuery, cursor: String?, limit: Int, accessToken: String
    ) async throws -> CatalogListPage {
        var request = APIRequest.get("/api/v1/households/\(householdID)/discover")
        // Discovery has no free-text term: searching is the other screen.
        request.queryItems = Self.queryItems(query: query, includeSearch: false, cursor: cursor, limit: limit)
        return try await client.send(request.authorized(with: accessToken))
    }

    /// Search the whole catalog. Results the household already has come back marked.
    func search(
        householdID: String, query: CatalogQuery, cursor: String?, limit: Int, accessToken: String
    ) async throws -> CatalogListPage {
        var request = APIRequest.get("/api/v1/households/\(householdID)/catalog/recipes")
        request.queryItems = Self.queryItems(query: query, includeSearch: true, cursor: cursor, limit: limit)
        return try await client.send(request.authorized(with: accessToken))
    }

    /// The top of Shared Recipes: the server's rows and filter chips. The answer
    /// is saved like every `GET`, so the rows still show offline.
    func home(householdID: String, accessToken: String) async throws -> DiscoverHome {
        try await client.send(
            APIRequest.get("/api/v1/households/\(householdID)/discover/home").authorized(with: accessToken))
    }

    /// One row in full, for See All.
    func section(
        householdID: String, id: String, cursor: String?, limit: Int, accessToken: String
    ) async throws -> DiscoverSectionPage {
        let escaped = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        var request = APIRequest.get("/api/v1/households/\(householdID)/discover/sections/\(escaped)")
        request.queryItems = Self.queryItems(query: CatalogQuery(), includeSearch: false, cursor: cursor, limit: limit)
        return try await client.send(request.authorized(with: accessToken))
    }

    func recipe(householdID: String, id: String, accessToken: String) async throws -> CatalogRecipe {
        try await client.send(
            APIRequest.get("/api/v1/households/\(householdID)/catalog/recipes/\(id)").authorized(with: accessToken))
    }

    /// Copies the catalog recipe into the household's library. Adding one the
    /// household already has succeeds and returns its existing recipe.
    func add(householdID: String, id: String, accessToken: String) async throws -> AddToLibraryResult {
        // The request carries no body: the path says which recipe, and the
        // caller's membership says which household.
        let request = APIRequest(
            method: .post, path: "/api/v1/households/\(householdID)/catalog/recipes/\(id)/add", body: nil,
            bearerToken: nil)
        return try await client.send(request.authorized(with: accessToken))
    }

    /// Report and Hide: reports a shared recipe and hides it from the household, which can show it
    /// again from Household > Hidden Recipes.
    func report(
        householdID: String, id: String, reason: String, accessToken: String
    ) async throws -> CatalogReportResult {
        let body = try JSONEncoder().encode(["reason": reason])
        let request = APIRequest(
            method: .post, path: "/api/v1/households/\(householdID)/catalog/recipes/\(id)/report", body: body,
            bearerToken: nil)
        return try await client.send(request.authorized(with: accessToken))
    }

    /// Hides every recipe from the cook who shared this one, or just this one when no
    /// household shared it (decision 744).
    func hideCook(householdID: String, id: String, accessToken: String) async throws -> CatalogReportResult {
        let request = APIRequest(
            method: .post, path: "/api/v1/households/\(householdID)/catalog/recipes/\(id)/hide-cook", body: nil,
            bearerToken: nil)
        return try await client.send(request.authorized(with: accessToken))
    }

    /// Hides one shared recipe from the household's Shared Recipes on every device (build 124).
    func hide(householdID: String, id: String, accessToken: String) async throws -> CatalogReportResult {
        let request = APIRequest(
            method: .post, path: "/api/v1/households/\(householdID)/catalog/recipes/\(id)/hide", body: nil,
            bearerToken: nil)
        return try await client.send(request.authorized(with: accessToken))
    }

    /// Shows a hidden recipe again. One that wasn't hidden is fine.
    func unhide(householdID: String, id: String, accessToken: String) async throws {
        try await client.sendIgnoringBody(
            APIRequest.delete("/api/v1/households/\(householdID)/catalog/recipes/\(id)/hide")
                .authorized(with: accessToken))
    }

    /// Household > Hidden Recipes. Saved like every `GET`, so it still shows offline.
    func hidden(householdID: String, accessToken: String) async throws -> CatalogHiddenList {
        try await client.send(
            APIRequest.get("/api/v1/households/\(householdID)/catalog/hidden").authorized(with: accessToken))
    }

    /// Empty values are omitted rather than sent blank.
    static func queryItems(
        query: CatalogQuery, includeSearch: Bool, cursor: String?, limit: Int
    ) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        let search = query.normalizedSearch
        if includeSearch, !search.isEmpty {
            items.append(URLQueryItem(name: "q", value: search))
        }
        if let cuisine = query.cuisine, !cuisine.isEmpty {
            items.append(URLQueryItem(name: "cuisine", value: cuisine))
        }
        if let tag = query.tag, !tag.isEmpty {
            items.append(URLQueryItem(name: "tag", value: tag))
        }
        if let minutes = query.maxMinutes, minutes > 0 {
            items.append(URLQueryItem(name: "maxMinutes", value: String(minutes)))
        }
        if let servings = query.minServings, servings > 0 {
            items.append(URLQueryItem(name: "minServings", value: String(servings)))
        }
        items.append(URLQueryItem(name: "limit", value: String(limit)))
        if let cursor, !cursor.isEmpty {
            items.append(URLQueryItem(name: "cursor", value: cursor))
        }
        return items
    }
}
