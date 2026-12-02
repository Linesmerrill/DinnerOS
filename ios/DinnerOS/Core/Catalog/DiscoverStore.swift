import Foundation
import Observation
import os

/// Shared Recipes: the server's rows at the top (`home`), and Browse All below
/// them with search and filter chips (`items`).
///
/// Browse All is one list for both: with no search text it asks for discovery, which
/// leaves out what the household already has; with search text it asks the
/// catalog, which marks those recipes instead of hiding them. Typing and
/// clearing therefore moves between the two without a second store to keep in
/// step.
@Observable
final class DiscoverStore {
    enum Phase: Equatable {
        case idle
        /// Nothing is shown while the first page loads.
        case loading
        case loaded
        /// The first page failed, so there's nothing to show.
        case failed(String)
    }

    static let pageSize = 24

    private(set) var householdID: String?
    private(set) var query = CatalogQuery()
    private(set) var phase: Phase = .idle
    private(set) var items: [CatalogSummary] = []
    private(set) var nextCursor: String?
    /// The server's words for an empty discovery, kept from the last first page.
    private(set) var emptyTitle: String?
    private(set) var emptyText: String?
    private(set) var isLoadingMore = false
    /// Set when the next page failed; loaded items stay on screen.
    private(set) var loadMoreError: String?
    /// Set when a refresh failed while items stayed on screen.
    private(set) var refreshError: String?
    /// Recipe IDs being added right now, so their buttons can show progress.
    private(set) var adding: Set<String> = []
    /// The last add that failed, for an alert.
    var addError: String?

    /// The rows at the top, from the server; `nil` until the first answer.
    private(set) var home: DiscoverHome?
    private(set) var isLoadingHome = false
    /// Set when the rows couldn't load and there are none saved to show.
    private(set) var homeError: String?
    /// Recipes saved from Shared Recipes since the screen loaded, by catalog ID,
    /// so every card of the recipe shows it at once.
    private(set) var saved: [String: String] = [:]

    /// Household > Hidden Recipes, from the server; `nil` until it first answers (build 124).
    private(set) var hiddenList: CatalogHiddenList?
    private(set) var isLoadingHidden = false
    /// Set when the hidden recipes couldn't load and none are saved to show.
    private(set) var hiddenError: String?
    /// Recipes each household hid, kept on this device: a hide made offline applies at once, and
    /// the lists saved for offline use leave them out.
    private(set) var hiddenIDs: [String: Set<String>] = [:]
    /// Hides, reports and unhides made offline, oldest first, sent when the API answers again.
    private(set) var pendingHides: [PendingCatalogHide] = []

    /// The filter chips: the server's, or time and servings from an older server.
    var filterGroups: [CatalogFilterGroup] {
        if let filters = home?.filters, !filters.isEmpty { return filters }
        return DiscoverHome.fallbackFilters
    }

    /// Whether the household already has this recipe, counting saves made here.
    func isSaved(_ summary: CatalogSummary) -> Bool {
        summary.inLibrary || saved[summary.id] != nil
    }

    var hasMore: Bool { nextCursor != nil }
    var isSearching: Bool { query.isSearching }

    /// Called with the household's new recipe after a successful add, so the
    /// library and menu can show it without a reload.
    @ObservationIgnored var recipeWasAdded: ((String) async -> Void)?

    @ObservationIgnored private let session: AuthSession
    @ObservationIgnored private let api: CatalogAPI?
    @ObservationIgnored private let pageSize: Int
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isFlushingHides = false
    /// Incremented whenever the list restarts, so a slow response for an old
    /// query or household can't overwrite newer state.
    @ObservationIgnored private var generation = 0

    private static let logger = Logger(subsystem: "DinnerOS", category: "discover")

    static let hiddenIDsKey = "discover.hiddenIDs"
    static let pendingHidesKey = "discover.pendingHides"

