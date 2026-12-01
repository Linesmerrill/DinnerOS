import Foundation
import Synchronization
import Testing

@testable import DinnerOS

/// "Put the Groceries Away" answers at once and saves in the background (build 123: each Done
/// waited about 30 seconds on the save and a pantry reload). The answer shows immediately, is
/// kept on the phone until the API takes it, is retried when a save fails, and a response for an
/// earlier card never undoes a later one.
@MainActor
struct PrepAnswerQueueTests {
    private static let denver = TimeZone(identifier: "America/Denver") ?? .gmt
    private static let cardIDs = ["h1-pork", "h1-beef", "h1-chicken", "h1-salmon"]
    private static let names = ["Ground Pork", "Ground Beef", "Chicken Thighs", "Salmon"]

    private final class Recorder {
        var pantryRefreshes = 0
    }

    private struct Harness {
        let store: ShoppingStore
        let server: FakePrepServer
        let recorder: Recorder
        let defaults: UserDefaults
        let session: AuthSession
        /// The waits between tries: each lasts until the test wakes it.
        let sleeper: ManualSleeper
    }

    /// "Now" is Wednesday, September 16, 2026 at noon UTC: 2026-W38 in Denver.
    private func makeHarness(
        server: FakePrepServer = FakePrepServer(), defaults: UserDefaults? = nil, loaded: Bool = true
    ) async throws -> Harness {
        let defaults = try defaults ?? #require(UserDefaults(suiteName: "prep-answers-\(UUID().uuidString)"))
        let transport = StubTransport { request in try await server.handle(request) }
        let client = APIClient(baseURL: try #require(URL(string: Fixtures.baseURLString)), transport: transport)
        let stored = StoredSession(tokens: Fixtures.tokens(), user: Fixtures.user)
        let session = AuthSession(api: AuthAPI(client: client), store: InMemoryTokenStore(session: stored))
        await session.restore()
        let instant = try #require(JSONCoding.parseDate("2026-09-16T12:00:00Z"))
        let recorder = Recorder()
        let sleeper = ManualSleeper()
        let store = ShoppingStore(
            session: session, api: ShoppingAPI(client: client), checks: InMemoryGroceryChecks(), now: { instant },
            openURL: { _ in false }, defaults: defaults, sleep: { try await sleeper.sleep($0) })
        store.onPantryChanged = { recorder.pantryRefreshes += 1 }
        store.activate(householdID: "household-1", timeZone: Self.denver, weekStartsOn: .mon)
        store.setPermissions(canEdit: true, canConfirm: true)
        if loaded { await store.loadPrepSession() }
        return Harness(
            store: store, server: server, recorder: recorder, defaults: defaults, session: session, sleeper: sleeper)
    }

    private func card(_ store: ShoppingStore, _ index: Int) throws -> PrepCard {
        try #require(store.prepSession?.cards.first { $0.id == Self.cardIDs[index] })
    }

    // MARK: - Optimistic

    @Test func anAnswerShowsAtOnceWhileTheSaveWaits() async throws {
        let server = FakePrepServer(holding: true)
        let harness = try await makeHarness(server: server)
        let store = harness.store
        #expect(store.prepSession?.pending == 4)

        store.completePrepCard(try card(store, 0), portions: 2)

        // No await: the checklist already reads the answer.
        #expect(try card(store, 0).status == .done)
        #expect(store.prepSession?.pending == 3)
        #expect(store.prepSession?.done == 1)
        #expect(store.prepSession?.headline == "3 things to put away.")
        #expect(store.openPrepCards.map(\.id) == Array(Self.cardIDs.dropFirst()))
        #expect(store.pendingPrepAnswers.count == 1)
        #expect(harness.recorder.pantryRefreshes == 0)

        #expect(await eventually { server.heldCount == 1 })
        server.releaseAll()
        #expect(await eventually { store.pendingPrepAnswers.isEmpty })
        #expect(server.status(of: Self.cardIDs[0]) == "done")
        #expect(server.portions(of: Self.cardIDs[0]) == 2)
        #expect(try card(store, 0).status == .done)
        // The pantry and bell follow in the background, once.
        #expect(await eventually { harness.recorder.pantryRefreshes == 1 })
    }

    @Test func skippingIsAnsweredAtOnceAndNeedsNoPantryReload() async throws {
        let server = FakePrepServer(holding: true)
        let harness = try await makeHarness(server: server)
        let store = harness.store

        store.skipPrepCard(try card(store, 1))

        #expect(try card(store, 1).status == .skipped)
        #expect(store.prepSession?.skipped == 1)
        #expect(await eventually { server.heldCount == 1 })
        server.releaseAll()
        #expect(await eventually { store.pendingPrepAnswers.isEmpty })
        #expect(server.status(of: Self.cardIDs[1]) == "skipped")
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.recorder.pantryRefreshes == 0)
    }

