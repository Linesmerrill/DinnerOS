import Foundation
import Observation
import os

/// One leftover change this device made, kept until the API has it.
nonisolated enum LeftoverWrite: Codable, Equatable, Sendable {
    case setDefault(LeftoverChoice)
    case setChoice(name: String, choice: LeftoverChoice)
    case removeChoice(name: String)
    case answer(name: String, keep: Bool, remember: Bool)
}

nonisolated struct PendingLeftoverWrite: Codable, Equatable, Sendable {
    let householdID: String
    let write: LeftoverWrite
}

/// Whether the household keeps what's left of each ingredient (Merrill, build 124): its default
/// (Keep in Pantry, Ask me, Don't keep), its own choices, and the server's suggestions.
///
/// The server decides every item's choice; this store shows its last answer, saved for offline
/// use like every `GET`. A change made offline is kept on this device, shown at once, and sent
/// when the API answers again; every change is safe to repeat.
@Observable
final class LeftoversStore {
    private(set) var householdID: String?
    private(set) var overview: LeftoverOverview?
    /// Changes not sent yet, oldest first, for every household this device used.
    private(set) var pending: [PendingLeftoverWrite] = []
    /// Set when the last change was refused; the screen that made it shows it.
    private(set) var errorMessage: String?

    @ObservationIgnored private let session: AuthSession
    @ObservationIgnored private let api: PantryAPI?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isFlushing = false
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var generation = 0

    private static let logger = Logger(subsystem: "DinnerOS", category: "leftovers")
    static let pendingKey = "leftovers.pendingWrites"

