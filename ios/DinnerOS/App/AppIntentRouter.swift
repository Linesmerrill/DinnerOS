import Foundation
import Observation

/// Where something outside the app wants it to go: a Home Screen quick action, a widget, a link,
/// or an App Intent. The views that own those screens read it and clear it once they've shown
/// the destination.
@Observable
final class AppIntentRouter {
    /// Siri planned this week; the Menu tab opens its suggestions for review.
    var autopilotReviewWeek: ISOWeek?
    /// A widget asked to plan this week; the Menu tab starts Autopilot.
    var planWeekRequested = false

    /// A quick action, widget or link waiting for the tab shell, which takes it (`take()`) when
    /// it's on screen: right away, or once sign-in and household setup are done.
    private(set) var pendingDestination: AppDestination?
    /// Bumped to close every sheet (`.dsSheet`) before a destination opens.
    private(set) var sheetDismissal = 0
    /// Sheets holding unsaved changes (`.holdsDestinations(_:)`). While there are any, a
    /// destination is dropped and the sheet stays as it was.
    private(set) var holds: Set<UUID> = []

    @ObservationIgnored private var lastTaken: (destination: AppDestination, at: Date)?
    @ObservationIgnored private let now: () -> Date

    /// How long after a destination opens the same one is taken as a repeat, not a new ask: a
    /// launch can hand the same quick action over twice.
    static let repeatWindow: TimeInterval = 1

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    /// Asks the app to open `destination`. `false` when it's a repeat: the same destination
    /// already waiting, or opened a moment ago. A different one replaces whatever was waiting.
    @discardableResult
    func open(_ destination: AppDestination) -> Bool {
        if pendingDestination == destination { return false }
        if let lastTaken, lastTaken.destination == destination,
            now().timeIntervalSince(lastTaken.at) < Self.repeatWindow
        {
            return false
        }
        pendingDestination = destination
        return true
    }

    /// Takes the waiting destination, for the tab shell to open. `nil` when there's none, or
    /// when a sheet with unsaved changes is up: then it's dropped, so the app doesn't jump
    /// somewhere later out of nowhere.
    func take() -> AppDestination? {
        guard let destination = pendingDestination else { return nil }
        pendingDestination = nil
        guard holds.isEmpty else { return nil }
        lastTaken = (destination, now())
        return destination
    }

    /// Closes every sheet, as switching to another screen should.
    func dismissSheets() {
        sheetDismissal += 1
    }

    /// A sheet's unsaved changes, on or off.
    func setHold(_ id: UUID, _ isHolding: Bool) {
        if isHolding {
            holds.insert(id)
        } else {
            holds.remove(id)
        }
    }
}