    @Test func theLastAnswerFinishesTheChecklistBeforeAnySaveLands() async throws {
        let server = FakePrepServer(holding: true)
        let harness = try await makeHarness(server: server)
        let store = harness.store

        for index in 0..<4 {
            store.completePrepCard(try card(store, index), portions: nil)
        }

        #expect(store.prepSession?.state == .finished)
        #expect(store.prepSession?.hasWork == false)
        #expect(store.prepSession?.headline == "Everything’s put away.")
        #expect(store.openPrepCards.isEmpty)
        server.releaseAll(keepReleasing: true)
        #expect(await eventually { store.pendingPrepAnswers.isEmpty })
        #expect(store.prepSession?.state == .finished)
    }

    // MARK: - Order

    @Test func twoQuickAnswersBothSaveInTheOrderGiven() async throws {
        let server = FakePrepServer()
        let harness = try await makeHarness(server: server)
        let store = harness.store

        store.completePrepCard(try card(store, 0), portions: nil)
        store.skipPrepCard(try card(store, 1))

        #expect(await eventually { store.pendingPrepAnswers.isEmpty })
        #expect(server.answers == ["done \(Self.cardIDs[0])", "skip \(Self.cardIDs[1])"])
        #expect(server.status(of: Self.cardIDs[0]) == "done")
        #expect(server.status(of: Self.cardIDs[1]) == "skipped")
    }

    /// The response to the first card carries a session in which the second is still pending;
    /// the second card's answer, still waiting, stays laid over it.
    @Test func anEarlierCardsResponseDoesntUndoALaterCard() async throws {
        let server = FakePrepServer(holding: true)
        let harness = try await makeHarness(server: server)
        let store = harness.store

        store.completePrepCard(try card(store, 0), portions: nil)
        store.completePrepCard(try card(store, 1), portions: nil)
        #expect(await eventually { server.heldCount == 1 })

        server.releaseOne()
        #expect(await eventually { store.pendingPrepAnswers.count == 1 })
        // The API's copy now says card 0 is done and card 1 is still pending.
        #expect(try card(store, 0).status == .done)
        #expect(try card(store, 1).status == .done)
        #expect(store.prepSession?.pending == 2)

        #expect(await eventually { server.heldCount == 1 })
        server.releaseOne()
        #expect(await eventually { store.pendingPrepAnswers.isEmpty })
        #expect(try card(store, 1).status == .done)
        #expect(server.status(of: Self.cardIDs[1]) == "done")
    }

    /// A card skipped and then finished from "Go Back to the Skipped Ones" ends finished.
    @Test func theNewestAnswerToACardWins() async throws {
        let server = FakePrepServer(holding: true)
        let harness = try await makeHarness(server: server)
        let store = harness.store

        store.skipPrepCard(try card(store, 2))
        store.completePrepCard(try card(store, 2), portions: 1)

        #expect(try card(store, 2).status == .done)
        server.releaseAll(keepReleasing: true)
        #expect(await eventually { store.pendingPrepAnswers.isEmpty })
        #expect(server.answers == ["skip \(Self.cardIDs[2])", "done \(Self.cardIDs[2])"])
        #expect(server.status(of: Self.cardIDs[2]) == "done")
        #expect(try card(store, 2).status == .done)
    }

    /// A load that started before a save landed can't bring back a card the household answered.
    @Test func aSlowLoadDoesntBringBackAnAnsweredCard() async throws {
        let server = FakePrepServer()
        let harness = try await makeHarness(server: server)
        let store = harness.store
        server.holdLoads(true)
        let load = Task { await store.loadPrepSession() }
        #expect(await eventually { server.heldLoads == 1 })

        store.completePrepCard(try card(store, 0), portions: nil)
        #expect(await eventually { store.pendingPrepAnswers.isEmpty })
        server.holdLoads(false)
        await load.value

        #expect(try card(store, 0).status == .done)
        #expect(store.prepSession?.pending == 3)
    }

    // MARK: - Failures

