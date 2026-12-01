import Foundation

/// Where the Walmart page is in loading, so the chooser never sits on a blank page: it says it's
/// opening, shows the page once something is on it, or says it didn't load and offers to try
/// again.
///
/// A committed page isn't enough to count as shown: on the Duo (build 123) Walmart's page
/// committed and then painted nothing, and the screen stayed white with no word of why. Only
/// content on the page, read from the page itself, counts.
nonisolated struct WalmartPageLoad: Equatable {
    enum Failure: Equatable {
        /// The phone has no internet.
        case offline
        /// Walmart's page failed, crashed, or showed nothing in time.
        case didntLoad
    }

    enum Phase: Equatable {
        case loading
        case shown
        case failed(Failure)
    }

    /// How long a page may stay blank before it counts as not loaded.
    static let timeout: TimeInterval = 15

    private(set) var phase: Phase = .loading
    /// Counts loads, so a timer from an earlier load can't fail a newer one.
    private(set) var attempt = 0

    /// A new load starts: loading again, whatever came before.
    mutating func start() {
        attempt += 1
        phase = .loading
    }

    /// The page has something on it.
    mutating func painted() {
        if phase == .loading { phase = .shown }
    }

    /// A navigation failed with this error code (`NSURLError…`).
    mutating func failed(code: Int) {
        // A newer load replacing this one isn't a failure.
        if code == NSURLErrorCancelled { return }
        // A page already on screen stays; a later hiccup (an ad, a tracker) doesn't hide it.
        guard phase == .loading else { return }
        phase = .failed(Self.isOffline(code: code) ? .offline : .didntLoad)
    }

    /// The page's web content stopped (Walmart's own script crashed it), leaving it blank even
    /// after it had shown.
    mutating func crashed() {
        phase = .failed(.didntLoad)
    }

    /// The load's time is up: still nothing on the page means it didn't load.
    mutating func timedOut(attempt: Int) {
        guard attempt == self.attempt, phase == .loading else { return }
        phase = .failed(.didntLoad)
    }

    static func isOffline(code: Int) -> Bool {
        [
            NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed,
            NSURLErrorInternationalRoamingOff, NSURLErrorCallIsActive,
        ].contains(code)
    }

    /// True when the page has words or a loaded picture on it.
    static let hasContentScript = """
        (() => {
          const body = document.body;
          if (!body) { return false; }
          if ((body.innerText || '').trim().length > 0) { return true; }
          return Array.from(document.images).some((i) => i.complete && i.naturalWidth > 0);
        })()
        """
}
