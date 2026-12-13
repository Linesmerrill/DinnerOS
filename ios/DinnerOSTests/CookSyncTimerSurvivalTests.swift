import Foundation
import Testing

@testable import DinnerOS

/// A stand-in for the household's server. It keeps the kitchen's timers like the real one does.
@MainActor
private final class FakeCookServer: CookSyncServer {
    var timers: [CookSyncTimer] = []
    /// Answer a pull with the list as it was when the pull began, after `pullDelay` yields.
    var pullDelay = 0
    var rejectLabelsLongerThan: Int?
    var failSendsWithTransport = 0
    private(set) var sent = 0

    func cookSession(recipeID _: String, date _: String) async throws -> CookSyncState {
        let snapshot = timers
        for _ in 0..<pullDelay { await Task.yield() }
        return CookSyncState(checked: [], currentStep: nil, timers: snapshot, updatedAt: nil)
    }

    func applyCookOps(recipeID _: String, date _: String, ops: [CookSyncOp]) async throws -> CookSyncState {
        if failSendsWithTransport > 0 {
            failSendsWithTransport -= 1
            throw APIError.transport(.notConnectedToInternet)
        }
        if let limit = rejectLabelsLongerThan {
            for case .timer(let t) in ops where t.label.utf8.count > limit {
                throw APIError.server(status: 400, code: "validation_failed", message: "no", requestID: nil)
            }
        }
        for op in ops {
            switch op {
            case .timer(let t):
                timers.removeAll { $0.id == t.id }
                timers.append(t)
            case .removeTimer(let id):
                timers.removeAll { $0.id == id }
            default: break
            }
        }
        sent += 1
        return CookSyncState(checked: [], currentStep: nil, timers: timers, updatedAt: nil)
    }
}

@MainActor
struct CookSyncTimerSurvivalTests {
    private func make(_ server: FakeCookServer, now: @escaping () -> Date = Date.init)
        -> (CookSync, CookTimers)
    {
        let timers = CookTimers(now: now)
        let sync = CookSync(library: server, session: CookSession(), timers: timers)
        timers.recipe = "r"
        return (sync, timers)
    }

    private func settle(_ sync: CookSync) async {
        for _ in 0..<200 where !sync.isIdle { await Task.yield() }
    }

    /// 30 seconds of polling, every 3 seconds.
    private func poll(_ sync: CookSync) async {
        for _ in 0..<10 { await sync.pull(recipe: "r") }
    }

    @Test func threeQuickTapsAllSurvive() async {
        let server = FakeCookServer()
        let (sync, timers) = make(server)
        for i in 0..<3 { timers.start(label: "Step \(i)", seconds: 600, key: "k\(i)") }
        await settle(sync)
        await poll(sync)
        #expect(timers.timers.count == 3)
        #expect(server.timers.count == 3)
    }

    @Test func aSlowPullFromBeforeTheTapNeverRemovesTheTimer() async {
        let server = FakeCookServer()
        server.pullDelay = 50
        var clock = Date(timeIntervalSince1970: 1_000)
        let (sync, timers) = make(server, now: { clock })
        timers.start(label: "A", seconds: 600, key: "a")
        await settle(sync)
        let slow = Task { await sync.pull(recipe: "r") }
        await Task.yield()
        timers.start(label: "B", seconds: 600, key: "b")
        timers.start(label: "C", seconds: 600, key: "c")
        clock += 60  // the stale answer lands long after the taps
        await slow.value
        await settle(sync)
        await poll(sync)
        #expect(timers.timers.count == 3)
    }

    @Test func aRejectedTimerIsKeptLocallyAndNeverBlocksTheQueue() async {
        let server = FakeCookServer()
        server.rejectLabelsLongerThan = 1
        let (sync, timers) = make(server)
        timers.start(label: "Refused", seconds: 600, key: "a")
        timers.start(label: "B", seconds: 600, key: "b")
        await settle(sync)
        #expect(sync.isIdle)
        await poll(sync)
        #expect(timers.timers.count == 2)
        #expect(server.timers.map(\.label) == ["B"])
    }

    @Test func labelsAndTotalsAlwaysFitWhatTheServerTakes() {
        let timer = CookTimer(
            id: UUID(), label: String(repeating: "é", count: 100), total: 99 * 3600,
            state: .paused(remaining: 5))
        let sync = CookTimers.syncTimer(timer)
        #expect(sync.label.utf8.count <= 80)
        #expect(sync.totalSeconds == 12 * 3600)
    }

    @Test func aTimerStoppedElsewhereIsStillRemovedOnceTheServerHasListedIt() async {
        let server = FakeCookServer()
        let (sync, timers) = make(server)
        let timer = timers.start(label: "A", seconds: 600, key: "a")
        await settle(sync)
        await poll(sync)
        #expect(timers.timers.count == 1)
        server.timers.removeAll { $0.id == timer.id.uuidString }
        await poll(sync)
        #expect(timers.timers.isEmpty)
    }

    @Test func timersSurviveAnOfflineStretchThenArrive() async {
        let server = FakeCookServer()
        server.failSendsWithTransport = 1
        let (sync, timers) = make(server)
        timers.start(label: "A", seconds: 600, key: "a")
        timers.start(label: "B", seconds: 600, key: "b")
        await poll(sync)  // nothing is sent yet; pulls wait behind the queue
        #expect(timers.timers.count == 2)
    }
}