    @Test func aFailedSaveIsRetriedAndSaysSoWhileItKeepsFailing() async throws {
        let server = FakePrepServer()
        server.failNext(4, status: nil)
        let harness = try await makeHarness(server: server)
        let store = harness.store
        let sleeper = harness.sleeper

        store.completePrepCard(try card(store, 0), portions: nil)

        // Two failures wait 1 and 2 seconds and say nothing yet.
        #expect(await eventually { sleeper.sleeping == 1 && server.attempts == 1 })
        #expect(sleeper.requested == [.seconds(1)])
        #expect(store.prepSaveProblem == nil)
        sleeper.wakeAll()
        #expect(await eventually { sleeper.sleeping == 1 && server.attempts == 2 })
        #expect(sleeper.requested == [.seconds(1), .seconds(2)])
        #expect(store.prepSaveProblem == nil)
        sleeper.wakeAll()

        // The third says so.
        #expect(await eventually { sleeper.sleeping == 1 && server.attempts == 3 })
        #expect(sleeper.requested == [.seconds(1), .seconds(2), .seconds(4)])
        #expect(store.prepSaveProblem?.message == "Couldn’t save Ground Pork. Trying again.")
        // The answer is kept, and the checklist still reads it.
        #expect(try card(store, 0).status == .done)
        #expect(store.pendingPrepAnswers.count == 1)

        // Try Again goes at once, without waiting out the 4 seconds.
        store.retryPrepSavesNow()
        #expect(await eventually { sleeper.sleeping == 1 && server.attempts == 4 })
        #expect(sleeper.requested == [.seconds(1), .seconds(2), .seconds(4), .seconds(8)])
        #expect(store.prepSaveProblem != nil)
        store.retryPrepSavesNow()
        #expect(await eventually { store.pendingPrepAnswers.isEmpty })
        #expect(store.prepSaveProblem == nil)
        #expect(server.attempts == 5)
        #expect(sleeper.requested.count == 4)
        #expect(server.status(of: Self.cardIDs[0]) == "done")
    }

    @Test func aServerErrorIsRetriedToo() async throws {
        let server = FakePrepServer()
        server.failNext(2, status: 503)
        let harness = try await makeHarness(server: server)
        let store = harness.store
        let sleeper = harness.sleeper

        store.skipPrepCard(try card(store, 3))

        #expect(await eventually { sleeper.sleeping == 1 && server.attempts == 1 })
        sleeper.wakeAll()
        #expect(await eventually { sleeper.sleeping == 1 && server.attempts == 2 })
        sleeper.wakeAll()
        #expect(await eventually { store.pendingPrepAnswers.isEmpty })
        #expect(server.attempts == 3)
        #expect(sleeper.requested == [.seconds(1), .seconds(2)])
        #expect(server.status(of: Self.cardIDs[3]) == "skipped")
    }

    /// The waits grow from 1 second and then hold at 30 seconds while the save keeps failing.
    @Test func theWaitsGrowThenHoldAtThirtySeconds() async throws {
        let server = FakePrepServer()
        server.failNext(7, status: nil)
        let harness = try await makeHarness(server: server)
        let store = harness.store
        let sleeper = harness.sleeper

        store.completePrepCard(try card(store, 1), portions: nil)

        for attempt in 1...7 {
            #expect(await eventually { sleeper.sleeping == 1 && server.attempts == attempt })
            sleeper.wakeAll()
        }
        #expect(await eventually { store.pendingPrepAnswers.isEmpty })
        #expect(server.attempts == 8)
        #expect(sleeper.requested == [1, 2, 4, 8, 15, 30, 30].map { Duration.seconds($0) })
    }

    /// A card the API no longer has (its order was removed) can't ever save: it's dropped and
    /// the checklist reloads, and the answers behind it still go.
    @Test func anAnswerTheAPIRefusesIsDroppedAndTheRestStillSave() async throws {
        let server = FakePrepServer()
        server.failNext(1, status: 404)
        let harness = try await makeHarness(server: server)
        let store = harness.store

        store.completePrepCard(try card(store, 0), portions: nil)
        store.completePrepCard(try card(store, 1), portions: nil)

        #expect(await eventually { store.pendingPrepAnswers.isEmpty })
        #expect(server.status(of: Self.cardIDs[0]) == "pending")
        #expect(server.status(of: Self.cardIDs[1]) == "done")
        #expect(store.prepSaveProblem == nil)
    }

