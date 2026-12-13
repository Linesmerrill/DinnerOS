import Foundation
import OSLog

/// One change to a shared cooking session.
nonisolated enum CookSyncOp: Equatable, Sendable {
    case check([String])
    case uncheck([String])
    case step(Int?)
    case timer(CookSyncTimer)
    case removeTimer(String)
}

/// A kitchen timer as every device shows it: running (`endsAt`), paused (`remainingSeconds`),
/// or finished.
nonisolated struct CookSyncTimer: Codable, Equatable, Sendable {
    let id: String
    let label: String
    let totalSeconds: Int
    var endsAt: Date?
    var remainingSeconds: Int?
    var finished: Bool
}

/// A dish's shared cooking state, with the day's timers.
nonisolated struct CookSyncState: Decodable, Equatable, Sendable {
    let checked: [String]
    let currentStep: Int?
    let timers: [CookSyncTimer]
    let updatedAt: Date?
}

extension CookSyncOp: Encodable {
    private enum Keys: String, CodingKey { case op, ids, step, timer, id }

    nonisolated func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .check(let ids):
            try c.encode("check", forKey: .op)
            try c.encode(ids, forKey: .ids)
        case .uncheck(let ids):
            try c.encode("uncheck", forKey: .op)
            try c.encode(ids, forKey: .ids)
        case .step(let step):
            try c.encode("step", forKey: .op)
            try c.encodeIfPresent(step, forKey: .step)
        case .timer(let timer):
            try c.encode("timer", forKey: .op)
            try c.encode(timer, forKey: .timer)
        case .removeTimer(let id):
            try c.encode("removeTimer", forKey: .op)
            try c.encode(id, forKey: .id)
        }
    }
}

private nonisolated struct CookSyncRequest: Encodable {
    let date: String
    let ops: [CookSyncOp]
}

extension RecipesAPI {
    func cookSession(householdID: String, recipeID: String, date: String, accessToken: String) async throws
        -> CookSyncState
    {
        let encoded = APIRequest.encodePathSegment(recipeID)
        var request = APIRequest.get("/api/v1/households/\(householdID)/cook-sessions/\(encoded)")
        request.queryItems = [URLQueryItem(name: "date", value: date)]
        return try await client.send(request.authorized(with: accessToken))
    }

    func applyCookOps(householdID: String, recipeID: String, date: String, ops: [CookSyncOp], accessToken: String)
        async throws -> CookSyncState
    {
        let encoded = APIRequest.encodePathSegment(recipeID)
        let request = try APIRequest.post(
            "/api/v1/households/\(householdID)/cook-sessions/\(encoded)/ops",
            body: CookSyncRequest(date: date, ops: ops))
        return try await client.send(request.authorized(with: accessToken))
    }
}

/// Where a cooking screen's changes go and the kitchen's state comes from: the API, or a test's
/// own server.
protocol CookSyncServer: AnyObject {
    func cookSession(recipeID: String, date: String) async throws -> CookSyncState
    func applyCookOps(recipeID: String, date: String, ops: [CookSyncOp]) async throws -> CookSyncState
}

extension RecipeLibrary: CookSyncServer {}

/// Keeps a cooking screen in step with the household's other devices: sends each change as it
/// happens, and while the screen is open, checks every few seconds for everyone else's.
/// Offline, changes wait and go when the connection comes back.
@MainActor
final class CookSync {
    private let server: any CookSyncServer
    private let session: CookSession
    private let timers: CookTimers
    private var queue: [(recipe: String, op: CookSyncOp)] = []
    private var sending = false
    /// Sends started so far: a pull that began before the latest one carries the kitchen as it
    /// was before that change, so it's not used.
    private var sends = 0
    private var polling: Task<Void, Never>?
    private let date: String
    private let pollEvery: Duration
    private let retryAfter: Duration
    private static let logger = Logger(subsystem: "com.linesmerrill.dinneros", category: "cook-sync")

    convenience init(library: RecipeLibrary, session: CookSession, timers: CookTimers, now: Date = .now) {
        self.init(server: library, session: session, timers: timers, now: now)
    }

    init(
        server: any CookSyncServer, session: CookSession, timers: CookTimers, now: Date = .now,
        pollEvery: Duration = .seconds(3), retryAfter: Duration = .seconds(3)
    ) {
        self.server = server
        self.session = session
        self.timers = timers
        self.pollEvery = pollEvery
        self.retryAfter = retryAfter
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        date = formatter.string(from: now)
        session.onChange = { [weak self] recipe, ops in self?.enqueue(ops, recipe: recipe) }
        timers.onChange = { [weak self] timer, recipe in self?.enqueue([.timer(timer)], recipe: recipe) }
        timers.onRemove = { [weak self] id, recipe in self?.enqueue([.removeTimer(id)], recipe: recipe) }
    }

    /// Follows `recipe` until the next call or `stop()`.
    func follow(recipe: String) {
        timers.recipe = recipe
        polling?.cancel()
        let every = pollEvery
        polling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pull(recipe: recipe)
                do { try await Task.sleep(for: every) } catch { return }
            }
        }
    }

    func stop() {
        polling?.cancel()
        polling = nil
    }

    /// Changes not yet on the server (for the tests).
    var pending: Int { queue.count }

    private func enqueue(_ ops: [CookSyncOp], recipe: String) {
        queue += ops.map { (recipe, $0) }
        Task { await flush() }
    }

    /// Sends what's waiting, oldest first, until nothing is: a change made during a send goes
    /// right after it. It used to wait for the next change, since the send still in progress
    /// turned the follow-up away, and the kitchen stopped updating in the meantime.
    private func flush() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        while let first = queue.first {
            let recipe = first.recipe
            let batch = queue.prefix { $0.recipe == recipe }.map(\.op)
            sends += 1
            do {
                let state = try await server.applyCookOps(recipeID: recipe, date: date, ops: Array(batch))
                queue.removeFirst(batch.count)
                timers.confirm(state.timers)
                if queue.isEmpty { apply(state, recipe: recipe) }
            } catch let error as APIError where Self.isRejected(error) {
                // The server won't take it, however often it's sent: drop it so the rest still
                // goes. A timer it started stays on this device.
                Self.logger.error("Cook sync change rejected: \(error.code ?? "", privacy: .public)")
                queue.removeFirst(batch.count)
            } catch {
                // Offline or the server is asleep: keep the changes and try again shortly.
                Self.logger.notice("Cook sync send failed; retrying")
                do { try await Task.sleep(for: retryAfter) } catch { return }
            }
        }
    }

    /// A 4xx the server means: the change itself is wrong. Signing in again (401), a timeout, or
    /// too many requests can still go through later.
    static func isRejected(_ error: APIError) -> Bool {
        guard let status = error.status else { return false }
        return (400..<500).contains(status) && ![401, 408, 429].contains(status)
    }

    private func pull(recipe: String) async {
        // A change of ours still on its way wins over what the server says right now.
        guard queue.isEmpty, !sending else { return }
        let sendsBefore = sends
        guard let state = try? await server.cookSession(recipeID: recipe, date: date) else { return }
        // Something was sent while this was on its way: the answer is older than that change.
        guard queue.isEmpty, !sending, sends == sendsBefore else { return }
        apply(state, recipe: recipe)
    }

    private func apply(_ state: CookSyncState, recipe: String) {
        session.apply(checked: Set(state.checked), step: state.currentStep, recipe: recipe)
        timers.reconcile(state.timers, recipe: recipe)
    }
}
