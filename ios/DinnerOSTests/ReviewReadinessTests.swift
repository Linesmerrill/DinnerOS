import Foundation
import StoreKit
import SwiftUI
import Testing
import UIKit

@testable import DinnerOS

/// Build 113 review fixes: Feedback & Bugs only outside the App Store. Also the credits of
/// Unsplash photos picked before build 124.
@MainActor
struct ReviewReadinessTests {
    // MARK: Feedback & Bugs

    @Test func theAppStoreHidesBetaFeedback() {
        let store = BuildChannel.from(environment: .production, receiptName: "receipt", debug: false)
        #expect(store == .appStore && !store.showsBetaFeedback(testedTheBeta: true))
    }

    @Test func testFlightAndXcodeShowBetaFeedback() {
        #expect(BuildChannel.from(environment: .sandbox, receiptName: "sandboxReceipt", debug: false) == .testFlight)
        #expect(BuildChannel.from(environment: .xcode, receiptName: nil, debug: false) == .development)
        #expect(BuildChannel.from(environment: .production, receiptName: "receipt", debug: true) == .development)
        #expect(BuildChannel.testFlight.showsBetaFeedback(testedTheBeta: true))
        #expect(BuildChannel.development.showsBetaFeedback(testedTheBeta: false))
    }

    /// App Review installs the same sandbox build TestFlight does, so a sandbox build shows the
    /// TestFlight steps only to a household with the beta comp, never to a new account.
    @Test func aSandboxBuildHidesBetaFeedbackFromANewAccount() throws {
        #expect(!BuildChannel.testFlight.showsBetaFeedback(testedTheBeta: false))
        let beta = PlusComp(reason: "beta", since: .now, thanksTitle: "", thanksText: "")
        let qa = PlusComp(reason: "qa", since: .now, thanksTitle: "", thanksText: "")
        #expect(beta.isBeta && !qa.isBeta)
    }

    /// "Plus is on the house. Thank you for testing." is tester copy: an App Store build, or a
    /// build whose channel isn't known yet, says only "You have DinnerOS Plus." (build 122).
    @Test func theTesterThanksNeverShowsInAnAppStoreBuild() throws {
        let beta = PlusComp(reason: "beta", since: .now, thanksTitle: "", thanksText: "")
        let qa = PlusComp(reason: "qa", since: .now, thanksTitle: "", thanksText: "")
        for comp in [beta, qa] {
            #expect(!BuildChannel.showsTesterThanks(.appStore, comp: comp))
            #expect(!BuildChannel.showsTesterThanks(nil, comp: comp))
        }
        #expect(BuildChannel.showsTesterThanks(.testFlight, comp: beta))
        #expect(!BuildChannel.showsTesterThanks(.testFlight, comp: qa))
        #expect(BuildChannel.showsTesterThanks(.development, comp: qa))
        #expect(!BuildChannel.showsTesterThanks(.development, comp: nil))

        let status = try JSONCoding.makeDecoder().decode(
            PlusStatus.self,
            from: Data(
                #"{"enabled":true,"active":true,"trial":false,"willRenew":false,"billingIssue":false,"comp":{"reason":"beta","since":"2026-11-13T23:00:00Z","thanksTitle":"t","thanksText":"t"}}"#
                    .utf8))
        // Debug builds (these tests) say it only on the development channel.
        for channel in [BuildChannel.appStore, .testFlight, nil] {
            #expect(PlusText.status(status, channel: channel) == "You have DinnerOS Plus.")
        }
        #expect(PlusText.status(status, channel: .development) == "Plus is on the house. Thank you for testing.")
    }

    /// "Plus is on the house." never reaches a Release build (TestFlight or the App Store),
    /// whatever channel StoreKit reports, and in a Debug build only on the development channel
    /// (build 122, review 2). The QA screenshots run as `.appStore`, so they never show it.
    @Test func compWordingIsDebugAndDevelopmentOnly() {
        for channel in [BuildChannel.appStore, .testFlight, .development, nil] {
            #expect(!BuildChannel.compWording(channel, debugBuild: false))
        }
        #expect(BuildChannel.compWording(.development, debugBuild: true))
        for channel in [BuildChannel.appStore, .testFlight, nil] {
            #expect(!BuildChannel.compWording(channel, debugBuild: true))
            #expect(!BuildChannel.showsCompWording(channel))
        }
    }