    /// Answers given offline survive the app closing and go when it opens again.
    @Test func waitingAnswersSurviveARelaunch() async throws {
        let server = FakePrepServer()
        server.failNext(1000, status: nil)
        let first = try await makeHarness(server: server)
        first.store.completePrepCard(try card(first.store, 0), portions: 3)
        first.store.skipPrepCard(try card(first.store, 1))
        #expect(await eventually { server.attempts >= 1 })

        server.failNext(0, status: nil)
        let second = try await makeHarness(server: server, defaults: first.defaults, loaded: false)

        #expect(await eventually { second.store.pendingPrepAnswers.isEmpty })
        #expect(server.status(of: Self.cardIDs[0]) == "done")
        #expect(server.portions(of: Self.cardIDs[0]) == 3)
        #expect(server.status(of: Self.cardIDs[1]) == "skipped")
        #expect(first.defaults.data(forKey: ShoppingStore.pendingPrepAnswersKey) == nil)
    }

    @Test func signingOutForgetsWaitingAnswers() async throws {
        let server = FakePrepServer()
        server.failNext(1000, status: nil)
        let harness = try await makeHarness(server: server)
        harness.store.completePrepCard(try card(harness.store, 0), portions: nil)

        harness.store.reset()

        #expect(harness.store.pendingPrepAnswers.isEmpty)
        #expect(harness.store.prepSaveProblem == nil)
        #expect(harness.defaults.data(forKey: ShoppingStore.pendingPrepAnswersKey) == nil)
    }

    // MARK: - The overlay

    @Test func answersForAnotherWeekLeaveTheSessionAlone() throws {
        let session = try FakePrepServer().decodedSession()
        let other = PendingPrepAnswer(
            householdID: "household-1", week: "2026-W39", cardID: Self.cardIDs[0], name: "Ground Pork",
            status: .done, portions: nil)
        #expect(session.applying([other]) == session)
        #expect(session.applying([]) == session)
    }

    @Test func theOverlayCountsAndWordsLikeTheAPI() throws {
        let session = try FakePrepServer().decodedSession()
        func answer(_ index: Int, _ status: PrepCardStatus) -> PendingPrepAnswer {
            PendingPrepAnswer(
                householdID: "household-1", week: "2026-W38", cardID: Self.cardIDs[index], name: Self.names[index],
                status: status, portions: nil)
        }
        let three = session.applying([answer(0, .done), answer(1, .skipped), answer(2, .done)])
        #expect(three.pending == 1)
        #expect(three.done == 2)
        #expect(three.skipped == 1)
        #expect(three.state == .ready)
        #expect(three.headline == "One thing to put away.")
        let skippedThenDone = session.applying([answer(0, .skipped), answer(0, .done)])
        #expect(skippedThenDone.cards.first?.status == .done)
        #expect(skippedThenDone.skipped == 0)
    }
}

// MARK: - Fake API

