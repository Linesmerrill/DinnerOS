import Foundation

#if DEBUG
    /// QA only, Debug builds only: fails a write once, so a UI test can see what a failed save
    /// leaves on screen and then save for real (build 124, the iPhone Duo's confirm buttons).
    ///
    /// `QA_FAIL_ONCE` lists path pieces, comma-separated, such as `/invitations,/companions`.
    /// The first write (anything but a `GET`) whose path contains a piece fails with a server
    /// error before it's sent, and that piece is used up. Unset, nothing fails.
    nonisolated final class QAFailOnce: @unchecked Sendable {
        static let shared = QAFailOnce(spec: ProcessInfo.processInfo.environment["QA_FAIL_ONCE"])

        static let error = APIError.server(
            status: 500, code: "qa_failed_once", message: "That didn’t save. Try again.", requestID: nil)

        private let lock = NSLock()
        private var pending: [String]

        init(spec: String?) {
            pending = (spec ?? "").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }

        /// Whether `request` fails, using up the piece it matched.
        func shouldFail(method: APIRequest.Method, path: String) -> Bool {
            guard method != .get else { return false }
            return lock.withLock {
                guard let index = pending.firstIndex(where: { path.contains($0) }) else { return false }
                pending.remove(at: index)
                return true
            }
        }
    }
#endif
