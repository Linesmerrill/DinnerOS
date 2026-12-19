import Foundation
import Testing

@testable import DinnerOS

/// The cooking screen's timers with household sync on, against a server that behaves like the
/// API's (api/internal/cooking): each change replaces the timer with its id, a stop removes it,
/// at most 20 are kept, and a timer with a bad label or length is turned away with a 400.
///
/// The UI tests seed their timers with QA_COOK_TIMERS, which keeps them off sync, so none of
/// them saw a timer the kitchen's sync took away (Merrill, Dec 13: three timers started on the
/// recipe card, two shown).
@MainActor
struct CookSyncTimerTests {
    /// A clock the test moves: the timers judge "how long ago" by it.
    final class Clock {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    }

    /// The kitchen as the API keeps it.
    final class FakeKitchen: CookSyncServer {
        var timers: [CookSyncTimer] = []
        var checked: Set<String> = []
        var step: Int?
        /// How long a pull takes. It answers with the kitchen as it was when it was asked.
        var pullDelay: Duration = .zero
        /// How long a send takes.
        var sendDelay: Duration = .zero
        /// Sends to turn away with a 400, the next ones first.
        var rejectNext = 0
        private(set) var sendCount = 0
        private(set) var rejected = 0

        func cookSession(recipeID: String, date: String) async throws -> CookSyncState {
            let asked = state(recipe: recipeID)
            if pullDelay > .zero { try await Task.sleep(for: pullDelay) }
            return asked
        }

        func applyCookOps(recipeID: String, date: String, ops: [CookSyncOp]) async throws -> CookSyncState {
            sendCount += 1
            if sendDelay > .zero { try await Task.sleep(for: sendDelay) }
            if rejectNext > 0 {
                rejectNext -= 1
                rejected += 1
                throw APIError.server(
                    status: 400, code: "validation_failed", message: "a timer needs an id", requestID: nil)
            }
            for op in ops {
                switch op {
                case .check(let ids): checked.formUnion(ids)
                case .uncheck(let ids): checked.subtract(ids)
                case .step(let s): step = s
                case .timer(let t):
                    guard !t.id.isEmpty, t.label.count <= 80, (1...12 * 3600).contains(t.totalSeconds) else {
                        rejected += 1
                        throw APIError.server(
                            status: 400, code: "validation_failed", message: "bad timer", requestID: nil)
                    }
                    if let i = timers.firstIndex(where: { $0.id == t.id }) {
                        timers[i] = t
                    } else {
                        timers.append(t)
                        timers = Array(timers.suffix(20))
                    }
                case .removeTimer(let id): timers.removeAll { $0.id == id }
                }
            }
            return state(recipe: recipeID)
        }

        private func state(recipe: String) -> CookSyncState {
            CookSyncState(checked: Array(checked), currentStep: step, timers: timers, updatedAt: nil)
        }
    }

    private func make(_ kitchen: FakeKitchen, clock: Clock) -> (CookTimers, CookSync) {
        let timers = CookTimers(now: { clock.now })
        let sync = CookSync(
            server: kitchen, session: CookSession(), timers: timers, pollEvery: .milliseconds(20),
            retryAfter: .milliseconds(20))
        sync.follow(recipe: "recipe-1")
        return (timers, sync)
    }

    /// Lets the sync's tasks run for `ms` milliseconds of real time.
    private func settle(_ ms: Int = 120) async {
        try? await Task.sleep(for: .milliseconds(ms))
    }

    /// 30 seconds of the kitchen's 3-second checks, the clock moving with them.
    private func poll30Seconds(_ clock: Clock) async {
        for _ in 0..<10 {
            clock.advance(3)
            await settle(60)
        }
    }

    private func start(_ timers: CookTimers, _ label: String, _ seconds: Int, step: Int) {
        _ = step
        timers.start(label: label, seconds: seconds)
    }

    /// The whole morning at once: a slow check in flight while the timers start, quick taps, a
    /// send the server turns away, then 30 seconds of checks.
    @Test func threeTimersStayThroughSlowPullsARejectedSendAndQuickTaps() async {
        let kitchen = FakeKitchen()
        let clock = Clock()
        let (timers, sync) = make(kitchen, clock: clock)
        defer { sync.stop() }
        kitchen.pullDelay = .milliseconds(150)
        await settle(40)  // a slow check is on its way, carrying the empty kitchen
        kitchen.sendDelay = .milliseconds(30)
        kitchen.rejectNext = 1
        start(timers, "Rice", 1080, step: 2)
        start(timers, "Meatballs", 960, step: 3)
        start(timers, "Ginger", 30, step: 2)
        clock.advance(11)  // past the old 10-second grace while the slow check is still out
        await poll30Seconds(clock)
        let labels = Set(timers.timers.map(\.label))
        #expect(labels == ["Rice", "Meatballs", "Ginger"], "Shown: \(labels.sorted())")
        #expect(kitchen.rejected >= 1)
        #expect(sync.pending == 0, "Changes still waiting: \(sync.pending)")
    }

    /// Merrill, build 154: the same chip tapped three times is three timers, with sync on, and
    /// none is merged or replaced by the kitchen.
    @Test func theSameTimeTappedThreeTimesStaysThreeTimers() async {
        let kitchen = FakeKitchen()
        let clock = Clock()
        let (timers, sync) = make(kitchen, clock: clock)
        defer { sync.stop() }
        for _ in 0..<3 { start(timers, "Ginger", 30, step: 2) }
        await poll30Seconds(clock)
        #expect(timers.timers.map(\.label) == ["Ginger", "Ginger (2)", "Ginger (3)"])
        #expect(kitchen.timers.count == 3)
    }