/// The prep endpoints of the API, with answers held, failed or slowed on demand.
nonisolated final class FakePrepServer: Sendable {
    private struct State {
        var statuses: [String: String]
        var portions: [String: Int] = [:]
        var answers: [String] = []
        var attempts = 0
        var failures = 0
        var failureStatus: Int?
        var holding: Bool
        var keepReleasing = false
        var held: [CheckedContinuation<Void, Never>] = []
        var holdingLoads = false
        var heldLoadGates: [CheckedContinuation<Void, Never>] = []
    }

    private static let ids = ["h1-pork", "h1-beef", "h1-chicken", "h1-salmon"]
    private static let names = ["Ground Pork", "Ground Beef", "Chicken Thighs", "Salmon"]
    private let state: Mutex<State>

    init(holding: Bool = false) {
        state = Mutex(
            State(statuses: Dictionary(uniqueKeysWithValues: Self.ids.map { ($0, "pending") }), holding: holding))
    }

    var answers: [String] { state.withLock { $0.answers } }
    var attempts: Int { state.withLock { $0.attempts } }
    var heldCount: Int { state.withLock { $0.held.count } }
    var heldLoads: Int { state.withLock { $0.heldLoadGates.count } }
    func status(of id: String) -> String? { state.withLock { $0.statuses[id] } }
    func portions(of id: String) -> Int? { state.withLock { $0.portions[id] } }

    /// The next `count` saves fail: with `status`, or with no connection when it's nil.
    func failNext(_ count: Int, status: Int?) {
        state.withLock {
            $0.failures = count
            $0.failureStatus = status
        }
    }

    func releaseOne() {
        let gate = state.withLock { $0.held.isEmpty ? nil : $0.held.removeFirst() }
        gate?.resume()
    }

    /// Lets every held save go; with `keepReleasing`, later ones aren't held either.
    func releaseAll(keepReleasing: Bool = false) {
        let gates = state.withLock {
            let gates = $0.held
            $0.held = []
            if keepReleasing { $0.holding = false }
            return gates
        }
        gates.forEach { $0.resume() }
    }

    func holdLoads(_ hold: Bool) {
        let gates = state.withLock {
            $0.holdingLoads = hold
            let gates = hold ? [] : $0.heldLoadGates
            if !hold { $0.heldLoadGates = [] }
            return gates
        }
        gates.forEach { $0.resume() }
    }

    func decodedSession() throws -> PrepSession {
        try JSONCoding.makeDecoder().decode(PrepSession.self, from: Data(sessionJSON().utf8))
    }

    func handle(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        guard let url = request.url else { throw URLError(.badURL) }
        let parts = url.pathComponents
        if request.httpMethod == "GET", parts.last == "2026-W38" {
            // The answer is read as the request arrives, as the API would.
            let body = Data(sessionJSON().utf8)
            await withCheckedContinuation { gate in
                let held = state.withLock { s in
                    if s.holdingLoads { s.heldLoadGates.append(gate) }
                    return s.holdingLoads
                }
                if !held { gate.resume() }
            }
            return (200, body)
        }
        guard request.httpMethod == "POST", parts.count >= 2, let action = parts.last else {
            return (404, Fixtures.errorJSON(code: "not_found"))
        }
        let id = parts[parts.count - 2]
        await withCheckedContinuation { gate in
            let held = state.withLock { s in
                if s.holding { s.held.append(gate) }
                return s.holding
            }
            if !held { gate.resume() }
        }
        let outcome: Int? = try state.withLock { s -> Int? in
            s.attempts += 1
            if s.failures > 0 {
                s.failures -= 1
                guard let status = s.failureStatus else { throw URLError(.notConnectedToInternet) }
                return status
            }
            s.answers.append("\(action) \(id)")
            s.statuses[id] = action == "skip" ? "skipped" : "done"
            if action == "done",
                let body = request.httpBody,
                let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                let portions = json["portions"] as? Int
            {
                s.portions[id] = portions
            }
            return nil
        }
        if let outcome {
            return (outcome, Fixtures.errorJSON(code: outcome == 404 ? "not_found" : "unavailable"))
        }
        let index = Self.ids.firstIndex(of: id) ?? 0
        let result = #"{"card":\#(cardJSON(index)),"session":\#(sessionJSON())}"#
        return (200, Data(result.utf8))
    }

    private func sessionJSON() -> String {
        let statuses = state.withLock { $0.statuses }
        let pending = statuses.values.count(where: { $0 == "pending" })
        let done = statuses.values.count(where: { $0 == "done" })
        let skipped = statuses.values.count(where: { $0 == "skipped" })
        let headline =
            pending == 0
            ? "Everything’s put away." : pending == 1 ? "One thing to put away." : "\(pending) things to put away."
        let cards = Self.ids.indices.map(cardJSON).joined(separator: ",")
        return #"""
            {"week":"2026-W38","state":"\#(pending == 0 ? "finished" : "ready")","headline":"\#(headline)",
             "pending":\#(pending),"done":\#(done),"skipped":\#(skipped),"updatedAt":null,"cards":[\#(cards)]}
            """#
    }

    private func cardJSON(_ index: Int) -> String {
        let id = Self.ids[index]
        let status = state.withLock { $0.statuses[id] } ?? "pending"
        return #"""
            {"id":"\#(id)","handoffId":"h1","lineId":"l\#(index)","status":"\#(status)",
             "name":"\#(Self.names[index])","category":"meat-seafood","productName":"\#(Self.names[index])",
             "unit":"oz","bought":"24","boughtValue":24,"needed":"10","neededValue":10,
             "surplus":"14","surplusValue":14,"surplusPercent":58,"surplusText":"This week uses 10 oz of 24 oz",
             "freezable":true,"frozen":false,"instruction":"Keep 10 oz out.","reminder":"list",
             "reminderText":"","meals":[],"portions":null,"frozenItemId":null,"frozenPortions":0,
             "answeredAt":null,"suggestions":[]}
            """#
    }
}
