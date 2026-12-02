import Foundation
import Observation
import os

/// `GET /api/v1/app-config`: settings the server holds so they can change without an App Store
/// release. Like every `GET`, the last answer is replayed offline.
nonisolated struct AppSettingsAPI: Sendable {
    let client: APIClient

    func load(accessToken: String) async throws -> AppSettings {
        try await client.send(APIRequest.get("/api/v1/app-config").authorized(with: accessToken))
    }
}

/// The server's answer. Every field is optional, so an older server's answer still decodes.
nonisolated struct AppSettings: Decodable, Equatable, Sendable {
    /// The public beta's TestFlight link (`TESTFLIGHT_PUBLIC_URL`), when the server has one.
    var testFlightUrl: String?

    /// The link for Join the Beta, or `nil` to hide the row: unset, empty, or anything but a
    /// public TestFlight link (https://testflight.apple.com/join/...).
    var betaURL: URL? {
        Self.betaURL(testFlightUrl)
    }

    static func betaURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
            let url = URL(string: raw), url.scheme == "https", url.host() == "testflight.apple.com",
            url.path().hasPrefix("/join/"), url.path().count > "/join/".count
        else { return nil }
        return url
    }
}

/// The server's app settings, read when the Household tab shows. Before the first answer, and
/// against a server without the route, everything they control stays hidden.
@Observable
final class AppSettingsStore {
    private(set) var settings: AppSettings?

    @ObservationIgnored private let session: AuthSession
    @ObservationIgnored private let api: AppSettingsAPI?

    private static let logger = Logger(subsystem: "DinnerOS", category: "app-settings")

    init(session: AuthSession, api: AppSettingsAPI?) {
        self.session = session
        self.api = api
    }

    /// A store frozen with the given settings, for previews and tests. It has no network access.
    static func preview(session: AuthSession, settings: AppSettings?) -> AppSettingsStore {
        let store = AppSettingsStore(session: session, api: nil)
        store.settings = settings
        return store
    }

    /// Join the Beta's link, or `nil` to hide the row.
    var betaURL: URL? { settings?.betaURL }

    /// Reads the settings. A failure keeps what was showing; a server without the route hides
    /// everything they control.
    func load() async {
        guard let api, session.currentUser != nil else { return }
        do {
            let loaded = try await session.authorized { token in try await api.load(accessToken: token) }
            if settings != loaded { settings = loaded }
        } catch let error as APIError where error.status == 404 {
            settings = nil
        } catch is CancellationError {
        } catch {
            Self.logger.notice("App settings load failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}
