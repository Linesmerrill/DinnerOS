import XCTest

// Signing in as a person with email, so Account shows a real-looking name and "Signed in with
// Email" instead of the developer account. Shared by the Face ID and Account screenshot tests.

/// A person of one test run's own who signs in with email (Hark's build 122 round 5, item 2),
/// registered on the local development API (POST /auth/dev/email-account, local Mongo only)
/// rather than the one shared App Review account, so ten simulators can each have their own.
struct EmailPerson {
    let name: String
    let email: String
    let password: String

    /// A realistic person ("jordan.m.avery@example.com", no run number) with a fresh password.
    static func register() async throws -> EmailPerson {
        let name = QAPeople.names.randomElement()!
        let person = EmailPerson(name: name, email: QAPeople.email(for: name), password: UUID().uuidString)
        var request = URLRequest(url: QAOwnHousehold.apiBase.appending(path: "auth/dev/email-account"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "email": person.email, "password": person.password, "displayName": person.name,
        ])
        let (_, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 204 else {
            throw NSError(
                domain: "EmailPerson", code: status,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Couldn’t register an email account (\(status)): the local API needs build 123 "
                        + "(development email accounts) with developer sign-in on"
                ])
        }
        return person
    }
}

extension XCTestCase {
    /// Launches the app signed in as `person` with email, the way a screenshot of Account should
    /// look: their name and "Signed in with Email", never the developer account (Hark's build 136
    /// review, item 5). Signs out first when an earlier test left the simulator signed in.
    @MainActor
    func launchSignedInWithEmail(_ person: EmailPerson) -> XCUIApplication {
        let app = XCUIApplication()
        applyOrientation()
        for (key, value) in ProcessInfo.processInfo.environment where key.hasPrefix("QA_APP_") {
            app.launchEnvironment[String(key.dropFirst("QA_APP_".count))] = value
        }
        app.launchEnvironment["QA_MARKERS"] = "1"
        app.launch()
        assertFullScreen(app)
        if !app.buttons["signIn.email.open"].waitForExistence(timeout: 10) {
            if app.buttons["Thanks"].waitForExistence(timeout: 3) { app.buttons["Thanks"].tap() }
            signOut(app)
        }
        signInWithEmail(app, person)
        // The Face ID offer, where the simulator has a face enrolled: not this test's question.
        let offer = app.alerts["Use Face ID to sign in next time?"]
        if offer.waitForExistence(timeout: 3) {
            offer.buttons["Not Now"].tap()
            if app.buttons["Thanks"].waitForExistence(timeout: 2) { app.buttons["Thanks"].tap() }
        }
        closeNewsBanner(app)
        return app
    }

    /// Signs in through "Sign in with Email" as a registered person, then past the welcome.
    @MainActor
    func signInWithEmail(_ app: XCUIApplication, _ person: EmailPerson) {
        let open = app.buttons["signIn.email.open"]
        guard open.waitForExistence(timeout: 15) else {
            XCTFail("No Sign in with Email: the local API needs build 123's development email accounts")
            return
        }
        open.tap()
        let field = app.textFields["signIn.email.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "No email field")
        field.tap()
        field.typeText(person.email)
        let secure = app.secureTextFields["signIn.email.password"]
        secure.tap()
        secure.typeText(person.password)
        app.buttons["signIn.email.submit"].tap()
        // The seeded household's first sign-in opens on the welcome, over the tabs.
        let start = app.buttons["Start Planning"].firstMatch
        let deadline = Date.now.addingTimeInterval(30)
        while Date.now < deadline {
            if start.exists {
                start.tap()
                break
            }
            if app.buttons.matching(NSPredicate(format: "label == 'Household'")).firstMatch.exists, !start.waitForExistence(timeout: 2) { break }
        }
        if app.buttons["Thanks"].waitForExistence(timeout: 3) { app.buttons["Thanks"].tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == 'Household'")).firstMatch.waitForExistence(timeout: 30), "The app didn’t open after email sign-in")
    }
}
