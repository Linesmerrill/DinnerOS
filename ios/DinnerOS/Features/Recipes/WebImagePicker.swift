import SwiftUI
import UIKit
import WebKit

/// Search the Web in Choose a Photo (build 124): Google Images in a web view, searching the
/// recipe's name. Tapping a photo downloads it (full size when the result links to it, else the
/// thumbnail) and hands it on like a photo from the library, so it's uploaded and kept with the
/// recipe, never linked from where it was found.
struct WebImageSearchView: View {
    let initialQuery: String
    let onPicked: (UIImage) -> Void
    var fetch: WebImageLoader.Fetch = WebImageLoader.urlSession

    @State private var query: String
    /// The search the page shows. Changes only on submit, which reloads the page.
    @State private var searched: String
    @State private var isFetching = false
    @State private var errorMessage: String?
    @State private var loadFailed = false
    /// Bumped by Try Again so the same search loads again.
    @State private var reloads = 0
    @FocusState private var searchFocused: Bool

    init(initialQuery: String, onPicked: @escaping (UIImage) -> Void) {
        self.initialQuery = initialQuery
        self.onPicked = onPicked
        let start = initialQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        _query = State(initialValue: start)
        _searched = State(initialValue: start)
    }

    var body: some View {
        VStack(spacing: DS.Space.s) {
            Text("Tap a photo to use it")
                .font(.subheadline)
                .foregroundStyle(DS.Colors.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .accessibilityIdentifier("ImageSearchHint")
            searchField
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .accessibilityIdentifier("ImageSearchError")
            }
            results
        }
        .task { if searched.isEmpty { searchFocused = true } }
    }

    private var searchField: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(DS.Colors.secondaryText)
                .accessibilityHidden(true)
            TextField("Search for a photo", text: $query)
                .submitLabel(.search)
                .focused($searchFocused)
                .autocorrectionDisabled()
                .onSubmit(search)
                .accessibilityIdentifier("ImageSearchField")
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, DS.Space.m)
        .frame(minHeight: DS.Size.tapTarget)
        .background(DS.Colors.subtleFill, in: .rect(cornerRadius: DS.Radius.medium))
        .padding(.horizontal)
    }

    @ViewBuilder private var results: some View {
        if searched.isEmpty {
            message("Type what’s in the dish, like brownies or chicken tacos.", systemImage: "magnifyingglass")
        } else if loadFailed {
            VStack(spacing: DS.Space.m) {
                message(
                    "Couldn’t load photos. Check your connection and try again.", systemImage: "wifi.exclamationmark")
                Button("Try Again") {
                    loadFailed = false
                    reloads += 1
                }
                .buttonStyle(.dsSecondary(.small))
                Spacer()
            }
        } else if let url = WebImageSearch.pageURL(for: searched) {
            ImageSearchWebView(
                url: url, reload: reloads,
                onTap: { tap, pageURL in pick(tap, pageURL: pageURL) },
                onFailed: { loadFailed = true }
            )
            .ignoresSafeArea(edges: .bottom)
            .overlay {
                if isFetching {
                    ProgressView()
                        .padding(DS.Space.m)
                        .background(.regularMaterial, in: .circle)
                        .accessibilityLabel("Getting the photo")
                }
            }
            .allowsHitTesting(!isFetching)
        }
    }

    private func message(_ text: LocalizedStringKey, systemImage: String) -> some View {
        VStack(spacing: DS.Space.m) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(DS.Colors.secondaryText)
                .accessibilityHidden(true)
            Text(text)
                .multilineTextAlignment(.center)
                .foregroundStyle(DS.Colors.secondaryText)
        }
        .padding(DS.Space.xxxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        errorMessage = nil
        loadFailed = false
        if text == searched { reloads += 1 } else { searched = text }
    }

    private func pick(_ tap: WebImageTap, pageURL: URL?) {
        guard !isFetching, let choice = WebImageSearch.choice(for: tap, pageURL: pageURL) else { return }
        isFetching = true
        errorMessage = nil
        Task {
            let data = await WebImageLoader.imageData(for: choice, fetch: fetch)
            isFetching = false
            if let data, let image = UIImage(data: data) {
                onPicked(image)
            } else {
                errorMessage = String(localized: "Couldn’t get that photo. Try another one.")
            }
        }
    }
}

