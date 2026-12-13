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

/// Issue 5, build 151: three timers started from the card showed as two. Timers were matched by
/// name alone, so two steps cooking the same thing, or two times in one step, became one timer.
@MainActor
struct EveryTappedTimerIsItsOwnTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func tap(_ timers: CookTimers, step: Int, low: Int, subject: String?, dish: String = "Test pasta") {
        let request = CookTimerRequest(step: step, lowSeconds: low, highSeconds: low, subject: subject)
        timers.start(
            label: request.subject ?? "Step \(step)", seconds: low, key: "\(dish)|\(request.id)")
    }

    @Test func twoStepsCookingTheSameThingAreTwoTimers() {
        let timers = CookTimers(now: { self.start })
        tap(timers, step: 2, low: 600, subject: "Pasta")
        tap(timers, step: 5, low: 600, subject: "Pasta")
        tap(timers, step: 6, low: 300, subject: "Sauce")
        #expect(timers.timers.count == 3)
        for t in timers.timers { timers.remove(t.id) }
    }

    @Test func twoTimesInOneStepAreTwoTimers() {
        let timers = CookTimers(now: { self.start })
        tap(timers, step: 3, low: 60, subject: nil)
        tap(timers, step: 3, low: 300, subject: nil)
        #expect(timers.timers.count == 2)
        for t in timers.timers { timers.remove(t.id) }
    }

    @Test func tappingTheExactSameTimeAgainReusesIt() {
        let timers = CookTimers(now: { self.start })
        tap(timers, step: 2, low: 600, subject: "Pasta")
        tap(timers, step: 2, low: 600, subject: "Pasta")
        #expect(timers.timers.count == 1)
        for t in timers.timers { timers.remove(t.id) }
    }
}
