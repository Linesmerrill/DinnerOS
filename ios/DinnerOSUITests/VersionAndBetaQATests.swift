import XCTest

/// The Household tab's version line copies itself, and the Account page offers Join the Beta when
/// the API has a public TestFlight link (Merrill, Nov 30). The QA APIs set TESTFLIGHT_PUBLIC_URL,
/// so the row shows in every config.
///
/// The version's number changes with every build, so nothing here checks it, only its shape.
final class VersionAndBetaQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    private var mode: String { ProcessInfo.processInfo.environment["QA_MODE"] ?? "light" }

    @MainActor
    func testVersionCopiesAndJoinTheBetaShows() async throws {
        // Signed in as a person with email, so Account reads like a real account, not the
        // developer one (Hark's build 136 review, item 5).
        let person = try await EmailPerson.register()
        let app = launchSignedInWithEmail(person)
        let tab = app.buttons["Household"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "No Household tab")
        tab.tap()

        // 1. The version line, at the end of the tab, reads "Version 1.1.0, build 124" to
        // VoiceOver and copies when tapped.
        // On a short screen (the SE, the Duo's cover screen) the tab is two pages long and the
        // list doesn't build the version line until it scrolls near it (build 124 matrix: the
        // list ended at Account, under the tab bar), so a person scrolls to it and so does this.
        let version = app.buttons["household.version"].firstMatch
        XCTAssertTrue(app.buttons["Members"].firstMatch.waitForExistence(timeout: 10), "The Household tab didn’t load")
        reveal(version, in: app, maxSwipes: 12)
        XCTAssertTrue(version.waitForExistence(timeout: 5), "No version line at the end of the Household tab")
        XCTAssertTrue(version.isHittable, "The version line can’t be tapped")
        XCTAssertTrue(
            version.label.range(of: #"^Version \S+, build \S+$"#, options: .regularExpression) != nil,
            "The version line reads “\(version.label)” to VoiceOver")
        version.tap()
        let hud = app.descendants(matching: .any)["CopiedHUD"].firstMatch
        XCTAssertTrue(hud.waitForExistence(timeout: 3), "No Copied HUD after tapping the version")
        snap(app, "Household › Version copied (\(mode))")
        XCTAssertTrue(waitGone(hud, timeout: 10), "The Copied HUD didn’t go away")

        // 2. Join the Beta on the Account page, with its line under it.
        let account = app.staticTexts["Account"].firstMatch
        reveal(account, in: app, maxSwipes: 12)
        XCTAssertTrue(account.waitForExistence(timeout: 5), "No Account row on the Household tab")
        account.tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 10), "Account didn’t open")
        waitForPushToSettle(app)
        // Each row reads "Title, value".
        XCTAssertTrue(
            app.staticTexts["Signed in with, Email"].waitForExistence(timeout: 10),
            "Account doesn’t say they signed in with email")
        XCTAssertTrue(app.staticTexts["Email, \(person.email)"].exists, "Account doesn’t show their email")
        XCTAssertFalse(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Developer'")).firstMatch.exists,
            "Account shows the developer account")
        let beta = app.descendants(matching: .any)["household.joinBeta"].firstMatch
        XCTAssertTrue(beta.waitForExistence(timeout: 10), "No Join the Beta on Account (is TESTFLIGHT_PUBLIC_URL set?)")
        XCTAssertTrue(beta.label.contains("Join the Beta"), "Join the Beta reads “\(beta.label)”")
        XCTAssertTrue(
            beta.label.contains("Get new features first. Beta builds can have bugs."),
            "Join the Beta has no line under it: “\(beta.label)”")

        // Kept where the row rests whole: as Account opens, or brought up a third of the way
        // down. Where it only comes up at the page's end, "Face ID › Back from the background ›
        // end" already shows it (the same page held to its end), and a second copy would be the
        // same screen (scripts/qa-screenshots.py SHOWN_IN).
        if !wholeAndClear(beta, in: app) {
            bringUp(beta, in: app)
            XCTAssertTrue(wholeAndClear(beta, in: app), "Join the Beta isn’t whole and clear after scrolling to it")
            // At the end, Account's last line (Delete Account's footer) rests in view.
            let lastLine = app.staticTexts["Deletes your account and any household where you’re the only member."]
                .firstMatch
            if wholeAndClear(lastLine, in: app) {
                print("QA-SKIP: “Household › Account › Join the Beta” left out: Account’s end shot shows it")
                return
            }
        }
        snap(app, "Household › Account › Join the Beta (\(mode))")
    }

    /// On the screen, under the navigation bar, and clear of every bar and fade.
    @MainActor
    private func wholeAndClear(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        let screen = app.frame
        let nav = app.navigationBars.firstMatch
        let top = nav.exists && !nav.frame.isEmpty ? nav.frame.maxY : screen.minY
        guard !frame.isEmpty, frame.minY >= top, frame.maxY <= screen.maxY else { return false }
        return FadeQAChecks.cover(over: frame, in: FadeQAChecks.covers(app) ?? []) == nil
    }

    /// Drags the page until `element` sits a third of the way down the screen, as far as it goes.
    @MainActor
    private func bringUp(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 {
            guard element.exists else { return }
            let screen = app.frame
            let before = element.frame.minY
            let distance = before - (screen.minY + screen.height / 3)
            guard abs(distance) > 24 else { return }
            MenuQAChecks.dragList(app, by: max(min(distance, screen.height * 0.4), -screen.height * 0.4))
            sleep(1)
            // The page is at its end.
            if abs(element.frame.minY - before) < 2 { return }
        }
    }
}