    init(session: AuthSession, api: PantryAPI?, defaults: UserDefaults = .standard) {
        self.session = session
        self.api = api
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.pendingKey),
            let saved = try? JSONDecoder().decode([PendingLeftoverWrite].self, from: data)
        {
            pending = saved
        }
    }

    /// A store with a fixed answer and no network, for previews and tests.
    static func preview(
        session: AuthSession, overview: LeftoverOverview, householdID: String = "household-1",
        defaults: UserDefaults = UserDefaults(suiteName: "leftovers-preview") ?? .standard
    ) -> LeftoversStore {
        let store = LeftoversStore(session: session, api: nil, defaults: defaults)
        store.overview = overview
        store.householdID = householdID
        return store
    }

    // MARK: - Reading

    private var shownPending: [LeftoverWrite] {
        pending.filter { $0.householdID == householdID }.map(\.write)
    }

    /// The household default, with a change not sent yet.
    var defaultChoice: LeftoverChoice {
        var choice = overview?.defaultChoice ?? .keep
        for case .setDefault(let next) in shownPending { choice = next }
        return choice
    }

    /// The household's own per-item choices, by name, with changes not sent yet.
    var choices: [LeftoverChoiceRecord] {
        var list = overview?.choices ?? []
        func put(_ name: String, _ choice: LeftoverChoice) {
            let key = LeftoverKey.normalize(name)
            list.removeAll { $0.key == key }
            list.append(LeftoverChoiceRecord(key: key, name: name, choice: choice))
        }
        for write in shownPending {
            switch write {
            case .setChoice(let name, let choice):
                put(name, choice)
            case .answer(let name, let keep, let remember) where remember:
                put(name, keep ? .keep : .dontKeep)
            case .removeChoice(let name):
                let key = LeftoverKey.normalize(name)
                list.removeAll { $0.key == key }
            default:
                break
            }
        }
        return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The choice for the item named `name`: the household's own (sent or not), else the
    /// server's answer for it while the default it was decided under still holds, else the
    /// household default when it's Ask or Don't keep, else the server's suggestion, else Keep.
    func choice(for name: String) -> LeftoverChoice {
        let key = LeftoverKey.normalize(name)
        if let own = choices.first(where: { $0.key == key }) { return own.choice }
        let item = overview?.items.first { $0.key == key }
        if let item, item.source != .yours, defaultChoice == overview?.defaultChoice { return item.choice }
        if defaultChoice != .keep { return defaultChoice }
        if let item, item.source == .suggested { return item.choice }
        return .keep
    }

    /// Whether the household made its own choice for `name`.
    func isOwnChoice(_ name: String) -> Bool {
        let key = LeftoverKey.normalize(name)
        return choices.contains { $0.key == key }
    }

    /// What "Keep what's left?" asks about now: the server's list, without what this device
    /// already answered.
    var keepWhatsLeft: [LeftoverItem] {
        let answered = Set(
            shownPending.compactMap { write -> String? in
                if case .answer(let name, _, _) = write { return LeftoverKey.normalize(name) }
                return nil
            })
        return (overview?.keepWhatsLeft ?? []).filter { !answered.contains($0.key) }
    }

    // MARK: - Loading

    /// Loads `householdID`'s choices. Sends anything changed offline first.
    func load(householdID: String) async {
        if householdID != self.householdID {
            generation += 1
            overview = nil
        }
        self.householdID = householdID
        await flush()
        guard let api else { return }
        let started = generation
        do {
            let loaded = try await session.authorized { token in
                try await api.leftovers(householdID: householdID, accessToken: token)
            }
            guard started == generation else { return }
            overview = loaded
        } catch is CancellationError {
            return
        } catch {
            // Without it every item is kept, as before.
            Self.logger.notice("Leftovers didn’t load: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// Loads `householdID`'s choices unless they're loaded or loading, for the many rows that
    /// show them (Shop's lines).
    func loadIfNeeded(householdID: String) async {
        guard !isLoading, householdID != self.householdID || overview == nil else { return }
        isLoading = true
        defer { isLoading = false }
        await load(householdID: householdID)
    }

    /// What a planned meal will leave some of that isn't simply kept. Empty when there's
    /// nothing to decide or the answer can't be had (offline and never loaded).
    func mealLeftovers(householdID: String, recipeID: String, entryID: String, servings: Int) async -> [MealLeftover] {
        guard let api else { return [] }
        do {
            return try await session.authorized { token in
                try await api.mealLeftovers(
                    householdID: householdID, recipeID: recipeID, entryID: entryID, servings: servings,
                    accessToken: token)
            }
        } catch {
            return []
        }
    }

    // MARK: - Changing

    func setDefault(_ choice: LeftoverChoice) async {
        await send(.setDefault(choice))
    }

    /// Sets the household's choice for `name`. `householdID` names the household when this store
    /// hasn't loaded one yet (I Made It on the Menu, which never opens the choices).
    func setChoice(_ choice: LeftoverChoice, for name: String, householdID: String? = nil) async {
        await send(.setChoice(name: name, choice: choice), householdID: householdID)
    }

    func removeChoice(for name: String) async {
        await send(.removeChoice(name: name))
    }

    /// "Keep what's left?": keep, or use it this week and toss the rest. `remember` makes it
    /// the item's choice.
    func answer(_ name: String, keep: Bool, remember: Bool) async {
        await send(.answer(name: name, keep: keep, remember: remember))
    }

    /// Queues `write` (so it shows at once) and sends it with anything older.
    private func send(_ write: LeftoverWrite, householdID given: String? = nil) async {
        if self.householdID == nil, let given { self.householdID = given }
        guard let householdID = given ?? self.householdID else { return }
        errorMessage = nil
        pending.append(PendingLeftoverWrite(householdID: householdID, write: write))
        // A long offline stretch can't grow the queue without bound.
        if pending.count > 100 { pending.removeFirst(pending.count - 100) }
        save()
        await flush()
        await reload()
    }

    private func reload() async {
        guard let api, let householdID, pending.allSatisfy({ $0.householdID != householdID }) else { return }
        let started = generation
        if let loaded = try? await session.authorized({ token in
            try await api.leftovers(householdID: householdID, accessToken: token)
        }), started == generation {
            overview = loaded
        }
    }

    /// Sends changes made offline, oldest first. Stops at the first one the API still can't take
    /// for lack of a connection; one it refuses outright is dropped.
    func flush() async {
        guard let api, !isFlushing, !pending.isEmpty else { return }
        isFlushing = true
        defer { isFlushing = false }
        while let next = pending.first {
            do {
                try await session.authorized { token in
                    try await Self.perform(next, api: api, accessToken: token)
                }
            } catch let error as APIError where Self.isUnreachable(error) {
                break
            } catch is CancellationError {
                break
            } catch {
                Self.logger.notice("Dropped a leftover change the API refused")
                errorMessage = String(localized: "That change didn’t save. Try again.")
            }
            pending.removeFirst()
            save()
        }
    }

    private static func perform(_ next: PendingLeftoverWrite, api: PantryAPI, accessToken: String) async throws {
        let id = next.householdID
        switch next.write {
        case .setDefault(let choice):
            _ = try await api.setLeftoverDefault(householdID: id, choice: choice, accessToken: accessToken)
        case .setChoice(let name, let choice):
            try await api.setLeftoverChoice(householdID: id, name: name, choice: choice, accessToken: accessToken)
        case .removeChoice(let name):
            try await api.removeLeftoverChoice(householdID: id, name: name, accessToken: accessToken)
        case .answer(let name, let keep, let remember):
            try await api.answerKeepWhatsLeft(
                householdID: id, request: AnswerKeepWhatsLeftRequest(name: name, keep: keep, remember: remember),
                accessToken: accessToken)
        }
    }

    /// Forgets everything for a sign-out.
    func reset() {
        generation += 1
        householdID = nil
        overview = nil
        pending = []
        errorMessage = nil
        save()
    }

    private func save() {
        if pending.isEmpty {
            defaults.removeObject(forKey: Self.pendingKey)
        } else if let data = try? JSONEncoder().encode(pending) {
            defaults.set(data, forKey: Self.pendingKey)
        }
    }

    static func isUnreachable(_ error: APIError) -> Bool {
        if case .transport = error { return true }
        return false
    }
}
