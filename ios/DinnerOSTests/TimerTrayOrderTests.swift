import Foundation
import Testing

@testable import DinnerOS

/// Merrill's build 148 review: timers sorted soonest first, and one timer per step.
@MainActor
struct TimerTraySortAndOneEachTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func timersAreSoonestFirst() {
        let timers = CookTimers(now: { self.start })
        let long = timers.start(label: "Step 1", seconds: 900)
        let short = timers.start(label: "Step 2", seconds: 120)
        let middle = timers.start(label: "Step 3", seconds: 300)
        #expect(timers.ordered(at: start).map(\.id) == [short.id, middle.id, long.id])
        // The order they were started in is left as it was.
        #expect(timers.timers.map(\.id) == [long.id, short.id, middle.id])
        for t in timers.timers { timers.remove(t.id) }
    }

    @Test func aPausedTimerFallsBehindAsOthersRunDown() {
        var now = start
        let timers = CookTimers(now: { now })
        let paused = timers.start(label: "Step 1", seconds: 300)
        let running = timers.start(label: "Step 2", seconds: 400)
        timers.pause(paused.id)
        #expect(timers.ordered(at: now).map(\.id) == [paused.id, running.id])
        now = start.addingTimeInterval(200)
        #expect(timers.ordered(at: now).map(\.id) == [running.id, paused.id])
        for t in timers.timers { timers.remove(t.id) }
    }

    @Test func aStepGetsOneTimer() {
        let timers = CookTimers(now: { self.start })
        let first = timers.start(label: "Step 2", seconds: 300)
        let again = timers.start(label: "Step 2", seconds: 600)
        #expect(again.id == first.id)
        #expect(timers.timers.count == 1)
        // Another step still gets its own.
        timers.start(label: "Step 3", seconds: 300)
        #expect(timers.timers.count == 2)
        // A paused one is kept too.
        timers.pause(first.id)
        timers.start(label: "Step 2", seconds: 300)
        #expect(timers.timers.count == 2)
        // A finished one starts over, still one timer for the step.
        timers.finish(first.id)
        let restarted = timers.start(label: "Step 2", seconds: 300)
        #expect(restarted.id != first.id)
        #expect(timers.timers.filter { $0.label == "Step 2" }.count == 1)
        for t in timers.timers { timers.remove(t.id) }
    }
}
