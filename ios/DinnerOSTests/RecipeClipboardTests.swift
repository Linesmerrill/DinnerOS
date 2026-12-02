import Testing
import UIKit

@testable import DinnerOS

/// Add a Recipe's copied-link row (build 124) asks the clipboard whether it holds a link without
/// reading it. UIKit answers that on a background queue: an answer handler that took on the main
/// actor crashed the app whenever Add a Recipe opened with text on the clipboard.
@MainActor
@Suite(.serialized)
struct RecipeClipboardTests {
    @Test func plainTextOnTheClipboardIsNotALinkAndDoesntCrash() async {
        UIPasteboard.general.string = "2 cups flour, 1 tsp salt"

        #expect(await RecipeClipboard.hasLink() == false)
    }

    @Test func aCopiedLinkIsFound() async {
        UIPasteboard.general.string = "https://www.example.com/recipes/quick-soup"

        #expect(await RecipeClipboard.hasLink())
    }

    @Test func aCopiedURLIsFoundWithoutLookingAtText() async throws {
        UIPasteboard.general.url = try #require(URL(string: "https://www.example.com/recipes/stew"))

        #expect(await RecipeClipboard.hasLink())
    }

    @Test func anEmptyClipboardIsNotALink() async {
        UIPasteboard.general.items = []

        #expect(await RecipeClipboard.hasLink() == false)
    }
}