    /// The morning's own names: the server called both the 30-second ginger and the meatballs'
    /// 16 minutes "Ginger". Two timers with one name are still two, with sync on.
    @Test func twoTimersWithTheSameNameBothStay() async {
        let kitchen = FakeKitchen()
        let clock = Clock()
        let (timers, sync) = make(kitchen, clock: clock)
        defer { sync.stop() }
        start(timers, "Ginger", 960, step: 3)
        await settle()
        start(timers, "Rice", 1080, step: 2)
        await settle()
        start(timers, "Ginger", 30, step: 2)
        await poll30Seconds(clock)
        #expect(timers.timers.map(\.label) == ["Ginger", "Rice", "Ginger"], "Shown: \(timers.timers.map(\.label))")
        #expect(kitchen.timers.count == 3)
    }

    /// Taps faster than a send: each timer still reaches the kitchen, with no further change to
    /// carry it. A change made during a send used to wait for the next one.
    @Test func quickTapsAllReachTheKitchen() async {
        let kitchen = FakeKitchen()
        let clock = Clock()
        let (timers, sync) = make(kitchen, clock: clock)
        defer { sync.stop() }
        kitchen.sendDelay = .milliseconds(50)
        start(timers, "Rice", 1080, step: 2)
        await settle(10)
        start(timers, "Meatballs", 960, step: 3)
        start(timers, "Ginger", 30, step: 2)
        await poll30Seconds(clock)
        #expect(kitchen.timers.count == 3, "The kitchen holds \(kitchen.timers.map(\.label))")
        #expect(timers.timers.count == 3, "Shown: \(timers.timers.map(\.label))")
    }

    /// A check that left before a timer started and lands after its send, more than 10 seconds
    /// on, never takes the timer away.
    @Test func aSlowCheckNeverTakesAwayANewTimer() async {
        let kitchen = FakeKitchen()
        let clock = Clock()
        let (timers, sync) = make(kitchen, clock: clock)
        defer { sync.stop() }
        kitchen.pullDelay = .milliseconds(200)
        await settle(30)
        start(timers, "Rice", 1080, step: 2)
        await settle(20)
        clock.advance(12)
        await settle(300)
        #expect(timers.timers.map(\.label) == ["Rice"], "Shown: \(timers.timers.map(\.label))")
        kitchen.pullDelay = .zero
        await poll30Seconds(clock)
        #expect(timers.timers.map(\.label) == ["Rice"])
    }

    /// A send the server turns away every time (a label past its 80 characters: two dishes open,
    /// "Step 3, " and a long recipe name) doesn't hold up the ones after it, and the timer it
    /// carried stays on this device: only the server saying it was stopped takes one away.
    @Test func aRejectedSendKeepsItsTimerAndTheRestStillGo() async {
        let kitchen = FakeKitchen()
        let clock = Clock()
        let (timers, sync) = make(kitchen, clock: clock)
        defer { sync.stop() }
        // A long name is now cut to fit before it is sent, so it no longer gets turned away.
        // The kitchen turns this one away instead, as it would any timer it can't take.
        let rejected = "Meatballs"
        kitchen.rejectNext = 1
        start(timers, rejected, 960, step: 3)
        await settle()
        start(timers, "Rice", 1080, step: 2)
        await poll30Seconds(clock)
        #expect(Set(timers.timers.map(\.label)) == [rejected, "Rice"], "Shown: \(timers.timers.map(\.label))")
        #expect(kitchen.timers.map(\.label) == ["Rice"], "The kitchen holds \(kitchen.timers.map(\.label))")
        #expect(sync.pending == 0, "Changes still waiting: \(sync.pending)")
    }

    /// A name too long for the kitchen is cut to fit, so the timer is kept there too.
    @Test func aLongNameIsCutToFitAndStillSyncs() async {
        let kitchen = FakeKitchen()
        let clock = Clock()
        let (timers, sync) = make(kitchen, clock: clock)
        defer { sync.stop() }
        let long = "Step 3, Sweet Chili Glazed Chicken Thighs with Garlicky Green Beans and Jasmine Rice"
        #expect(long.count > 80)
        start(timers, long, 960, step: 3)
        await poll30Seconds(clock)
        #expect(timers.timers.first?.label.count == 80)
        #expect(kitchen.timers.count == 1)
        #expect(kitchen.rejected == 0)
    }

    /// Stopped on another device: gone here too, once the kitchen no longer has it.
    @Test func aTimerStoppedElsewhereGoesHereToo() async {
        let kitchen = FakeKitchen()
        let clock = Clock()
        let (timers, sync) = make(kitchen, clock: clock)
        defer { sync.stop() }
        start(timers, "Rice", 1080, step: 2)
        start(timers, "Meatballs", 960, step: 3)
        await poll30Seconds(clock)
        #expect(kitchen.timers.count == 2)
        kitchen.timers.removeAll { $0.label == "Rice" }
        await poll30Seconds(clock)
        #expect(timers.timers.map(\.label) == ["Meatballs"])
    }

    /// Started on another device: shows up here.
    @Test func aTimerStartedElsewhereShowsUp() async {
        let kitchen = FakeKitchen()
        let clock = Clock()
        let (timers, sync) = make(kitchen, clock: clock)
        defer { sync.stop() }
        kitchen.timers = [
            CookSyncTimer(
                id: UUID().uuidString, label: "Rice", totalSeconds: 1080, endsAt: clock.now.addingTimeInterval(1080),
                remainingSeconds: nil, finished: false)
        ]
        await poll30Seconds(clock)
        #expect(timers.timers.map(\.label) == ["Rice"])
    }
}