/// Where Search the Web looks, and how a tapped result becomes a photo to download.
nonisolated enum WebImageSearch {
    /// Google Images with SafeSearch on. `q` is added for each search.
    static var googleImages: URLComponents {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.google.com"
        components.path = "/search"
        components.queryItems = [URLQueryItem(name: "tbm", value: "isch"), URLQueryItem(name: "safe", value: "active")]
        return components
    }

    /// The page the UI tests search instead (`QA_IMAGE_SEARCH_URL`, debug builds only): a fake
    /// results page on the local API, so a pick never leaves this Mac.
    static let override: String? = {
        #if DEBUG
            let value = ProcessInfo.processInfo.environment["QA_IMAGE_SEARCH_URL"] ?? ""
            return value.isEmpty ? nil : value
        #else
            return nil
        #endif
    }()

    /// The results page for `query`: `base` (Google Images unless overridden) with its `q` set.
    /// Nil only if the address can't be made, which a query alone can't cause.
    static func pageURL(for query: String, base: String? = override) -> URL? {
        var components = base.flatMap(URLComponents.init(string:)) ?? googleImages
        if components.scheme != "https" && components.scheme != "http" { components = googleImages }
        var items = (components.queryItems ?? []).filter { $0.name != "q" }
        items.append(URLQueryItem(name: "q", value: query.trimmingCharacters(in: .whitespacesAndNewlines)))
        components.queryItems = items
        // "+" means a space in a query, so a literal one has to be encoded.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { return nil }
        // Google is always searched with SafeSearch on, whatever the address said.
        if case .load(let safe) = safeSearch(for: url) { return safe }
        return url
    }

    // MARK: SafeSearch (build 124)

    /// What the picker does with an address it's about to open.
    enum SafeSearchDecision: Equatable {
        /// Not a Google search, or one with SafeSearch on already.
        case allow
        /// A Google search with SafeSearch off or missing: open this instead, with `safe=active`.
        case load(URL)
        /// A page that changes SafeSearch: never opened.
        case block
    }

    /// Google's pages that turn SafeSearch off or change it.
    private static let settingsPaths = ["/safesearch", "/preferences", "/setprefs", "/settings"]

    /// Strict SafeSearch on every Google Images search (Merrill, build 124): a Google search
    /// without `safe=active`, or with any other value, gets `safe=active`, and SafeSearch's own
    /// settings pages are blocked, so nobody can turn it off from inside the picker.
    static func safeSearch(for url: URL) -> SafeSearchDecision {
        guard let host = url.host?.lowercased(), isGoogle(host),
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return .allow }
        let path = components.path.lowercased()
        if settingsPaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return .block }
        let items = components.queryItems ?? []
        let safe = items.filter { $0.name.lowercased() == "safe" }
        let isSearch = path == "/search" || items.contains { $0.name == "q" || $0.name == "tbm" }
        guard !safe.isEmpty || isSearch else { return .allow }
        if safe.count == 1, safe[0].name == "safe", safe[0].value == "active" { return .allow }
        components.queryItems =
            items.filter { $0.name.lowercased() != "safe" } + [URLQueryItem(name: "safe", value: "active")]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let rewritten = components.url else { return .block }
        return .load(rewritten)
    }

    /// google.com, www.google.com, images.google.co.uk and the like.
    static func isGoogle(_ host: String) -> Bool {
        let labels = host.split(separator: ".").map(String.init)
        guard let index = labels.lastIndex(of: "google") else { return false }
        let suffix = labels[(index + 1)...]
        // A country ending ("co.uk", "com.au") or a plain one ("com", "de"): google.evil.com isn't Google.
        return (1...2).contains(suffix.count) && suffix.allSatisfy { (2...3).contains($0.count) }
            && (suffix.count == 1 || ["co", "com"].contains(suffix.first ?? ""))
    }

    /// What to download for a tapped result: the full-size photo the result links to (its
    /// `imgurl`), and the thumbnail that was tapped (an address or a `data:` image) to fall back
    /// on. Nil when the tap gave neither.
    static func choice(for tap: WebImageTap, pageURL: URL?) -> WebImageChoice? {
        let full = fullSizeURL(fromLink: tap.href, relativeTo: pageURL)
        let thumbnail = [tap.src, tap.dataSrc].lazy.compactMap { thumbnailURL($0, relativeTo: pageURL) }.first
        guard full != nil || thumbnail != nil else { return nil }
        return WebImageChoice(full: full, thumbnail: thumbnail)
    }

    /// The `imgurl` of a result link ("/imgres?imgurl=https%3A%2F%2F…&imgrefurl=…"): an http or
    /// https address, decoded however many times the page encoded it.
    static func fullSizeURL(fromLink href: String, relativeTo pageURL: URL?) -> URL? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let link = URL(string: trimmed, relativeTo: pageURL)?.absoluteURL,
            let items = URLComponents(url: link, resolvingAgainstBaseURL: true)?.queryItems,
            var value = items.first(where: { $0.name == "imgurl" })?.value
        else { return nil }
        for _ in 0..<2 where !value.contains("://") {
            guard let decoded = value.removingPercentEncoding, decoded != value else { break }
            value = decoded
        }
        return webURL(value)
    }

    /// A tapped image's own address: a `data:image/…` (not a blank placeholder GIF), or an http
    /// or https address.
    static func thumbnailURL(_ raw: String, relativeTo pageURL: URL?) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("data:") {
            // Lazy-loading pages fill every image with a tiny GIF until it scrolls into view.
            let isPlaceholder = trimmed.lowercased().hasPrefix("data:image/gif") && trimmed.count < 200
            guard trimmed.lowercased().hasPrefix("data:image/"), !isPlaceholder else { return nil }
            return URL(string: trimmed)
        }
        guard let url = URL(string: trimmed, relativeTo: pageURL)?.absoluteURL else { return nil }
        return webURL(url.absoluteString)
    }

    private static func webURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
            url.host?.isEmpty == false
        else { return nil }
        return url
    }
}

