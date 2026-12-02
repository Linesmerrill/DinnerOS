import Foundation
import Testing

@testable import DinnerOS

/// The Household tab's version line, what an email about a problem carries, and Join the Beta
/// (Merrill, Nov 30).
struct VersionAndBetaTests {
    private let version = AppVersion(version: "1.1.0", build: "124", systemVersion: "26.1", model: "iPhone17,1")

    // MARK: - Version

    @Test func theLineReadsLikeTestFlight() {
        #expect(version.number == "1.1.0 (124)")
        #expect(version.line == "Version 1.1.0 (124)")
        #expect(version.spoken == "Version 1.1.0, build 124")
    }

    @Test func readsTheBundle() {
        let read = AppVersion(
            infoDictionary: ["CFBundleShortVersionString": "1.1.0", "CFBundleVersion": "130"],
            systemVersion: "26.1", model: "iPad16,3")
        #expect(read.line == "Version 1.1.0 (130)")
        let missing = AppVersion(infoDictionary: nil, systemVersion: "26.1", model: "iPad16,3")
        #expect(missing.number == "? (?)")
    }

    @Test func detailsNameVersionBuildIOSAndDevice() {
        #expect(version.details == "Version 1.1.0 (124)\niOS 26.1\nDevice: iPhone17,1")
    }

    @Test func theEmailCarriesTheDetails() throws {
        let url = try #require(version.emailURL(to: "support@dinneros.app", subject: "DinnerOS Feedback"))
        #expect(url.scheme == "mailto")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.path == "support@dinneros.app")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["subject"] == "DinnerOS Feedback")
        let body = try #require(items["body"])
        #expect(body.contains("Version 1.1.0 (124)"))
        #expect(body.contains("iOS 26.1"))
        #expect(body.contains("Device: iPhone17,1"))
        #expect(body.hasPrefix("\n"), "Room to write comes first")
    }

    @Test func aSimulatorReportsTheModelItStandsIn() {
        #expect(AppVersion.hardwareModel(environment: ["SIMULATOR_MODEL_IDENTIFIER": "iPhone18,1"]) == "iPhone18,1")
        #expect(!AppVersion.hardwareModel(environment: [:]).isEmpty)
    }

    @Test func theFeedbackScreenUsesTheSameNumber() {
        #expect(FeedbackView.versionText == AppVersion.current.number)
    }

    // MARK: - Join the Beta link

    @Test func onlyAPublicTestFlightLinkShows() {
        #expect(
            AppSettings.betaURL("https://testflight.apple.com/join/6YfBsjF8")?.absoluteString
                == "https://testflight.apple.com/join/6YfBsjF8")
        #expect(AppSettings.betaURL(" https://testflight.apple.com/join/6YfBsjF8\n") != nil)
        for hidden in [
            nil, "", "   ", "http://testflight.apple.com/join/6YfBsjF8", "https://testflight.apple.com/join/",
            "https://example.com/join/6YfBsjF8", "itms-beta://testflight.apple.com/join/6YfBsjF8",
        ] {
            #expect(AppSettings.betaURL(hidden) == nil, "\(hidden ?? "nil")")
        }
    }

    @Test func theRowHidesInTestFlightAndUntilTheChannelIsKnown() throws {
        let url = try #require(URL(string: "https://testflight.apple.com/join/6YfBsjF8"))
        #expect(JoinBetaLink.shows(channel: .appStore, url: url))
        #expect(JoinBetaLink.shows(channel: .development, url: url))
        #expect(!JoinBetaLink.shows(channel: .testFlight, url: url))
        #expect(!JoinBetaLink.shows(channel: nil, url: url))
        #expect(!JoinBetaLink.shows(channel: .appStore, url: nil))
    }

    // MARK: - Loading

    private func makeStore(
        _ handler: @escaping StubTransport.Handler, cache: ResponseCache? = nil
    ) async throws -> (AppSettingsStore, StubTransport) {
        let transport = StubTransport(handler)
        let client = APIClient(
            baseURL: try #require(URL(string: Fixtures.baseURLString)), transport: transport, cache: cache)
        let stored = StoredSession(tokens: Fixtures.tokens(), user: Fixtures.user)
        let session = AuthSession(api: AuthAPI(client: client), store: InMemoryTokenStore(session: stored))
        await session.restore()
        return (AppSettingsStore(session: session, api: AppSettingsAPI(client: client)), transport)
    }

    private nonisolated static let withLink = Data(
        #"{"testFlightUrl":"https://testflight.apple.com/join/6YfBsjF8"}"#.utf8)

    @Test func loadReadsTheLink() async throws {
        let (store, transport) = try await makeStore { _ in (200, Self.withLink) }
        #expect(store.betaURL == nil)
        await store.load()
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path() == "/api/v1/app-config")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-1")
        #expect(store.betaURL?.absoluteString == "https://testflight.apple.com/join/6YfBsjF8")
    }

    @Test func noLinkHidesTheRow() async throws {
        let (store, _) = try await makeStore { _ in (200, Data("{}".utf8)) }
        await store.load()
        #expect(store.settings != nil)
        #expect(store.betaURL == nil)
        let (empty, _) = try await makeStore { _ in (200, Data(#"{"testFlightUrl":""}"#.utf8)) }
        await empty.load()
        #expect(empty.betaURL == nil)
    }

    @Test func anOlderServerHidesTheRow() async throws {
        let (store, _) = try await makeStore { _ in
            (404, Data(#"{"error":{"code":"not_found","message":"resource not found"}}"#.utf8))
        }
        await store.load()
        #expect(store.betaURL == nil)
    }

    @Test func offlineTheSavedAnswerShowsTheRow() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "app-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ResponseCache(directory: directory)
        let online = Counter()
        let handler: StubTransport.Handler = { _ in
            if online.value == 0 {
                online.increment()
                return (200, Self.withLink)
            }
            throw URLError(.notConnectedToInternet)
        }
        let (first, _) = try await makeStore(handler, cache: cache)
        await first.load()
        #expect(first.betaURL != nil)

        // A fresh launch with no connection: the saved answer stands in.
        let (offline, _) = try await makeStore(handler, cache: cache)
        await offline.load()
        #expect(offline.betaURL?.absoluteString == "https://testflight.apple.com/join/6YfBsjF8")
    }

    @Test func aFailureKeepsTheRow() async throws {
        let calls = Counter()
        let (store, _) = try await makeStore { _ in
            calls.increment()
            if calls.value == 1 { return (200, Self.withLink) }
            return (500, Data(#"{"error":{"code":"internal","message":"internal server error"}}"#.utf8))
        }
        await store.load()
        await store.load()
        #expect(store.betaURL != nil)
    }
}
