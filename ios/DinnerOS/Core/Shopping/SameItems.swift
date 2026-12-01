import Foundation
import Observation
import os

/// Another name an item on the list goes by, because the household said they're the same thing
/// to buy (decision 661): "Chipotle Powder" on the "Chipotle Chili Powder" line.
nonisolated struct SameItemName: Decodable, Hashable, Sendable {
    /// The link that made them one item, to undo it.
    let linkID: String
    let name: String

    private enum CodingKeys: String, CodingKey {
        case linkID = "linkId"
        case name
    }
}

/// A request to buy one item as another: `variant` becomes `kept` on every list.
nonisolated struct SameItemRequest: Encodable, Hashable, Sendable {
    let variantKey: String
    let variantName: String
    let keptKey: String
    let keptName: String
}

/// A stored link (`/same-items`).
nonisolated struct SameItemLink: Decodable, Hashable, Sendable, Identifiable {
    let id: String
    let variantKey: String
    let variantName: String
    let keptKey: String
    let keptName: String
}

/// Something an item can be the same as: on this week's list, on a past week's, or in the pantry.
nonisolated struct SameItemChoice: Decodable, Hashable, Sendable, Identifiable {
    /// Where it was found, in the order the picker lists them.
    enum Source: String, Decodable, Sendable, CaseIterable {
        case thisWeek, pastWeek, pantry

        /// The line under the name when the server didn't send one.
        var defaultDetail: String {
            switch self {
            case .thisWeek: String(localized: "On this week’s list")
            case .pastWeek: String(localized: "From a past week")
            case .pantry: String(localized: "In your pantry")
            }
        }
    }

    let key: String
    let name: String
    let source: Source
    /// Where it was found, shown under the name: "On this week's list", "On the list Nov 15–21"
    /// (a past week's, naming the week), or "In your pantry". The API words it.
    let detail: String

    /// The picker's title, which the menu row that opens it matches ("Same As Another Item…").
    static let pickerTitle = String(localized: "Same As Another Item")

    /// Under the picker's choices: true whether the choice is bought or is in the pantry (Hark's
    /// build 123 review: "You'll buy it once, with that item's product" wasn't, for the pantry).
    static func footer(for name: String) -> String {
        String(localized: "Pick what \(name) is the same as. From now on, they count as one item.")
    }

    /// What picking this choice does for `name`, for VoiceOver.
    func hint(for name: String) -> String {
        switch source {
        case .thisWeek, .pastWeek: String(localized: "Buys \(name) as \(self.name)")
        case .pantry: String(localized: "Uses the \(self.name) in your pantry for \(name)")
        }
    }

    var id: String { key }

    init(key: String, name: String, source: Source, detail: String? = nil) {
        self.key = key
        self.name = name
        self.source = source
        self.detail = detail ?? source.defaultDetail
    }

    private enum CodingKeys: String, CodingKey {
        case key, name, source, detail
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let source =
            (try? container.decode(String.self, forKey: .source)).flatMap(Source.init(rawValue:)) ?? .pastWeek
        let detail = try container.decodeIfPresent(String.self, forKey: .detail)
        self.init(
            key: try container.decode(String.self, forKey: .key),
            name: try container.decode(String.self, forKey: .name),
            source: source, detail: detail?.isEmpty == false ? detail : nil)
    }

    /// What an item can be linked to: this week's other items first, then past weeks', then the
    /// pantry's, each name once under the first it's found in, never the item itself or a name it
    /// already goes by. `offered` is the API's list (`/same-items/choices`), which alone knows past
    /// weeks; the app's own list and pantry fill in while it loads, or when it can't.
    static func choices(
        for key: String, name: String, alsoCalled: [String] = [],
        listItems: [(key: String, name: String)], pantryItems: [(key: String, name: String)],
        offered: [SameItemChoice] = []
    ) -> [SameItemChoice] {
        var seen: Set<String> = [key]
        var names: Set<String> = Set(([name] + alsoCalled).map(Self.folded))
        var out: [SameItemChoice] = []
        for source in Source.allCases {
            let fromAPI = offered.filter { $0.source == source }
            let local: [(key: String, name: String)] =
                switch source {
                case .thisWeek: listItems
                case .pastWeek: []
                case .pantry: pantryItems
                }
            // Each of the API's keeps its own line (a past week's names its week); the app's own
            // take the source's.
            let group =
                (fromAPI.map { (key: $0.key, name: $0.name, detail: Optional($0.detail)) }
                + local.map { (key: $0.key, name: $0.name, detail: String?.none) })
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            for item in group where !item.key.isEmpty && !item.name.isEmpty {
                let folded = Self.folded(item.name)
                guard !seen.contains(item.key), !names.contains(folded) else { continue }
                seen.insert(item.key)
                names.insert(folded)
                out.append(SameItemChoice(key: item.key, name: item.name, source: source, detail: item.detail))
            }
        }
        return out
    }

    /// Choices whose name contains `query`, ignoring case and accents; all of them when empty.
    static func filter(_ choices: [SameItemChoice], by query: String) -> [SameItemChoice] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return choices }
        return choices.filter { $0.name.localizedStandardContains(trimmed) }
    }

    private static func folded(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// `GET .../same-items/choices`.
nonisolated struct SameItemChoiceList: Decodable, Sendable {
    let items: [SameItemChoice]
}

/// Typed wrappers for `/api/v1/households/{householdId}/same-items` (docs/api.md). Linking and
/// unlinking need `plan.edit`. Use them through `AuthSession.authorized`.
nonisolated struct SameItemsAPI: Sendable {
    let client: APIClient

    func link(householdID: String, request body: SameItemRequest, accessToken: String) async throws -> SameItemLink {
        let request = try APIRequest.post(Self.path(householdID), body: body)
        return try await client.send(request.authorized(with: accessToken))
    }

    /// What the Same As picker offers for `week`'s Shop tab, past weeks included. A GET, so a saved
    /// answer stands in when offline.
    func choices(householdID: String, week: String, accessToken: String) async throws -> [SameItemChoice] {
        var request = APIRequest.get(Self.path(householdID) + "/choices")
        request.queryItems = [URLQueryItem(name: "week", value: week)]
        let list: SameItemChoiceList = try await client.send(request.authorized(with: accessToken))
        return list.items
    }

    func unlink(householdID: String, linkID: String, accessToken: String) async throws {
        try await client.sendIgnoringBody(
            APIRequest.delete(Self.path(householdID) + "/\(linkID)").authorized(with: accessToken))
    }

    static func path(_ householdID: String) -> String {
        "/api/v1/households/\(householdID)/same-items"
    }
}

/// Links and unlinks items for the Shop tab. The list itself comes back merged from the API, so
/// nothing is kept here but the change count that tells the list to re-match.
@Observable
final class SameItemStore {
    /// Incremented after every change, so an open list re-matches.
    private(set) var revision = 0

    @ObservationIgnored private let session: AuthSession
    @ObservationIgnored private let api: SameItemsAPI?

    private static let logger = Logger(subsystem: "DinnerOS", category: "same-items")

    init(session: AuthSession, api: SameItemsAPI?) {
        self.session = session
        self.api = api
    }

    @discardableResult
    func link(_ request: SameItemRequest, householdID: String) async throws -> SameItemLink {
        guard let api else { throw AuthSessionError.notConfigured }
        let stored = try await session.authorized { token in
            try await api.link(householdID: householdID, request: request, accessToken: token)
        }
        revision += 1
        Self.logger.info("Items linked")
        return stored
    }

    /// What the picker can offer for `week`, from the API (or its saved answer offline); empty
    /// when neither has it, so the picker falls back on this week's list and the pantry.
    func choices(householdID: String, week: String) async -> [SameItemChoice] {
        guard let api else { return [] }
        do {
            return try await session.authorized { token in
                try await api.choices(householdID: householdID, week: week, accessToken: token)
            }
        } catch {
            Self.logger.error("Same item choices failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func unlink(linkID: String, householdID: String) async throws {
        guard let api else { throw AuthSessionError.notConfigured }
        do {
            try await session.authorized { token in
                try await api.unlink(householdID: householdID, linkID: linkID, accessToken: token)
            }
        } catch let error as APIError where error.status == 404 {
            // Someone else undid it. The end state is the one we wanted.
        }
        revision += 1
        Self.logger.info("Items unlinked")
    }
}