/// What the page reported about a tapped image: its result link, and its own address.
nonisolated struct WebImageTap: Equatable, Sendable {
    var href = ""
    var src = ""
    /// A lazy-loading page's real address for the image (`data-src`, `data-iurl`).
    var dataSrc = ""
}

/// A tapped result: the full-size photo, and the thumbnail to use when that won't load.
nonisolated struct WebImageChoice: Equatable, Sendable {
    let full: URL?
    let thumbnail: URL?
}

/// Downloads a picked web photo.
nonisolated enum WebImageLoader {
    typealias Fetch = @Sendable (URL) async throws -> (Data, URLResponse)

    static let urlSession: Fetch = { url in
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        return try await URLSession.shared.data(for: request)
    }

    /// The full-size photo, or the thumbnail when that doesn't download or isn't an image. Nil
    /// when neither is.
    static func imageData(for choice: WebImageChoice, fetch: Fetch) async -> Data? {
        for url in [choice.full, choice.thumbnail].compactMap(\.self) {
            if let data = await imageData(at: url, fetch: fetch) { return data }
        }
        return nil
    }

    /// The image at `url`, a `data:` image or a web address, or nil when it isn't one.
    static func imageData(at url: URL, fetch: Fetch) async -> Data? {
        let data: Data
        if url.scheme?.lowercased() == "data" {
            guard let decoded = decodeDataURL(url.absoluteString) else { return nil }
            data = decoded
        } else {
            guard let (body, response) = try? await fetch(url) else { return nil }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            data = body
        }
        return isImage(data) ? data : nil
    }

    /// The bytes of a `data:` address, base64 or percent-encoded.
    static func decodeDataURL(_ raw: String) -> Data? {
        guard raw.lowercased().hasPrefix("data:"), let comma = raw.firstIndex(of: ",") else { return nil }
        let header = raw[raw.index(raw.startIndex, offsetBy: 5)..<comma].lowercased()
        let body = String(raw[raw.index(after: comma)...])
        if header.hasSuffix(";base64") {
            return Data(base64Encoded: body.removingPercentEncoding ?? body, options: .ignoreUnknownCharacters)
        }
        return (body.removingPercentEncoding ?? body).data(using: .utf8)
    }

    static func isImage(_ data: Data) -> Bool {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0 && CGImageSourceGetType(source) != nil
            && CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }
}

/// The results page, with a script that turns a tap on a photo into a pick instead of opening it.
private struct ImageSearchWebView: UIViewRepresentable {
    let url: URL
    let reload: Int
    let onTap: (WebImageTap, URL?) -> Void
    let onFailed: () -> Void

