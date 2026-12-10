import XCTest

/// Household > Appearance (issue 3): Light and Dark apply at once, everywhere, stay after a
/// relaunch, and Match device hands back to the simulator's own appearance, which the matrix's
/// light and dark configs set.
final class AppearanceQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testLightAndDarkApplyAndStayAfterARelaunch() {
        var app = launchSignedIn()
        openHouseholdAppearance(app)
        let device = appearanceApplied(in: app)

        pickAppearance("Light", in: app)
        XCTAssertEqual(appearanceApplied(in: app), "Appearance: Light", "Light didn’t apply")
        XCTAssertGreaterThan(screenBrightness(), 0.5, "Light is on, but the screen is still dark")
        snap(app, "Household › Appearance set to Light")

        // Kept after a relaunch.
        app.terminate()
        app = launchSignedIn(environment: ["QA_APPEARANCE": "keep"])
        XCTAssertGreaterThan(screenBrightness(), 0.5, "Light didn’t last through a relaunch (Menu)")
        openHouseholdAppearance(app)
        XCTAssertEqual(appearanceApplied(in: app), "Appearance: Light", "Light didn’t last through a relaunch")
        XCTAssertEqual(appearancePickerValue(in: app), "Light")

        pickAppearance("Dark", in: app)
        XCTAssertEqual(appearanceApplied(in: app), "Appearance: Dark", "Dark didn’t apply")
        XCTAssertLessThan(screenBrightness(), 0.5, "Dark is on, but the screen is still light")
        // The open menu follows too: the Appearance choices over the list.
        reveal(appearancePicker(in: app), in: app)
        appearancePicker(in: app).tap()
        XCTAssertTrue(app.buttons["Match device"].firstMatch.waitForExistence(timeout: 5), "No Match device choice")
        snap(app, "Household › Appearance choices in Dark")

        // Back to Match device, so the next test runs in the simulator's own appearance.
        app.buttons["Match device"].firstMatch.tap()
        sleep(1)
        XCTAssertEqual(appearancePickerValue(in: app), "Match device")
        XCTAssertEqual(appearanceApplied(in: app), device, "Match device didn’t go back to the simulator’s appearance")
    }
}

extension XCTestCase {
    // MARK: - Household's Appearance row, for this test and the Recipe card's

    @MainActor
    func openHouseholdAppearance(_ app: XCUIApplication) {
        let phoneTab = app.tabBars.buttons["Household"].firstMatch
        let tab =
            phoneTab.exists ? phoneTab : app.buttons.matching(NSPredicate(format: "label == 'Household'")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "No Household tab")
        for _ in 0..<3 where !app.navigationBars["Household"].exists {
            tab.tap()
            _ = app.navigationBars["Household"].waitForExistence(timeout: 3)
        }
        let row = appearancePicker(in: app)
        // On an SE the row is below the first screen, and a list doesn't make it until it's
        // near (build 145's QA).
        if !row.waitForExistence(timeout: 5) { reveal(row, in: app, maxSwipes: 10) }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "No Appearance row on the Household tab")
        reveal(row, in: app, maxSwipes: 10)
    }

    @MainActor
    func appearancePicker(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["appearance.picker"].firstMatch
    }

    @MainActor
    func appearancePickerValue(in app: XCUIApplication) -> String {
        let row = appearancePicker(in: app)
        let shown = (row.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? row.label
        // The row reads "Appearance, Light": the choice is what follows the title.
        return shown.components(separatedBy: ", ").last ?? shown
    }

    /// What the screen shows, from the marker beside the Appearance row.
    @MainActor
    func appearanceApplied(in app: XCUIApplication) -> String {
        let marker = app.descendants(matching: .any)["appearance.applied"].firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 5), "No appearance marker")
        return marker.label
    }

    @MainActor
    func pickAppearance(_ title: String, in app: XCUIApplication) {
        let row = appearancePicker(in: app)
        reveal(row, in: app)
        row.tap()
        let option = app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5), "Appearance has no \(title)")
        option.tap()
        sleep(1)
    }

    /// The screen's average brightness, 0 (black) to 1 (white), from a small copy of a
    /// screenshot: light mode reads well over a half, dark well under.
    @MainActor
    func screenBrightness() -> Double {
        let image = XCUIScreen.main.screenshot().image
        guard let cgImage = image.cgImage else { return 0.5 }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return 0.5 }
        var total = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            total +=
                0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1]) + 0.0722 * Double(pixels[index + 2])
        }
        return total / Double(side * side) / 255
    }
}
