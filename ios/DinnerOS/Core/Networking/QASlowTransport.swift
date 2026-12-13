#if DEBUG
    import Foundation

    /// Debug builds only: holds or fails some saves so a UI test can prove the screen never waits
    /// on the network and never shows a dead button. Every other request goes straight through to
    /// the real API. Release builds don't contain it.
    ///
    /// - `QA_PREP_SAVE_DELAY_SECONDS`: holds the put-away checklist's saves (`.../prep/weeks/
    ///   {week}/cards/{id}/done` and `/skip`) (PrepPutAwayQATests).
    /// - `QA_SKIP_DELAY_SECONDS`: holds writes to the household's grocery skips.
    /// - `QA_SKIP_FAIL=1`: fails writes to the household's grocery skips as if offline.
    nonisolated struct QASlowTransport: HTTPTransport {
        let base: any HTTPTransport
        let delay: Duration
        var skipDelay: Duration = .zero
        var failsSkips = false

        /// The transport to use: `base`, slowed when the launch environment asks for it.
        static func wrapping(_ base: any HTTPTransport, environment: [String: String]) -> any HTTPTransport {
            let prep = environment["QA_PREP_SAVE_DELAY_SECONDS"].flatMap(Double.init) ?? 0
            let skip = environment["QA_SKIP_DELAY_SECONDS"].flatMap(Double.init) ?? 0
            let fails = environment["QA_SKIP_FAIL"] == "1"
            guard prep > 0 || skip > 0 || fails else { return base }
            return QASlowTransport(
                base: base, delay: .milliseconds(Int(max(prep, 0) * 1000)),
                skipDelay: .milliseconds(Int(max(skip, 0) * 1000)), failsSkips: fails)
        }

        /// A put-away answer: a POST to a prep card's done or skip.
        static func isPrepSave(_ request: URLRequest) -> Bool {
            guard request.httpMethod == "POST", let path = request.url?.path() else { return false }
            return path.contains("/prep/weeks/") && (path.hasSuffix("/done") || path.hasSuffix("/skip"))
        }

        /// A write to the household's grocery skips.
        static func isSkipWrite(_ request: URLRequest) -> Bool {
            guard request.httpMethod == "POST" || request.httpMethod == "DELETE",
                let path = request.url?.path()
            else { return false }
            return path.contains("/grocery-skips")
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            if Self.isPrepSave(request), delay > .zero {
                try await Task.sleep(for: delay)
            }
            if Self.isSkipWrite(request) {
                if skipDelay > .zero { try await Task.sleep(for: skipDelay) }
                if failsSkips { throw URLError(.notConnectedToInternet) }
            }
            return try await base.send(request)
        }
    }
#endif
