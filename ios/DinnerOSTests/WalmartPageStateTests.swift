import Foundation
import Testing

@testable import DinnerOS

/// The Walmart chooser's page state on its own: loading, shown once something is on it, or
/// failed with a reason.
struct WalmartPageLoadTests {
    @Test func startsLoadingAndShowsOncePainted() {
        var load = WalmartPageLoad()
        load.start()
        #expect(load.phase == .loading)
        load.painted()
        #expect(load.phase == .shown)
    }

    @Test func noInternetSaysOffline() {
        for code in [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed] {
            var load = WalmartPageLoad()
            load.start()
            load.failed(code: code)
            #expect(load.phase == .failed(.offline))
        }
    }

    @Test func otherErrorsSayItDidntLoad() {
        for code in [NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorUnknown, NSURLErrorBadServerResponse] {
            var load = WalmartPageLoad()
            load.start()
            load.failed(code: code)
            #expect(load.phase == .failed(.didntLoad))
        }
    }

    @Test func aReplacedLoadIsntAFailure() {
        var load = WalmartPageLoad()
        load.start()
        load.failed(code: NSURLErrorCancelled)
        #expect(load.phase == .loading)
    }

    @Test func aLaterHiccupDoesntHideAPageAlreadyShown() {
        var load = WalmartPageLoad()
        load.start()
        load.painted()
        load.failed(code: NSURLErrorTimedOut)
        #expect(load.phase == .shown)
    }

    @Test func aBlankPageTimesOut() {
        var load = WalmartPageLoad()
        load.start()
        load.timedOut(attempt: load.attempt)
        #expect(load.phase == .failed(.didntLoad))
    }

    @Test func aShownPageDoesntTimeOut() {
        var load = WalmartPageLoad()
        load.start()
        load.painted()
        load.timedOut(attempt: load.attempt)
        #expect(load.phase == .shown)
    }

    @Test func anEarlierLoadsTimerCantFailANewerLoad() {
        var load = WalmartPageLoad()
        load.start()
        let first = load.attempt
        load.start()
        load.timedOut(attempt: first)
        #expect(load.phase == .loading)
    }

    @Test func aCrashFailsEvenAfterShowingAndTryAgainStartsOver() {
        var load = WalmartPageLoad()
        load.start()
        load.painted()
        load.crashed()
        #expect(load.phase == .failed(.didntLoad))
        load.start()
        #expect(load.phase == .loading)
    }

    @Test func aFailureOnlyClearsOnANewLoad() {
        var load = WalmartPageLoad()
        load.start()
        load.failed(code: NSURLErrorNotConnectedToInternet)
        load.painted()
        #expect(load.phase == .failed(.offline))
        load.start()
        #expect(load.phase == .loading)
    }
}

/// The chooser's page never sits on a blank page: it says it's loading, or that it didn't load.
@MainActor
struct WalmartPageStateTests {
    private let lime = URL(string: "https://www.walmart.com/search?q=lime")!

    @Test func aCommittedPageStaysLoadingUntilSomethingIsOnIt() {
        // Build 123, Duo light: the page committed, painted nothing, and stayed white.
        let page = WalmartBrowserPage()
        page.load(lime)
        page.committed()
        #expect(page.state == .loading)
        page.painted()
        #expect(page.state == .shown)
    }

    @Test func aFailedLoadSaysSoAndTryAgainStartsOver() {
        let page = WalmartBrowserPage()
        page.load(lime)
        page.failed(URLError(.notConnectedToInternet))
        #expect(page.state == .failed(.offline))
        page.load(lime)
        #expect(page.state == .loading)
    }

    @Test func aWebKitErrorSaysItDidntLoad() {
        let page = WalmartBrowserPage()
        page.load(lime)
        page.failed(NSError(domain: "WebKitErrorDomain", code: 102))
        #expect(page.state == .failed(.didntLoad))
    }

    @Test func aReplacedLoadIsntAFailure() {
        let page = WalmartBrowserPage()
        page.load(lime)
        page.failed(URLError(.cancelled))
        #expect(page.state == .loading)
    }

    @Test func aBlankPageSaysItDidntLoadWhenTimeIsUp() async throws {
        // The test ends the timer's wait itself, so a busy runner can't make it late.
        let sleeper = ManualSleeper()
        let page = WalmartBrowserPage()
        page.sleep = { try await sleeper.sleep($0) }
        page.load(lime)
        page.committed()
        try await sleeper.waitForSleepers(1)
        #expect(sleeper.requested == [.seconds(WalmartPageLoad.timeout)])
        #expect(page.state == .loading)

        sleeper.wakeAll()
        #expect(await eventually { page.state == .failed(.didntLoad) })
    }

    @Test func theStandInPageShowsAtOnce() {
        let page = WalmartBrowserPage()
        page.showFake(url: nil, name: nil)
        #expect(page.state == .shown)
    }
}

@MainActor
struct WalmartPageCrashTests {
    @Test func aCrashedPageSaysSoEvenAfterItShowed() {
        let page = WalmartBrowserPage()
        page.load(URL(string: "https://www.walmart.com/search?q=lime")!)
        page.painted()
        page.crashed()
        #expect(page.state == .failed(.didntLoad))
        page.load(URL(string: "https://www.walmart.com/search?q=lime")!)
        #expect(page.state == .loading)
    }
}
