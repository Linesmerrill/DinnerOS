import SwiftUI
import WebKit

/// Choose products without leaving Walmart: Walmart's own site fills the screen, and a bar along
/// the top holds the list item being chosen for. Browsing to a product page lights up Use This
/// Product, which saves that page and searches for the next item. Nothing is copied or pasted.
///
/// The page is the member's own Walmart session in the app's web view; the app reads only the
/// address and the product's public name and price, never anything they type.
struct ChooseInWalmartView: View {
    @Environment(ShoppingStore.self) private var shopping
    @Environment(HouseholdStore.self) private var households
    @Environment(\.dismiss) private var dismiss

    @State private var chooser: WalmartChooser
    @State private var page = WalmartBrowserPage()
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(items: [WalmartChooser.Item]) {
        _chooser = State(initialValue: WalmartChooser(items: items))
    }

    private var productID: String? { WalmartChooser.productItemID(at: page.url) }

    /// The product's name from its address, until the page itself is read.
    private var addressName: String? { page.url.flatMap { ProductLink.walmartProductName(inURL: $0.absoluteString) } }

    var body: some View {
        // In a navigation bar, so Done is the same pill as every other sheet's close button.
        NavigationStack {
            VStack(spacing: 0) {
                if let item = chooser.current {
                    itemBar(item)
                    Divider()
                    if QAFakeWalmart.isOn {
                        QAFakeWalmartPage(page: page)
                    } else {
                        WalmartBrowser(page: page, isShown: page.state == .shown)
                            .ignoresSafeArea(edges: .bottom)
                            .overlay { pageState }
                    }
                } else {
                    finished
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        // Choosing one product (a re-choose) goes straight back once it's saved.
        .onChange(of: chooser.isFinished) { _, finished in
            if finished, chooser.items.count == 1, !chooser.chosen.isEmpty { dismiss() }
        }
        .onChange(of: chooser.current?.id, initial: true) { _, _ in
            if QAFakeWalmart.isOn {
                page.showFake(url: nil, name: nil)
            } else if let url = chooser.searchURL {
                page.load(url)
            }
        }
        .alert(
            "Couldn’t Save That",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    /// A blank page is never left on its own: it says it's loading, or that it didn't load and
    /// offers to try again. The item bar above stays usable throughout.
    @ViewBuilder
    private var pageState: some View {
        switch page.state {
        case .loading:
            ProgressView("Opening Walmart…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DS.Colors.background)
                .accessibilityIdentifier("walmartPage.loading")
        case .failed(let failure):
            ContentUnavailableView {
                Label(
                    failure == .offline ? "You’re Offline" : "Walmart Didn’t Load",
                    systemImage: failure == .offline ? "wifi.slash" : "wifi.exclamationmark")
            } description: {
                Text(failure == .offline ? "Connect to the internet, then try again." : "Try again in a moment.")
            } actions: {
                Button("Try Again") {
                    if let url = chooser.searchURL { page.load(url) }
                }
                .buttonStyle(.dsPrimary(.small))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DS.Colors.background)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("walmartPage.failed")
        case .shown:
            EmptyView()
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Done") { dismiss() }
        }
        // The title with how many are left under it, rather than a count on its own that looks
        // like a button.
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                Text("Choose in Walmart")
                    .font(DS.Typography.headline)
                Text(chooser.remaining == 1 ? "1 left" : "\(chooser.remaining) left")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// The list item, with Back and Skip, and the one button that matters: Use This Product, live
    /// only on a product page.
    private func itemBar(_ item: WalmartChooser.Item) -> some View {
        // Skip and Use This sit beside the item when its name and hint fit on one line each
        // (iPad, a wide phone), and on a row under it otherwise, so the hint is never squeezed
        // between the buttons (review 2, build 122).
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: DS.Space.m) {
                itemInfo(item, lineLimit: 1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: DS.Space.m)
                itemButtons(item)
            }
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                itemInfo(item, lineLimit: 2)
                HStack(spacing: DS.Space.m) {
                    Spacer(minLength: 0)
                    itemButtons(item)
                }
            }
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s)
        .background(DS.Colors.barBackground)
    }

    /// Back, then the item's name, what to do, and any note.
    private func itemInfo(_ item: WalmartChooser.Item, lineLimit: Int) -> some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            Button("Back", systemImage: "chevron.left") { chooser.back() }
                .labelStyle(.iconOnly)
                .disabled(!chooser.canGoBack || isSaving)
                .frame(minWidth: DS.Size.tapTarget, minHeight: DS.Size.tapTarget)
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(item.name)
                    .font(DS.Typography.headline)
                    .lineLimit(lineLimit)
                if let scope = item.scopeText {
                    Text(scope)
                        .font(DS.Typography.footnote.weight(.medium))
                        .foregroundStyle(DS.Colors.secondaryText)
                        .lineLimit(lineLimit)
                }
                Text(
                    productID == nil
                        ? Self.subtitle(amountText: item.amountText)
                        : (page.productName ?? addressName ?? String(localized: "This product"))
                )
                .font(DS.Typography.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)
                if !item.note.isEmpty {
                    Text("Your note: \(item.note)")
                        .font(DS.Typography.footnote.weight(.medium))
                        .foregroundStyle(DS.Colors.warning)
                        .lineLimit(lineLimit)
                }
            }
            .frame(maxWidth: lineLimit == 1 ? nil : .infinity, minHeight: DS.Size.tapTarget, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private func itemButtons(_ item: WalmartChooser.Item) -> some View {
        HStack(spacing: DS.Space.m) {
            Button("Skip") { chooser.skip() }
                .buttonStyle(.dsTextLink)
                .disabled(isSaving)
            Button {
                use(item)
            } label: {
                if isSaving {
                    ProgressView()
                } else {
                    Label("Use This", systemImage: "checkmark")
                }
            }
            .buttonStyle(.dsPrimary(.small))
            .disabled(productID == nil || isSaving)
            .accessibilityLabel("Use This Product for \(item.name)")
        }
        .fixedSize()
    }

    /// "Need 6 · Tap a product to pick it.": the amount says what it is, not a bare number
    /// (build 121).
    static func subtitle(amountText: String) -> String {
        let pick = String(localized: "Tap a product to pick it.")
        let amount = amountText.trimmingCharacters(in: .whitespaces)
        return amount.isEmpty ? pick : String(localized: "Need \(amount) · \(pick)")
    }

    private var finished: some View {
        ContentUnavailableView {
            Label("All Set", systemImage: "checkmark.circle")
        } description: {
            Text(
                chooser.chosen.isEmpty
                    ? "No products chosen."
                    : chooser.chosen.count == 1
                        ? "Saved 1 product. It goes in the cart next time."
                        : "Saved \(chooser.chosen.count) products. They go in the cart next time."
            )
        } actions: {
            Button("Done") { dismiss() }
                .buttonStyle(.dsPrimary(.small))
        }
    }

    private func use(_ item: WalmartChooser.Item) {
        guard let url = page.url else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            // The page's own name and price, read now if they weren't yet.
            if page.productName == nil { await page.readNow() }
            guard
                let request = WalmartChooser.request(
                    for: item, url: url, pageName: page.productName, priceText: page.priceText)
            else { return }
            do {
                _ = try await shopping.savePreference(ingredientKey: item.ingredientKey, request: request)
                chooser.didChoose()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = ShopErrors.message(for: error, households: households)
            }
        }
    }
}

/// The browser's state the bar reads: the address, and on a product page, its name and price.
@MainActor @Observable
final class WalmartBrowserPage {
    /// Loading until something is on the page, then shown; failed if it never could
    /// (`WalmartPageLoad`).
    private(set) var loadState = WalmartPageLoad()
    var state: WalmartPageLoad.Phase { loadState.phase }
    private(set) var url: URL?
    private(set) var productName: String?
    private(set) var priceText: String?
    @ObservationIgnored fileprivate weak var webView: WKWebView?
    @ObservationIgnored private var pending: URL?
    @ObservationIgnored private var contentCheck: Task<Void, Never>?
    /// How the blank-page timer waits; the tests wake it themselves.
    @ObservationIgnored var sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    func load(_ url: URL) {
        loadState.start()
        productName = nil
        priceText = nil
        startTimer()
        if let webView {
            webView.load(URLRequest(url: url))
        } else {
            pending = url
        }
    }

    fileprivate func attach(_ webView: WKWebView) {
        self.webView = webView
        if let pending {
            webView.load(URLRequest(url: pending))
            self.pending = nil
        }
    }

    /// The page began arriving; it counts as shown once there's something on it.
    func committed() {
        watchForContent()
    }

    /// Something is on the page.
    func painted() {
        loadState.painted()
    }

    /// A stand-in page for the UI tests (`QAFakeWalmart`): nothing is loaded from Walmart.
    func showFake(url: URL?, name: String?) {
        self.url = url
        productName = name
        priceText = nil
        loadState.start()
        loadState.painted()
    }

    /// Walmart's own script crashed the page (it did in the iOS 26.2 simulator), leaving it blank
    /// even after it had shown. Say so and offer to try again.
    func crashed() {
        loadState.crashed()
    }

    func failed(_ error: Error) {
        let error = error as NSError
        loadState.failed(code: error.domain == NSURLErrorDomain ? error.code : NSURLErrorUnknown)
    }

    /// Fails the load if the page is still blank when its time is up.
    private func startTimer() {
        let attempt = loadState.attempt
        let sleep = sleep
        Task { @MainActor [weak self] in
            try? await sleep(.seconds(WalmartPageLoad.timeout))
            self?.loadState.timedOut(attempt: attempt)
        }
    }

    /// Reads the page every half second until it has words or a picture on it.
    private func watchForContent() {
        guard contentCheck == nil else { return }
        contentCheck = Task { @MainActor [weak self] in
            defer { self?.contentCheck = nil }
            while let self, self.state == .loading, !Task.isCancelled {
                if let webView = self.webView,
                    (try? await webView.evaluateJavaScript(WalmartPageLoad.hasContentScript)) as? Bool == true
                {
                    self.painted()
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// Walmart is a single-page app: the address changes without a page load, so it's watched.
    fileprivate func addressChanged(_ url: URL?) {
        guard url != self.url else { return }
        self.url = url
        productName = nil
        priceText = nil
        guard WalmartChooser.productItemID(at: url) != nil else { return }
        readProduct()
    }

    /// Reads the product's name and price from the page as it is now.
    func readNow() async {
        guard let webView, let url, WalmartChooser.productItemID(at: url) != nil else { return }
        let found = await Self.read(webView, itemID: WalmartChooser.productItemID(at: url))
        guard self.url == url, let found else { return }
        productName = found.name
        priceText = found.price
    }

    /// The page's startup data when it describes this item, else the title and price on screen.
    private static func read(_ webView: WKWebView, itemID: String?) async -> (name: String, price: String?)? {
        if let json = try? await webView.evaluateJavaScript(WebViewWalmartRenderer.script) as? String,
            let data = json.data(using: .utf8),
            let fields = try? JSONDecoder().decode(WalmartPageFields.self, from: data),
            let name = fields.name, fields.usItemId == nil || fields.usItemId == itemID
        {
            return (name, fields.priceString)
        }
        if let json = try? await webView.evaluateJavaScript(WalmartOnScreen.script) as? String,
            let data = json.data(using: .utf8),
            let fields = try? JSONDecoder().decode(WalmartOnScreen.Fields.self, from: data),
            let name = fields.name, !name.isEmpty
        {
            return (name, fields.priceString)
        }
        return nil
    }

    /// The product's name and price from the page, read a moment after it settles; the name in
    /// the address stands in until then.
    fileprivate func readProduct() {
        guard let webView, let url else { return }
        Task { @MainActor [weak self] in
            for delay in [0.6, 1.5, 3] {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, self.url == url else { return }
                if let found = await Self.read(webView, itemID: WalmartChooser.productItemID(at: url)) {
                    guard self.url == url else { return }
                    self.productName = found.name
                    self.priceText = found.price
                    return
                }
            }
        }
    }
}

/// Reads a product page's title and price from what's on screen. Walmart moves between pages
/// without reloading, so the page's startup data can still describe the search it came from.
private enum WalmartOnScreen {
    static let script = """
        (() => {
          const text = (el) => el ? el.textContent.replace(/\\s+/g, ' ').trim() : null;
          const name = text(document.querySelector('h1[itemprop="name"]')) || text(document.querySelector('main h1'))
            || text(document.querySelector('h1'));
          const priceEl = document.querySelector('[itemprop="price"]');
          const price = priceEl ? (priceEl.getAttribute('content') || text(priceEl)) : null;
          return JSON.stringify({ name: name, priceString: price });
        })()
        """

    struct Fields: Decodable {
        let name: String?
        let priceString: String?
    }
}

/// Hides the parts of Walmart's mobile site that cover the products: the "Get the app" banner,
/// the "Ship to another country", "Switch countries" and "Spanish / Español" popovers, the chat button, and the
/// banner ad over the results. CSS catches the known selectors;
/// a watcher also hides, by their words, the fixed or floating boxes they live in, in case
/// Walmart renames its classes. Anything missing is skipped, and an error never reaches the
/// page.
enum WalmartPageTidy {
    /// Known selectors, hidden by CSS before a mutation watcher runs. The banner ad over the
    /// results ("skyline") often loads blank in the app's web view, leaving an empty band of up
    /// to 230 px above the products, so it goes too (build 122).
    static let css = """
        [data-testid*="app-banner" i], [data-testid*="smart-banner" i], [data-testid*="get-the-app" i],
        [data-testid*="download-app" i], [class*="smart-banner" i], [id*="smart-banner" i],
        [data-testid*="chat" i], [aria-label*="chat with" i], [id*="chatbot" i], [class*="chatbot" i],
        [data-testid*="international" i][role="dialog"], [data-testid*="intl-popover" i],
        [data-testid="skyline-ad"], [id^="SEARCH-SkylineDisplayAd"]
        { display: none !important; }
        """

    /// Words on the boxes to hide, lowercased.
    static let phrases = [
        "get the app", "ship to another country", "chat with us", "need help? chat", "chat now", "ask sparky",
        "sparky", "spanish / español", "switch countries",
    ]

    static let script = """
        (() => {
          try {
            if (window.__dinnerosTidy) { return; }
            window.__dinnerosTidy = true;
            const style = document.createElement('style');
            style.textContent = `\(css)`;
            (document.head || document.documentElement).appendChild(style);
            const phrases = \(phrases.debugDescription);
            const floating = (el) => {
              for (let n = el, depth = 0; n && n !== document.body && depth < 12; n = n.parentElement, depth++) {
                const role = n.getAttribute && n.getAttribute('role');
                if (role === 'dialog' || role === 'tooltip') { return n; }
                const position = getComputedStyle(n).position;
                if (position === 'fixed' || position === 'sticky' || position === 'absolute') { return n; }
              }
              return null;
            };
            // Hides a box and collapses what it leaves behind: an emptied wrapper that still keeps
            // its height, and padding the page kept on the body for a fixed banner.
            const hide = (box) => {
              const height = box.getBoundingClientRect().height;
              const fixed = getComputedStyle(box).position === 'fixed';
              box.setAttribute('data-dinneros-hidden', '1');
              box.style.setProperty('display', 'none', 'important');
              let parent = box.parentElement;
              for (let depth = 0; parent && parent !== document.body && depth < 4; depth++) {
                const shown = Array.from(parent.children).some((c) => c.getBoundingClientRect().height > 0);
                if (shown || parent.querySelector('input, form, main')) { break; }
                parent.style.setProperty('display', 'none', 'important');
                parent = parent.parentElement;
              }
              if (fixed && height > 0) {
                for (const side of ['padding-top', 'padding-bottom', 'margin-top', 'margin-bottom']) {
                  const value = parseFloat(getComputedStyle(document.body).getPropertyValue(side)) || 0;
                  if (Math.abs(value - height) < 4) { document.body.style.setProperty(side, '0px', 'important'); }
                }
              }
            };
            // A floating chat button, found by its label rather than its words.
            const chatButtons = () => {
              for (const el of document.querySelectorAll('button[aria-label], a[aria-label], [role="button"][aria-label]')) {
                const label = (el.getAttribute('aria-label') || '').toLowerCase();
                if (!label.includes('chat') && !label.includes('sparky')) { continue; }
                const box = floating(el);
                if (box && box !== document.documentElement && !box.querySelector('input, form, main')
                  && box.getBoundingClientRect().height < window.innerHeight * 0.3) { hide(box); }
              }
            };
            const tidy = () => {
              try { chatButtons(); } catch (e) {}
              try {
                const nodes = document.querySelectorAll('a, button, span, p, h2, h3, [aria-label]');
                for (const el of nodes) {
                  if (el.childElementCount > 3) { continue; }
                  const words = ((el.getAttribute('aria-label') || '') + ' ' + (el.textContent || ''))
                    .replace(/\\s+/g, ' ').trim().toLowerCase();
                  if (!words || words.length > 80 || !phrases.some((p) => words.includes(p))) { continue; }
                  const box = floating(el);
                  // Never the page's own header or search: only a small box with no search field.
                  if (!box || box === document.documentElement || box.querySelector('input, form, main')) { continue; }
                  if (box.getBoundingClientRect().height > window.innerHeight * 0.45) { continue; }
                  hide(box);
                }
              } catch (e) {}
            };
            let pending = false;
            const later = () => {
              if (pending) { return; }
              pending = true;
              setTimeout(() => { pending = false; tidy(); }, 250);
            };
            tidy();
            new MutationObserver(later).observe(document.documentElement, { childList: true, subtree: true });
          } catch (e) {}
        })();
        """
}

/// Walmart's site in the app's web view, sharing the member's Walmart sign-in across visits.
private struct WalmartBrowser: UIViewRepresentable {
    let page: WalmartBrowserPage
    /// Named for the UI tests only once something is on the page.
    let isShown: Bool

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        // Walmart's "Get the app" banner, its "Ship to another country" popover and its chat
        // button cover the products; hide them on every page (build 121).
        configuration.userContentController.addUserScript(
            WKUserScript(source: WalmartPageTidy.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = context.coordinator
        context.coordinator.observation = webView.observe(\.url, options: [.new]) { webView, _ in
            Task { @MainActor in page.addressChanged(webView.url) }
        }
        page.attach(webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        webView.accessibilityIdentifier = isShown ? "walmartPage.shown" : "walmartPage.web"
    }

    func makeCoordinator() -> Coordinator { Coordinator(page: page) }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let page: WalmartBrowserPage
        var observation: NSKeyValueObservation?

        init(page: WalmartBrowserPage) {
            self.page = page
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            Task { @MainActor in page.committed() }
        }

        func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
        ) {
            Task { @MainActor in page.failed(error) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in page.failed(error) }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            Task { @MainActor in page.crashed() }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                page.committed()
                page.addressChanged(webView.url)
                if WalmartChooser.productItemID(at: webView.url) != nil, page.productName == nil {
                    page.readProduct()
                }
            }
        }
    }
}

/// Stand-in Walmart products for the UI tests, so choosing a product never reaches Walmart.
/// Debug builds only, and only when a test launches the app with `QA_FAKE_WALMART=1`.
nonisolated enum QAFakeWalmart {
    static let isOn: Bool = {
        #if DEBUG
            ProcessInfo.processInfo.environment["QA_FAKE_WALMART"] == "1"
        #else
            false
        #endif
    }()

    /// Made-up products: a name and a product page address the API reads without fetching.
    static let products: [(name: String, url: String)] = [
        ("Mild Chunky Salsa", "https://www.walmart.com/ip/Mild-Chunky-Salsa-12-oz/900000001"),
        ("Hot Salsa Verde", "https://www.walmart.com/ip/Hot-Salsa-Verde-16-oz/900000002"),
    ]
}

/// The UI tests' stand-in for Walmart's page: tapping a product is browsing to its page.
private struct QAFakeWalmartPage: View {
    let page: WalmartBrowserPage

    var body: some View {
        List(QAFakeWalmart.products, id: \.url) { product in
            Button(product.name) {
                page.showFake(url: URL(string: product.url), name: product.name)
            }
        }
    }
}
