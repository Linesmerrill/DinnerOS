import Foundation
import Testing
import UIKit

@testable import DinnerOS

/// Search the Web (build 124): the Google Images address, and what a tapped result downloads.
struct WebImageSearchTests {
    // MARK: The search page's address

    @Test func googleImagesSearchesTheQueryWithSafeSearch() throws {
        let url = try #require(WebImageSearch.pageURL(for: "  Chicken Tikka Masala ", base: nil))
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.scheme == "https" && parts.host == "www.google.com" && parts.path == "/search")
        let items = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items == ["tbm": "isch", "safe": "active", "q": "Chicken Tikka Masala"])
    }

    @Test func symbolsInTheQueryAreEncoded() {
        let url = WebImageSearch.pageURL(for: "Mac & Cheese + Peas #1", base: nil)?.absoluteString ?? ""
        #expect(url.hasSuffix("q=Mac%20%26%20Cheese%20%2B%20Peas%20%231"))
    }

    @Test func theTestsCanPointItAtAFakePage() {
        let url = WebImageSearch.pageURL(for: "Tomato Soup", base: "http://localhost:8082/api/v1/dev/image-search")
        #expect(url?.absoluteString == "http://localhost:8082/api/v1/dev/image-search?q=Tomato%20Soup")
        // A q already on the address is replaced, the rest kept.
        let again = WebImageSearch.pageURL(for: "Soup", base: "http://localhost:8082/x?q=old&hl=en")
        #expect(again?.absoluteString == "http://localhost:8082/x?hl=en&q=Soup")
    }

    @Test func aBadOverrideFallsBackToGoogle() {
        for base in ["", "not a url", "file:///etc/hosts", "javascript:alert(1)"] {
            #expect(WebImageSearch.pageURL(for: "Soup", base: base)?.host == "www.google.com", "\(base)")
        }
    }

    @Test func theAppSearchesGoogleUnlessATestSaysOtherwise() {
        // Unit tests don't set QA_IMAGE_SEARCH_URL.
        #expect(WebImageSearch.override == nil)
        #expect(WebImageSearch.pageURL(for: "Soup")?.host == "www.google.com")
    }

    // MARK: What a tap picks

    private let page = URL(string: "https://www.google.com/search?tbm=isch&q=soup")!

    @Test func theFullSizePhotoComesFromTheResultsImgurl() throws {
        let tap = WebImageTap(
            href:
                "/imgres?imgurl=https%3A%2F%2Fcdn.example.com%2Fsoup%2Fbig.jpg%3Fw%3D2000&imgrefurl=https%3A%2F%2Fexample.com%2Fsoup",
            src: "https://encrypted-tbn0.gstatic.com/images?q=tbn:ANd9Gc")
        let choice = try #require(WebImageSearch.choice(for: tap, pageURL: page))
        #expect(choice.full?.absoluteString == "https://cdn.example.com/soup/big.jpg?w=2000")
        #expect(choice.thumbnail?.absoluteString == "https://encrypted-tbn0.gstatic.com/images?q=tbn:ANd9Gc")
    }

    @Test func aTwiceEncodedImgurlIsDecoded() {
        let href = "https://www.google.com/imgres?imgurl=https%253A%252F%252Fcdn.example.com%252Fa.png"
        #expect(
            WebImageSearch.fullSizeURL(fromLink: href, relativeTo: nil)?.absoluteString
                == "https://cdn.example.com/a.png")
    }

    @Test func aLinkWithoutAnImgurlFallsBackToTheThumbnail() throws {
        let data = "data:image/jpeg;base64,/9j/4AAQSkZJRgABAQAAAQABAAD"
        let choice = try #require(
            WebImageSearch.choice(
                for: WebImageTap(href: "https://www.google.com/search?q=soup#x", src: data), pageURL: page))
        #expect(choice.full == nil)
        #expect(choice.thumbnail?.absoluteString == data)
    }

    @Test func onlyWebAddressesAreFullSize() {
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "data:image/png;base64,AAAA", "", "nope"] {
            let href = "/imgres?imgurl=" + (bad.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
            #expect(WebImageSearch.fullSizeURL(fromLink: href, relativeTo: page) == nil, "\(bad)")
        }
    }

    @Test func aPlaceholderGIFIsSkippedForTheRealAddress() throws {
        let tap = WebImageTap(
            src: "data:image/gif;base64,R0lGODlhAQABAIAAAP///////yH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==",
            dataSrc: "/thumbs/soup.jpg")
        let choice = try #require(WebImageSearch.choice(for: tap, pageURL: page))
        #expect(choice.thumbnail?.absoluteString == "https://www.google.com/thumbs/soup.jpg")
    }

    @Test func aTapWithNothingToDownloadPicksNothing() {
        #expect(WebImageSearch.choice(for: WebImageTap(), pageURL: page) == nil)
        #expect(WebImageSearch.choice(for: WebImageTap(href: "/search?q=x", src: "about:blank"), pageURL: page) == nil)
        #expect(WebImageSearch.choice(for: WebImageTap(src: "data:text/html,hi"), pageURL: page) == nil)
    }

    // MARK: Downloading it

    nonisolated private static let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 6)).jpegData(
        withCompressionQuality: 0.8
    ) {
        context in
        UIColor.orange.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
    }
    nonisolated private static let full = URL(string: "https://cdn.example.com/big.jpg")!
    nonisolated private static let thumb = URL(string: "https://thumbs.example.com/small.jpg")!

    nonisolated private static func response(_ url: URL, _ status: Int, _ type: String) -> URLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type])!
    }

    @Test func theFullSizePhotoIsUsedWhenItLoads() async {
        let data = await WebImageLoader.imageData(for: WebImageChoice(full: Self.full, thumbnail: Self.thumb)) { url in
            #expect(url == Self.full)
            return (Self.jpeg, Self.response(url, 200, "image/jpeg"))
        }
        #expect(data == Self.jpeg)
    }

    @Test func theThumbnailIsUsedWhenTheFullSizeFailsOrIsntAPhoto() async {
        for full in [(404, Self.jpeg), (200, Data("<html>blocked</html>".utf8))] {
            let data = await WebImageLoader.imageData(for: WebImageChoice(full: Self.full, thumbnail: Self.thumb)) {
                url in
                url == Self.full
                    ? (full.1, Self.response(url, full.0, "text/html"))
                    : (Self.jpeg, Self.response(url, 200, "image/jpeg"))
            }
            #expect(data == Self.jpeg, "full answered \(full.0)")
        }
        let offline = await WebImageLoader.imageData(for: WebImageChoice(full: Self.full, thumbnail: Self.thumb)) {
            url in
            if url == Self.full { throw URLError(.timedOut) }
            return (Self.jpeg, Self.response(url, 200, "image/jpeg"))
        }
        #expect(offline == Self.jpeg)
    }

    @Test func aDataThumbnailIsDecodedWithoutDownloading() async throws {
        let thumbnail = try #require(URL(string: "data:image/jpeg;base64," + Self.jpeg.base64EncodedString()))
        let data = await WebImageLoader.imageData(for: WebImageChoice(full: Self.full, thumbnail: thumbnail)) { url in
            #expect(url == Self.full, "fetched \(url)")
            throw URLError(.notConnectedToInternet)
        }
        #expect(data == Self.jpeg)
    }

    @Test func nothingWhenNeitherIsAPhoto() async {
        let data = await WebImageLoader.imageData(for: WebImageChoice(full: Self.full, thumbnail: Self.thumb)) { url in
            (Data("not a photo".utf8), Self.response(url, 200, "image/jpeg"))
        }
        #expect(data == nil)
    }

    @Test func dataAddressesDecode() {
        #expect(WebImageLoader.decodeDataURL("data:image/png;base64,aGk=") == Data("hi".utf8))
        #expect(WebImageLoader.decodeDataURL("data:text/plain,a%20b") == Data("a b".utf8))
        #expect(WebImageLoader.decodeDataURL("https://example.com/a.png") == nil)
        #expect(WebImageLoader.decodeDataURL("data:image/png;base64") == nil)
    }
}

