import ImageIO
import XCTest

/// Search the Web in Choose a Photo (build 124): Google Images in a sheet, a tap on a photo picks
/// it, and the recipe keeps its own uploaded copy. The app is pointed at the local API's stand-in
/// results page (`QA_IMAGE_SEARCH_URL` → GET /api/v1/dev/image-search), laid out like Google's:
/// each photo an image inside a link to "/imgres?imgurl=<full size>". Photo 2's thumbnail is a
/// `data:` image and its full-size link answers with a web page, for the fallback.
final class GoogleImagesPickerQATests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// The fake page's sizes (api/internal/qaimagesearch): a picked photo of this width came
    /// from the full-size link, of the thumbnail's from the thumbnail.
    private let fullWidth = 1200
    private let thumbnailWidth = 240

    @MainActor
    func testPickAPhotoFromTheWeb() throws {
        let name = "Tomato Basil Soup \(Int.random(in: 100...999))"
        let own = try ownHousehold("webphoto", recipe: name)
        let app = launchSignedIn(as: own, environment: imageSearchEnvironment)
        openChooser(app, recipe: name)

        // The line and the search box at the top, the search already the recipe's name.
        let hint = app.staticTexts["ImageSearchHint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5), "No “Tap a photo to use it”")
        XCTAssertEqual(hint.label, "Tap a photo to use it")
        let field = app.textFields["ImageSearchField"]
        XCTAssertTrue(field.exists, "No search box")
        XCTAssertEqual(field.value as? String, name)
        let web = app.webViews["ImageSearchResults"]
        XCTAssertTrue(
            web.staticTexts["Results for \(name)"].waitForExistence(timeout: 20), "The results didn’t load for \(name)")
        XCTAssertTrue(result(1, of: name, in: web).waitForExistence(timeout: 10), "No photos in the results")
        sleep(1)  // the thumbnails finish drawing
        // The heading and the first photo line up with the hint above, 16 pt in from the edge
        // like the rest of the app, not 8 (Hark's build 136 review, item 13).
        let heading = web.staticTexts["Results for \(name)"].firstMatch
        for (what, element) in [("heading", heading), ("first photo", result(1, of: name, in: web))] {
            XCTAssertEqual(
                element.frame.minX, hint.frame.minX, accuracy: 3,
                "The results \(what) is \(element.frame.minX - web.frame.minX) pt from the edge, the hint "
                    + "\(hint.frame.minX - web.frame.minX) pt")
        }
        snap(app, "Web Photos 01 Search results")

        // A new search reloads the page with it.
        let newSearch = "Roasted Tomato Soup"
        search(app, for: newSearch)
        XCTAssertTrue(
            web.staticTexts["Results for \(newSearch)"].waitForExistence(timeout: 20),
            "The page didn’t reload for the new search")
        XCTAssertFalse(web.staticTexts["Results for \(name)"].exists, "The old results stayed")

        // Tapping a photo closes the sheet and the form shows it.
        let photo = result(1, of: newSearch, in: web)
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.tap()
        XCTAssertTrue(
            waitGone(app.navigationBars["Choose a Photo"], timeout: 20), "Picking a photo didn’t close the sheet")
        waitForUpload(app)
        saveAndCheck(app, recipe: name, own: own, width: fullWidth)
        snap(app, "Web Photos 02 Recipe with the picked photo")
    }

    /// Photo 2 links to a page instead of a photo, so its `data:` thumbnail is used.
    @MainActor
    func testTheThumbnailWhenTheFullPhotoWontLoad() throws {
        let name = "Lentil Soup \(Int.random(in: 100...999))"
        let own = try ownHousehold("webthumb", recipe: name)
        let app = launchSignedIn(as: own, environment: imageSearchEnvironment)
        openChooser(app, recipe: name)
        let web = app.webViews["ImageSearchResults"]
        let photo = result(2, of: name, in: web)
        XCTAssertTrue(photo.waitForExistence(timeout: 20), "No photos in the results")
        photo.tap()
        XCTAssertTrue(
            waitGone(app.navigationBars["Choose a Photo"], timeout: 20), "Picking a photo didn’t close the sheet")
        XCTAssertFalse(app.staticTexts["Couldn’t get that photo. Try another one."].exists)
        waitForUpload(app)
        saveAndCheck(app, recipe: name, own: own, width: thumbnailWidth)
    }

    // MARK: Steps

    /// A result on the fake page: an image on iOS 27, a link holding it on iOS 26 (the iPads),
    /// which reads the image's alt text as its label.
    private func result(_ n: Int, of query: String, in web: XCUIElement) -> XCUIElement {
        let label = "\(query) photo \(n)"
        return web.descendants(matching: .any).matching(
            NSPredicate(
                format: "(label == %@ OR label BEGINSWITH %@) AND (elementType == %d OR elementType == %d)",
                label, label + " ", XCUIElement.ElementType.image.rawValue, XCUIElement.ElementType.link.rawValue)
        ).firstMatch
    }

    private var imageSearchEnvironment: [String: String] {
        ["QA_IMAGE_SEARCH_URL": QAOwnHousehold.apiBase.appending(path: "dev/image-search").absoluteString]
    }

    /// The recipe page › More › Edit Recipe › Choose Photo, which opens on Search the Web.
    @MainActor
    private func openChooser(_ app: XCUIApplication, recipe name: String) {
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name))
        if !rows.firstMatch.waitForExistence(timeout: 10) { reveal(rows.firstMatch, in: app) }
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5), "\(name) isn’t on the Menu")
        // The recipe shows twice on a new household's Menu (a card row near the top, which can sit
        // under the bar, and the list below): tap one well on screen, and the next if that
        // didn't open the page (large-dark, build 124).
        let cooking = app.buttons["Start Cooking"].firstMatch
        let screen = app.frame
        for row in rows.allElementsBoundByIndex where !cooking.exists {
            let frame = row.frame
            guard frame.minY > screen.minY + screen.height * 0.2, frame.maxY < screen.maxY - screen.height * 0.1 else {
                continue
            }
            row.tap()
            _ = cooking.waitForExistence(timeout: 8)
        }
        if !cooking.exists { rows.firstMatch.tap() }
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(cooking.waitForExistence(timeout: 10) && more.exists, "The recipe page didn’t open")
        more.tap()
        app.buttons["Edit Recipe"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Edit Recipe"].waitForExistence(timeout: 5), "Edit Recipe didn’t open")
        let choose = app.buttons["Choose Photo"].firstMatch
        reveal(choose, in: app)
        choose.tap()
        XCTAssertTrue(app.navigationBars["Choose a Photo"].waitForExistence(timeout: 5), "Choose Photo opened nothing")
        XCTAssertTrue(app.buttons["Search the Web"].exists, "No Search the Web")
        XCTAssertTrue(app.buttons["Photo Library"].exists, "No Photo Library")
    }

    @MainActor
    private func search(_ app: XCUIApplication, for text: String) {
        let field = app.textFields["ImageSearchField"]
        field.tap()
        let clear = app.buttons["Clear search"]
        if clear.waitForExistence(timeout: 2) { clear.tap() }
        field.typeText(text + "\n")
    }

    /// The photo is in the form and done sending.
    @MainActor
    private func waitForUpload(_ app: XCUIApplication) {
        let photo = app.descendants(matching: .any)["Recipe photo"].firstMatch
        if !photo.waitForExistence(timeout: 20) { reveal(photo, in: app, maxSwipes: 4) }
        XCTAssertTrue(photo.waitForExistence(timeout: 20), "The form doesn’t show the picked photo")
        XCTAssertFalse(app.staticTexts["Couldn’t add the photo. Check your connection and try again."].exists)
    }

    /// Saves, back on the recipe page, and checks the saved photo is the household's own upload
    /// (not the address it was found at) at the size that says where it came from.
    @MainActor
    private func saveAndCheck(_ app: XCUIApplication, recipe name: String, own: QAOwnHousehold, width: Int) {
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(waitGone(app.navigationBars["Edit Recipe"], timeout: 20), "Edit Recipe didn’t save")
        XCTAssertTrue(
            app.staticTexts[name].firstMatch.waitForExistence(timeout: 10), "The recipe page didn’t come back")
        let saved = savedPhoto(of: name, in: own)
        XCTAssertTrue(saved.url.contains("/api/v1/recipe-photos/"), "The recipe’s photo is \(saved.url), not an upload")
        XCTAssertFalse(saved.url.contains("image-search"), "The recipe links to where the photo was found")
        XCTAssertEqual(saved.width, width, "The saved photo is \(saved.width) wide")
        sleep(2)  // the page's photo fades in
    }

    /// The recipe's photo address on the API, and the width of the photo there.
    @MainActor
    private func savedPhoto(of name: String, in own: QAOwnHousehold) -> (url: String, width: Int) {
        let box = SavedPhotoBox()
        let done = expectation(description: "The saved photo")
        Task.detached {
            defer { done.fulfill() }
            do {
                let list = try await QAOwnHousehold.call(
                    "GET", "households/\(own.householdID)/recipes", token: own.token)
                let items = list["items"] as? [[String: Any]] ?? []
                let url = items.first { $0["name"] as? String == name }?["imageUrl"] as? String ?? ""
                var width = 0
                if let address = URL(string: url) {
                    let (data, _) = try await URLSession.shared.data(from: address)
                    if let source = CGImageSourceCreateWithData(data as CFData, nil),
                        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                    {
                        width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
                    }
                }
                box.value = (url, width)
            } catch {
                box.value = ("\(error)", 0)
            }
        }
        wait(for: [done], timeout: 30)
        return box.value
    }
}

private final class SavedPhotoBox: @unchecked Sendable {
    var value: (url: String, width: Int) = ("", 0)
}