    init(
        session: AuthSession, api: CatalogAPI?, pageSize: Int = DiscoverStore.pageSize,
        defaults: UserDefaults = .standard
    ) {
        self.session = session
        self.api = api
        self.pageSize = pageSize
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.hiddenIDsKey),
            let saved = try? JSONDecoder().decode([String: Set<String>].self, from: data)
        {
            hiddenIDs = saved
        }
        if let data = defaults.data(forKey: Self.pendingHidesKey),
            let saved = try? JSONDecoder().decode([PendingCatalogHide].self, from: data)
        {
            pendingHides = saved
        }
    }

    /// A store frozen with `items`, for SwiftUI previews. It has no network access.
    static func preview(
        session: AuthSession, items: [CatalogSummary], home: DiscoverHome? = nil, phase: Phase = .loaded
    ) -> DiscoverStore {
        let store = DiscoverStore(
            session: session, api: nil, defaults: UserDefaults(suiteName: "discover-preview") ?? .standard)
        store.householdID = "household-preview"
        store.items = items
        store.home = home
        store.phase = phase
        return store
    }

    // MARK: - Loading

    /// Points the store at a household. Changing it clears everything, so one
    /// household's browse results can never be shown under another.
    func activate(householdID: String) async {
        switchHousehold(to: householdID)
        // Anything hidden or reported offline goes first, so the lists come back without it.
        await flushHides()
        async let rows: Void = loadHome(force: false)
        async let list: Void = load()
        // What this household hid on other devices, so this one leaves it out too.
        async let hidden: Void = loadHidden()
        _ = await (rows, list, hidden)
    }

    /// Loads the rows at the top. They stay on screen while a refresh is out.
    func loadHome(force: Bool = true) async {
        guard let api, let householdID, !isLoadingHome, force || home == nil else { return }
        isLoadingHome = true
        defer { isLoadingHome = false }
        do {
            let fresh = try await session.authorized { token in
                try await api.home(householdID: householdID, accessToken: token)
            }
            // A household switched while this was out gets its own rows.
            guard self.householdID == householdID else { return }
            home = withoutHidden(fresh)
            homeError = nil
        } catch is CancellationError {
            return
        } catch {
            Self.logger.notice("Discover home failed: \(Self.describe(error), privacy: .public)")
            if home == nil { homeError = HouseholdStore.message(for: error) }
        }
    }

    /// Sets or clears one filter chip.
    func setFilter(param: String, value: String?) async {
        var next = query
        next.setValue(value, forParam: param)
        await setQuery(next)
    }

    /// Clears every filter chip, keeping the search text.
    func clearFilters() async {
        var next = query
        next.cuisine = nil
        next.maxMinutes = nil
        next.minServings = nil
        await setQuery(next)
    }

    /// One page of a row, for See All.
    func sectionPage(id: String, cursor: String?) async throws -> DiscoverSectionPage {
        guard let api, let householdID else { throw APIError.invalidResponse }
        let limit = pageSize
        var page = try await session.authorized { token in
            try await api.section(householdID: householdID, id: id, cursor: cursor, limit: limit, accessToken: token)
        }
        page.section.items = withoutHidden(page.section.items)
        return page
    }

    /// Loads the first page unless it's loaded or loading.
    func load() async {
        guard phase == .idle else { return }
        await loadFirstPage(clearing: true)
    }

    /// Applies a new query, restarting from the first page when the server would see a change.
    func setQuery(_ newQuery: CatalogQuery) async {
        let needsLoad = !newQuery.isSameRequest(as: query) || phase == .idle
        query = newQuery
        guard needsLoad else { return }
        await loadFirstPage(clearing: true)
    }

    /// Convenience for a search field.
    func setSearch(_ text: String) async {
        var next = query
        next.search = text
        await setQuery(next)
    }

    /// Pull to refresh: items stay on screen until the response arrives.
    func refresh() async {
        guard phase != .idle else { return }
        async let rows: Void = loadHome(force: true)
        async let list: Void = loadFirstPage(clearing: false)
        _ = await (rows, list)
    }

    /// Loads the next page when there is one and nothing else is loading.
    func loadMore() async {
        guard let api, let householdID, let cursor = nextCursor, phase == .loaded, !isLoadingMore else { return }
        let started = generation
        let query = query
        let limit = pageSize
        isLoadingMore = true
        loadMoreError = nil
        defer {
            if started == generation { isLoadingMore = false }
        }
        do {
            let page = try await Self.fetch(
                api: api, session: session, householdID: householdID, query: query, cursor: cursor, limit: limit)
            guard started == generation else { return }
            // A recipe that moved between pages can appear twice; keep the first.
            let known = Set(items.map(\.id))
            items.append(contentsOf: withoutHidden(page.items).filter { !known.contains($0.id) })
            nextCursor = page.nextCursor
        } catch is CancellationError {
            return
        } catch {
            guard started == generation else { return }
            Self.logger.notice("Discover page failed: \(Self.describe(error), privacy: .public)")
            loadMoreError = HouseholdStore.message(for: error)
        }
    }

    /// Retries whatever failed: the first page, or the next one.
    func retry() async {
        switch phase {
        case .failed, .idle:
            await loadFirstPage(clearing: true)
        case .loaded where loadMoreError != nil:
            await loadMore()
        default:
            break
        }
    }

    /// One catalog recipe in full. Nothing is cached: a catalog detail is read
    /// once, on the screen that shows it.
    func recipe(id: String) async throws -> CatalogRecipe {
        guard let api, let householdID else { throw APIError.invalidResponse }
        return try await session.authorized { token in
            try await api.recipe(householdID: householdID, id: id, accessToken: token)
        }
    }

    // MARK: - Adding

    /// Copies a catalog recipe into the household's library.
    ///
    /// The row is marked immediately on success. While browsing, a recipe that
    /// has just been added no longer belongs on a list of things the household
    /// does not have, so it is removed; while searching, it stays and is marked,
    /// because it is still a result for what was typed.
    @discardableResult
    func add(_ summary: CatalogSummary) async -> Bool {
        guard let api, let householdID, !adding.contains(summary.id) else { return false }
        adding.insert(summary.id)
        defer { adding.remove(summary.id) }
        do {
            let result = try await session.authorized { token in
                try await api.add(householdID: householdID, id: summary.id, accessToken: token)
            }
            mark(id: summary.id, libraryRecipeID: result.recipeID)
            await recipeWasAdded?(result.recipeID)
            return true
        } catch is CancellationError {
            return false
        } catch {
            Self.logger.notice("Add to library failed: \(Self.describe(error), privacy: .public)")
            addError = HouseholdStore.message(for: error)
            return false
        }
    }

    /// The last report's thank-you, for an alert.
    var reportMessage: String?
    /// The last report that failed, for an alert.
    var reportError: String?
    /// The titles of those alerts: a report's, or hiding a cook's.
    private(set) var reportTitle = String(localized: "Reported")
    private(set) var reportErrorTitle = String(localized: "Couldn’t Report That Recipe")

    /// Hide: takes one recipe out of this household's Shared Recipes, here at once and on the
    /// server for every device (build 124). Offline it's kept and sent later. Returns whether it
    /// applied.
    @discardableResult
    func hide(_ recipe: HiddenCatalogRecipe) async -> Bool {
        await hide(recipe, action: .hide)
    }

    /// Report and Hide: hides the recipe like `hide`, and reports it for `reason`.
    @discardableResult
    func reportAndHide(_ recipe: HiddenCatalogRecipe, reason: CatalogReportChoice) async -> Bool {
        await hide(recipe, action: .report(reason: reason.value))
    }

    /// Hides every recipe from the cook who shared this one (decision 744), then reloads
    /// the lists so the cook's other recipes go too. Returns whether it went through.
    @discardableResult
    func hideCook(id: String) async -> Bool {
        guard let api, let householdID else { return false }
        do {
            let result = try await session.authorized { token in
                try await api.hideCook(householdID: householdID, id: id, accessToken: token)
            }
            remove(id: id)
            reportTitle = String(localized: "Hidden")
            reportMessage = result.message
            if phase != .idle {
                async let rows: Void = loadHome(force: true)
                async let list: Void = loadFirstPage(clearing: false)
                _ = await (rows, list)
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            Self.logger.notice("Hide cook failed: \(Self.describe(error), privacy: .public)")
            reportErrorTitle = String(localized: "Couldn’t Hide That Cook")
            reportError = HouseholdStore.message(for: error)
            return false
        }
    }

    /// Unhide, from Household > Hidden Recipes: the recipe shows in Shared Recipes again, here at
    /// once and on every device. Offline it's kept and sent later.
    func unhide(_ recipe: HiddenCatalogRecipe) async {
        guard let householdID else { return }
        hiddenIDs[householdID]?.remove(recipe.id)
        hiddenList?.recipes.removeAll { $0.id == recipe.id }
        // A hide this device never sent is simply taken back; a report still goes, then the unhide.
        let unsent = pendingHides.filter { $0.householdID == householdID && $0.catalogID == recipe.id }
        pendingHides.removeAll { $0.householdID == householdID && $0.catalogID == recipe.id && $0.action == .hide }
        saveHiding()
        if !unsent.isEmpty, !unsent.contains(where: { $0.action != .hide }) { return }
        let unhide = PendingCatalogHide(householdID: householdID, catalogID: recipe.id, action: .unhide)
        if pendingHides.contains(where: { $0.householdID == householdID }) {
            enqueue(unhide)
            await flushHides()
        } else if await send(unhide) == .unreachable {
            enqueue(unhide)
        }
        // The recipe comes back in the lists.
        if phase != .idle, self.householdID == householdID {
            async let rows: Void = loadHome(force: true)
            async let list: Void = loadFirstPage(clearing: false)
            _ = await (rows, list)
        }
    }

    /// Household > Hidden Recipes for `householdID`, without loading Shared Recipes itself.
    func loadHidden(householdID: String) async {
        switchHousehold(to: householdID)
        await loadHidden()
    }

    /// Points the store at another household, clearing everything of the last one.
    private func switchHousehold(to householdID: String) {
        guard householdID != self.householdID else { return }
        clear()
        home = nil
        saved = [:]
        query = CatalogQuery()
        self.householdID = householdID
        hiddenList = nil
        hiddenError = nil
    }

    /// Loads Household > Hidden Recipes, saved like every answer so it shows offline.
    func loadHidden() async {
        guard let api, let householdID, !isLoadingHidden else { return }
        isLoadingHidden = true
        defer { isLoadingHidden = false }
        do {
            var fresh = try await session.authorized { token in
                try await api.hidden(householdID: householdID, accessToken: token)
            }
            guard self.householdID == householdID else { return }
            // What this device did offline and hasn't sent yet still counts.
            for pending in pendingHides where pending.householdID == householdID {
                if pending.action == .unhide {
                    fresh.recipes.removeAll { $0.id == pending.catalogID }
                } else if !fresh.recipes.contains(where: { $0.id == pending.catalogID }),
                    let known = hiddenList?.recipes.first(where: { $0.id == pending.catalogID })
                {
                    fresh.recipes.insert(known, at: 0)
                }
            }
            hiddenList = fresh
            hiddenError = nil
            var ids = Set(fresh.recipes.map(\.id))
            for pending in pendingHides where pending.householdID == householdID {
                if pending.action == .unhide { ids.remove(pending.catalogID) } else { ids.insert(pending.catalogID) }
            }
            hiddenIDs[householdID] = ids
            saveHiding()
            for id in ids { remove(id: id) }
        } catch is CancellationError {
            return
        } catch {
            Self.logger.notice("Hidden recipes failed: \(Self.describe(error), privacy: .public)")
            if hiddenList == nil { hiddenError = HouseholdStore.message(for: error) }
        }
    }

    /// Sends hides, reports and unhides made offline, oldest first. Stops at the first one the API
    /// still can't be reached for; one it refuses is dropped.
    func flushHides() async {
        guard api != nil, !isFlushingHides, !pendingHides.isEmpty else { return }
        isFlushingHides = true
        defer { isFlushingHides = false }
        var sent = false
        while let next = pendingHides.first {
            if await send(next) == .unreachable { break }
            sent = true
            pendingHides.removeFirst()
            saveHiding()
        }
        if sent, householdID != nil { await loadHidden() }
    }

    private enum SendOutcome: Equatable {
        case sent(String?)
        case unreachable
        case refused(String)
    }

    /// Sends one hide, report or unhide.
    private func send(_ item: PendingCatalogHide) async -> SendOutcome {
        guard let api else { return .unreachable }
        do {
            let message = try await session.authorized { token -> String? in
                switch item.action {
                case .hide:
                    return try await api.hide(householdID: item.householdID, id: item.catalogID, accessToken: token)
                        .message
                case .report(let reason):
                    return try await api.report(
                        householdID: item.householdID, id: item.catalogID, reason: reason, accessToken: token
                    ).message
                case .unhide:
                    try await api.unhide(householdID: item.householdID, id: item.catalogID, accessToken: token)
                    return nil
                }
            }
            return .sent(message)
        } catch let error as APIError where error.isTransport {
            return .unreachable
        } catch is CancellationError {
            return .unreachable
        } catch {
            Self.logger.notice("Hide failed: \(Self.describe(error), privacy: .public)")
            return .refused(HouseholdStore.message(for: error))
        }
    }

    private func hide(_ recipe: HiddenCatalogRecipe, action: PendingCatalogHide.Action) async -> Bool {
        guard api != nil, let householdID else { return false }
        let isReport = action != .hide
        // At once, whatever the network does.
        hiddenIDs[householdID, default: []].insert(recipe.id)
        if var list = hiddenList, !list.recipes.contains(where: { $0.id == recipe.id }) {
            list.recipes.insert(recipe, at: 0)
            hiddenList = list
        }
        saveHiding()
        remove(id: recipe.id)
        let item = PendingCatalogHide(householdID: householdID, catalogID: recipe.id, action: action)
        // Something for this household is still waiting: this goes after it, in order.
        let outcome: SendOutcome =
            pendingHides.contains { $0.householdID == householdID } ? .unreachable : await send(item)
        switch outcome {
        case .sent(let message):
            reportTitle = isReport ? String(localized: "Reported") : String(localized: "Hidden")
            reportMessage = message ?? Self.hiddenMessage
            return true
        case .unreachable:
            enqueue(item)
            reportTitle = isReport ? String(localized: "Reported") : String(localized: "Hidden")
            reportMessage = isReport ? Self.reportedOfflineMessage : Self.hiddenOfflineMessage
            return true
        case .refused(let message):
            // The server said no: it shows again.
            hiddenIDs[householdID]?.remove(recipe.id)
            hiddenList?.recipes.removeAll { $0.id == recipe.id }
            saveHiding()
            reportErrorTitle =
                isReport
                ? String(localized: "Couldn’t Report That Recipe") : String(localized: "Couldn’t Hide That Recipe")
            reportError = message
            return false
        }
    }

    static let hiddenMessage = String(
        localized:
            "You won’t see this recipe in Shared Recipes. To show it again, go to Household, then Hidden Recipes.")
    static let hiddenOfflineMessage = String(
        localized: "You won’t see this recipe in Shared Recipes. We’ll save this when you’re back online.")
    static let reportedOfflineMessage = String(
        localized: "Thanks for telling us. We’ll send your report when you’re back online.")

    private func enqueue(_ item: PendingCatalogHide) {
        pendingHides.append(item)
        // A long offline stretch can't grow the queue without bound.
        if pendingHides.count > 100 { pendingHides.removeFirst(pendingHides.count - 100) }
        saveHiding()
    }

    private func saveHiding() {
        if let data = try? JSONEncoder().encode(hiddenIDs) { defaults.set(data, forKey: Self.hiddenIDsKey) }
        if let data = try? JSONEncoder().encode(pendingHides) { defaults.set(data, forKey: Self.pendingHidesKey) }
    }

    /// The recipes in `list` this household hasn't hidden.
    private func withoutHidden(_ list: [CatalogSummary]) -> [CatalogSummary] {
        guard let householdID, let hidden = hiddenIDs[householdID], !hidden.isEmpty else { return list }
        return list.filter { !hidden.contains($0.id) }
    }

    private func withoutHidden(_ home: DiscoverHome) -> DiscoverHome {
        var home = home
        for s in home.sections.indices { home.sections[s].items = withoutHidden(home.sections[s].items) }
        home.sections.removeAll { $0.items.isEmpty }
        return home
    }

    /// Takes a recipe off Browse All and every row.
    private func remove(id: String) {
        items.removeAll { $0.id == id }
        if var home {
            for s in home.sections.indices { home.sections[s].items.removeAll { $0.id == id } }
            home.sections.removeAll { $0.items.isEmpty }
            self.home = home
        }
    }

    /// Marks the recipe saved everywhere it shows: Browse All and every row.
    /// It stays on screen, marked, rather than jumping away under a finger.
    private func mark(id: String, libraryRecipeID: String) {
        saved[id] = libraryRecipeID
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index] = items[index].marked(libraryRecipeID: libraryRecipeID)
        }
        guard var home else { return }
        for s in home.sections.indices {
            for i in home.sections[s].items.indices where home.sections[s].items[i].id == id {
                home.sections[s].items[i] = home.sections[s].items[i].marked(libraryRecipeID: libraryRecipeID)
            }
        }
        self.home = home
    }

    // MARK: - Lifecycle

    /// Forgets everything, for sign-out.
    func reset() {
        clear()
        home = nil
        homeError = nil
        saved = [:]
        // Another account must never send or see this one's hides.
        hiddenList = nil
        hiddenError = nil
        hiddenIDs = [:]
        pendingHides = []
        saveHiding()
        householdID = nil
        query = CatalogQuery()
    }

    private func clear() {
        generation += 1
        phase = .idle
        items = []
        nextCursor = nil
        isLoadingMore = false
        loadMoreError = nil
        refreshError = nil
        adding = []
        addError = nil
    }

    private func loadFirstPage(clearing: Bool) async {
        guard let api, let householdID else { return }
        generation += 1
        let started = generation
        let query = query
        let limit = pageSize
        isLoadingMore = false
        loadMoreError = nil
        if clearing || items.isEmpty {
            items = []
            nextCursor = nil
            phase = .loading
        }
        do {
            let page = try await Self.fetch(
                api: api, session: session, householdID: householdID, query: query, cursor: nil, limit: limit)
            guard started == generation else { return }
            items = withoutHidden(page.items)
            nextCursor = page.nextCursor
            emptyTitle = page.emptyTitle
            emptyText = page.emptyText
            refreshError = nil
            phase = .loaded
        } catch is CancellationError {
            if started == generation, phase == .loading { phase = .idle }
        } catch {
            guard started == generation else { return }
            Self.logger.notice("Discover failed: \(Self.describe(error), privacy: .public)")
            let message = HouseholdStore.message(for: error)
            if phase == .loaded {
                refreshError = message
            } else {
                phase = .failed(message)
            }
        }
    }

    /// Search text picks the endpoint: the catalog when there is any, discovery when there isn't.
    private static func fetch(
        api: CatalogAPI, session: AuthSession, householdID: String, query: CatalogQuery, cursor: String?, limit: Int
    ) async throws -> CatalogListPage {
        try await session.authorized { token in
            if query.isSearching {
                return try await api.search(
                    householdID: householdID, query: query, cursor: cursor, limit: limit, accessToken: token)
            }
            return try await api.discover(
                householdID: householdID, query: query, cursor: cursor, limit: limit, accessToken: token)
        }
    }

    /// Status, code, and request ID only — never a response body.
    private static func describe(_ error: any Error) -> String {
        guard let apiError = error as? APIError else { return "\(type(of: error))" }
        return apiError.code ?? "\(apiError.status ?? 0)"
    }
}

/// A hide, report or unhide made while the API couldn't be reached, kept until it can be sent.
nonisolated struct PendingCatalogHide: Codable, Equatable, Sendable {
    enum Action: Codable, Equatable, Sendable {
        case hide
        case report(reason: String)
        case unhide
    }

    let householdID: String
    let catalogID: String
    let action: Action
}