    @Test func withoutStoreKitTheReceiptDecidesAndUnknownMeansTheAppStore() {
        #expect(BuildChannel.from(environment: nil, receiptName: "sandboxReceipt", debug: false) == .testFlight)
        #expect(BuildChannel.from(environment: nil, receiptName: "receipt", debug: false) == .appStore)
        #expect(BuildChannel.from(environment: nil, receiptName: nil, debug: false) == .appStore)
    }

    // MARK: Unsplash credits (decision 705)

    /// Recipes whose Unsplash photo was picked before build 124 still credit its photographer.
    @Test func aCreditLinksThePhotographerAndUnsplash() throws {
        let json = #"""
            {"name":"Ana Lima","profileUrl":"https://unsplash.com/@ana?utm_medium=referral&utm_source=dinneros",
             "sourceName":"Unsplash","sourceUrl":"https://unsplash.com/?utm_medium=referral&utm_source=dinneros"}
            """#
        let credit = try JSONCoding.makeDecoder().decode(PhotoCredit.self, from: Data(json.utf8))
        #expect(credit.text == "Photo by Ana Lima on Unsplash")
        #expect(String(credit.attributed.characters) == "Photo by Ana Lima on Unsplash")
        let links = credit.attributed.runs.compactMap(\.link)
        #expect(
            links.map(\.absoluteString) == [
                "https://unsplash.com/@ana?utm_medium=referral&utm_source=dinneros",
                "https://unsplash.com/?utm_medium=referral&utm_source=dinneros",
            ])
    }

    /// An earlier photo's credit shows in the form until the photo is removed or replaced: a new
    /// photo, from the web included, is the household's own upload and has none.
    @Test func aNewPhotoDropsAnEarlierCredit() async throws {
        let model = RecipePhotoModel()
        var url: String? = "https://images.unsplash.com/photo-1"
        let binding = Binding(get: { url }, set: { url = $0 })
        let credit = PhotoCredit(name: "Ana", profileURL: nil, sourceName: "Unsplash", sourceURL: nil)
        let own = "https://api.test/api/v1/recipe-photos/0123456789abcdef0123456789abcdef"
        let source = RecipePhotoSource(upload: { _ in own })
        model.credit = credit
        await model.send(UIImage(systemName: "star")!.withTintColor(.red), to: binding, source: source)
        #expect(url == own && model.credit == nil)

        url = "https://images.unsplash.com/photo-1"
        model.credit = credit
        model.remove(binding)
        #expect(url == nil && model.credit == nil)
    }

    /// A failed upload leaves the earlier photo and its credit as they were.
    @Test func aFailedUploadKeepsTheEarlierPhoto() async throws {
        let model = RecipePhotoModel()
        var url: String? = "https://images.unsplash.com/photo-1"
        let binding = Binding(get: { url }, set: { url = $0 })
        let credit = PhotoCredit(name: "Ana", profileURL: nil, sourceName: "Unsplash", sourceURL: nil)
        model.credit = credit
        let source = RecipePhotoSource(upload: { _ in throw URLError(.notConnectedToInternet) })
        await model.send(UIImage(systemName: "star")!.withTintColor(.red), to: binding, source: source)
        #expect(url == "https://images.unsplash.com/photo-1" && model.credit == credit)
        #expect(model.errorMessage == "Couldn’t add the photo. Check your connection and try again.")
    }

    @Test func aRecipeDecodesItsPhotoCredit() throws {
        var json = String(decoding: RecipeFixtures.detail(), as: UTF8.self)
        json = json.replacingOccurrences(
            of: #""isAddon": false"#,
            with:
                #""imageCredit":{"name":"Ana","profileUrl":"https://unsplash.com/@ana","sourceName":"Unsplash","sourceUrl":"https://unsplash.com/"},"isAddon": false"#
        )
        let recipe = try JSONCoding.makeDecoder().decode(Recipe.self, from: Data(json.utf8))
        #expect(recipe.imageCredit?.text == "Photo by Ana on Unsplash")
    }
}
