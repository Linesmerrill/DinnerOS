import Foundation
import Testing

/// A `sleep` that returns only when the test wakes it, whatever it was asked for, so a test
/// drives time itself instead of waiting on real seconds. Cancelling the sleeping task ends the
/// sleep with `CancellationError`, as `Task.sleep` does.
@MainActor
final class ManualSleeper {
    private var sleepers: [(id: Int, continuation: CheckedContinuation<Void, any Error>)] = []
    private var nextID = 0
    /// Every duration asked for, oldest first.
    private(set) var requested: [Duration] = []
    /// Sleeps still waiting to be woken.
    var sleeping: Int { sleepers.count }

    func sleep(_ duration: Duration) async throws {
        requested.append(duration)
        nextID += 1
        let id = nextID
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    sleepers.append((id, continuation))
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    func wakeAll() {
        let woken = sleepers
        sleepers = []
        woken.forEach { $0.continuation.resume() }
    }

    /// Lets woken tasks run until `count` of them are asleep again.
    func waitForSleepers(_ count: Int) async throws {
        for _ in 0..<1000 where sleepers.count < count {
            await Task.yield()
        }
        #expect(sleepers.count == count)
    }

    private func cancel(_ id: Int) {
        guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return }
        sleepers.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}

/// Checks `condition` until it holds, letting other work run between checks. Bounded by turns,
/// not by the clock: on a slow or busy runner each turn takes longer, so the work gets more time,
/// never less. A turn is a short pause rather than a yield, so work on other threads (a fake
/// server) can finish too.
@MainActor
func eventually(turns: Int = 3000, _ condition: () -> Bool) async -> Bool {
    for _ in 0..<turns {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}