/// Strict SafeSearch in Search the Web (Merrill, build 124): every Google search carries
/// `safe=active`, whatever the page asks for, and SafeSearch's settings pages never open.
struct WebImageSafeSearchTests {
    private func decision(_ raw: String) -> WebImageSearch.SafeSearchDecision {
        WebImageSearch.safeSearch(for: URL(string: raw)!)
    }

    private func items(_ url: URL) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            out[item.name, default: []].append(item.value ?? "")
        }
        return out
    }

    @Test func aSearchWithSafeSearchOnIsLeftAlone() {
        #expect(decision("https://www.google.com/search?tbm=isch&q=soup&safe=active") == .allow)
    }

    @Test func aSearchWithoutSafeSearchGetsIt() throws {
        guard case .load(let url) = decision("https://www.google.com/search?tbm=isch&q=soup") else {
            Issue.record("not rewritten")
            return
        }
        #expect(items(url) == ["tbm": ["isch"], "q": ["soup"], "safe": ["active"]])
        #expect(url.host == "www.google.com" && url.path == "/search")
    }

    @Test func anyOtherSafeSearchValueIsReplaced() {
        for value in ["off", "images", "moderate", "", "ACTIVE"] {
            guard case .load(let url) = decision("https://www.google.com/search?q=soup&safe=\(value)&tbm=isch") else {
                Issue.record("safe=\(value) not rewritten")
                continue
            }
            #expect(items(url)["safe"] == ["active"], "safe=\(value)")
            #expect(items(url)["q"] == ["soup"] && items(url)["tbm"] == ["isch"])
        }
        // Two values, one of them active, is still one too many.
        guard case .load(let url) = decision("https://www.google.com/search?q=soup&safe=active&safe=off") else {
            Issue.record("two values not rewritten")
            return
        }
        #expect(items(url)["safe"] == ["active"])
    }

    @Test func everyGoogleCountryIsHeldToIt() {
        for host in ["google.com", "images.google.com", "www.google.co.uk", "www.google.com.au", "www.google.de"] {
            #expect(decision("https://\(host)/search?q=soup") != .allow, "\(host)")
        }
    }

    @Test func otherSitesAreLeftAlone() {
        for raw in [
            "https://google.evil.com/search?q=soup&safe=off",
            "https://notgoogle.com/search?q=soup",
            "https://cdn.example.com/soup.jpg?safe=off",
            "http://localhost:8082/api/v1/dev/image-search?q=Soup",
        ] {
            #expect(decision(raw) == .allow, "\(raw)")
        }
    }

    @Test func googlePagesThatArentSearchesAreAllowed() {
        #expect(decision("https://www.google.com/imgres?imgurl=https%3A%2F%2Fcdn.example.com%2Fa.jpg") == .allow)
        #expect(decision("https://consent.google.com/ml?continue=x") == .allow)
    }

    @Test func safeSearchSettingsAreBlocked() {
        for raw in [
            "https://www.google.com/safesearch",
            "https://www.google.com/safesearch?prev=https://www.google.com/search",
            "https://www.google.com/preferences?hl=en",
            "https://www.google.com/setprefs?safeui=off&sig=x",
            "https://www.google.co.uk/settings/search",
        ] {
            #expect(decision(raw) == .block, "\(raw)")
        }
    }

    @Test func thePickerAlwaysStartsWithSafeSearchOn() {
        // Even an override that points at Google and says otherwise.
        let url = WebImageSearch.pageURL(for: "Soup", base: "https://www.google.com/search?tbm=isch&safe=off")
        #expect(url.map(items)?["safe"] == ["active"])
        #expect(WebImageSearch.pageURL(for: "Soup", base: nil).map(items)?["safe"] == ["active"])
    }
}
