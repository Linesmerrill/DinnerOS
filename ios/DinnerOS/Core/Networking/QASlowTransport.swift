#if DEBUG
    import Foundation

    /// Debug builds only: holds the put-away checklist's saves (`.../prep/weeks/{week}/cards/
    /// {id}/done` and `/skip`) for `QA_PREP_SAVE_DELAY_SECONDS` before sending them, so a UI test
    /// can prove the checklist never waits on the network (PrepPutAwayQATests). Every other
    /// request goes straight through. Release builds don't contain it.
    nonisolated struct QASlowTransport: HTTPTransport {
        let base: any HTTPTransport
        let delay: Duration

        /// The transport to use: `base`, slowed when the launch environment asks for it.
        static func wrapping(_ base: any HTTPTransport, environment: [String: String]) -> any HTTPTransport {
            guard let seconds = environment["QA_PREP_SAVE_DELAY_SECONDS"].flatMap(Double.init), seconds > 0 else {
                return base
            }
            return QASlowTransport(base: base, delay: .milliseconds(Int(seconds * 1000)))
        }

        /// A put-away answer: a POST to a prep card's done or skip.
        static func isPrepSave(_ request: URLRequest) -> Bool {
            guard request.httpMethod == "POST", let path = request.url?.path() else { return false }
            return path.contains("/prep/weeks/") && (path.hasSuffix("/done") || path.hasSuffix("/skip"))
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            if Self.isPrepSave(request) {
                try await Task.sleep(for: delay)
            }
            return try await base.send(request)
        }
    }
#endif