    static let messageName = "dinnerOSPickImage"

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // Kept, so a consent choice on Google's page holds from one search to the next.
        configuration.websiteDataStore = .default()
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.tapScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController.add(
            WeakScriptMessageHandler(context.coordinator), name: Self.messageName)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        // A page that changes its address without loading (Google's own search box) is held to
        // SafeSearch too.
        context.coordinator.addressWatch = webView.observe(\.url, options: [.new]) { webView, _ in
            MainActor.assumeIsolated {
                guard let url = webView.url else { return }
                switch WebImageSearch.safeSearch(for: url) {
                case .allow: break
                case .load(let safe): webView.load(URLRequest(url: safe))
                case .block: webView.goBack()
                }
            }
        }
        webView.accessibilityIdentifier = "ImageSearchResults"
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        let key = "\(url.absoluteString)#\(reload)"
        if context.coordinator.loaded != key {
            context.coordinator.loaded = key
            webView.load(URLRequest(url: url))
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.addressWatch?.invalidate()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: messageName)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: ImageSearchWebView
        var loaded: String?
        var addressWatch: NSKeyValueObservation?

        init(parent: ImageSearchWebView) {
            self.parent = parent
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            let pageURL = message.webView?.url
            // Google's cookie consent page, shown first in some regions, has images of its own.
            if pageURL?.host?.lowercased().hasPrefix("consent.") == true { return }
            let tap = WebImageTap(
                href: body["href"] as? String ?? "", src: body["src"] as? String ?? "",
                dataSrc: body["dataSrc"] as? String ?? "")
            parent.onTap(tap, pageURL)
        }

        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            // SafeSearch stays strict: a search without it opens with it, and its settings never open.
            if let target = action.request.url {
                switch WebImageSearch.safeSearch(for: target) {
                case .allow:
                    break
                case .block:
                    decisionHandler(.cancel)
                    return
                case .load(let safe):
                    decisionHandler(.cancel)
                    if action.targetFrame?.isMainFrame != false { webView.load(URLRequest(url: safe)) }
                    return
                }
            }
            // A result that opens its photo page instead of reaching the script still picks the
            // photo it links to.
            if action.targetFrame?.isMainFrame != false, let target = action.request.url,
                action.navigationType == .linkActivated,
                WebImageSearch.fullSizeURL(fromLink: target.absoluteString, relativeTo: nil) != nil
            {
                decisionHandler(.cancel)
                parent.onTap(WebImageTap(href: target.absoluteString), webView.url)
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
        ) {
            if (error as NSError).code != NSURLErrorCancelled { parent.onFailed() }
        }
    }

    /// Finds the photo a tap landed on, walking up from the tapped element to the nearest image
    /// and the result link around it, and reports both instead of following the link. Taps that
    /// aren't on a photo (the search box, filters, consent buttons) behave as usual.
    static let tapScript = """
        (function () {
          if (window.__dinnerOSPicker) { return; }
          window.__dinnerOSPicker = true;
          function imageFor(start) {
            var el = start;
            for (var i = 0; el && el.nodeType === 1 && i < 8; i++, el = el.parentElement) {
              if (el.tagName === 'IMG') { return el; }
              var imgs = el.querySelectorAll ? el.querySelectorAll('img') : [];
              if (imgs.length === 1) { return imgs[0]; }
              if (imgs.length > 1) { return null; }
            }
            return null;
          }
          function linkFor(img) {
            var a = img.closest('a');
            if (a && a.href) { return a; }
            var el = img.parentElement;
            for (var i = 0; el && i < 6; i++, el = el.parentElement) {
              var found = el.querySelector('a[href*="imgurl="]');
              if (found) { return found; }
            }
            return a;
          }
          window.addEventListener('click', function (event) {
            var img = imageFor(event.target);
            if (!img) { return; }
            var box = img.getBoundingClientRect();
            if (box.width < 40 && box.height < 40) { return; }
            var a = linkFor(img);
            event.preventDefault();
            event.stopPropagation();
            event.stopImmediatePropagation();
            window.webkit.messageHandlers.\(messageName).postMessage({
              href: a && a.href ? String(a.href) : '',
              src: String(img.currentSrc || img.src || ''),
              dataSrc: String(img.getAttribute('data-src') || img.getAttribute('data-iurl') || '')
            });
          }, true);
        })();
        """
}

/// Holds the script handler weakly: the web view's content controller keeps its handlers alive.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
