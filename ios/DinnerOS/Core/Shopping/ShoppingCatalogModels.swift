import Foundation

/// Limits for a store request, mirrored from the API for input validation.
nonisolated enum ShoppingRequestLimits {
    static let maxNoteLength = 280
    static let maxNameLength = 100
}

/// What kind of place a catalog entry is (`ShoppingCatalogItem.kind`). Unknown values decode
/// as-is, so a kind added by a newer API still lists.
nonisolated struct ShoppingStoreKind: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let grocer = ShoppingStoreKind(rawValue: "grocer")
    static let delivery = ShoppingStoreKind(rawValue: "delivery")
    static let warehouse = ShoppingStoreKind(rawValue: "warehouse")
    static let other = ShoppingStoreKind(rawValue: "other")

    /// The row's small kind icon. An unknown kind reads as `other`.
    var systemImage: String {
        switch self {
        case .grocer: "storefront"
        case .delivery: "bicycle"
        case .warehouse: "shippingbox"
        default: "building.2"
        }
    }

    /// Spoken instead of the icon, which VoiceOver can't read on its own.
    var name: String {
        switch self {
        case .grocer: String(localized: "Grocery store")
        case .delivery: String(localized: "Delivery service")
        case .warehouse: String(localized: "Warehouse club")
        default: String(localized: "Store")
        }
    }
}

/// How far along a store is (`ShoppingCatalogItem.status`). Unknown values decode as-is and
/// show no chip, like `unsupported`.
nonisolated struct ShoppingCatalogStatus: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// Usable today, so the row opens store setup instead of asking for it.
    static let available = ShoppingCatalogStatus(rawValue: "available")
    /// Researched, not built: "Looking into it".
    static let researched = ShoppingCatalogStatus(rawValue: "researched")
    /// Nothing known yet. Requests are what decide it.
    static let unsupported = ShoppingCatalogStatus(rawValue: "unsupported")
}

/// A store DinnerOS knows about, supported or not (`GET /api/v1/shopping/catalog`).
///
/// Only `key`, `name`, `kind`, and `status` are required: the counts and the household's own
/// flag are additive, so a response without them still lists.
nonisolated struct ShoppingCatalogItem: Decodable, Hashable, Sendable, Identifiable {
    let key: String
    let name: String
    let kind: ShoppingStoreKind
    let status: ShoppingCatalogStatus
    /// Other names members search by, for example "frys" for Fry's.
    var aliases: [String] = []
    /// The API's own sentence about the store, when it has one.
    var note: String?
    /// This household already asked for it.
    var requestedByHousehold = false
    /// How many households asked, including this one.
    var requests = 0

    var id: String { key }

    /// Whether `query` matches the name or an alias (`FuzzySearch`), so "traders" finds
    /// "Trader Joe's" and "walmrat" finds "Walmart".
    func matches(_ query: String) -> Bool {
        !Self.search([self], for: query).isEmpty
    }

    /// `items` matching `query` by name or alias (`FuzzySearch`), best match first; all of them
    /// when blank.
    static func search(_ items: [ShoppingCatalogItem], for query: String) -> [ShoppingCatalogItem] {
        FuzzySearchIndex(items, name: \.name, other: \.aliases).search(query)
    }

    /// Quiet social proof, shown only when more than one household asked.
    var socialProof: String? {
        guard requests > 1 else { return nil }
        return String(localized: "\(requests) households asked")
    }

    private enum CodingKeys: String, CodingKey {
        case key, name, kind, status, aliases, note, requestedByHousehold, requests
    }

    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            key: try container.decode(String.self, forKey: .key),
            name: try container.decode(String.self, forKey: .name),
            kind: try container.decode(ShoppingStoreKind.self, forKey: .kind),
            status: try container.decode(ShoppingCatalogStatus.self, forKey: .status),
            aliases: (try? container.decodeIfPresent([String].self, forKey: .aliases)) ?? [],
            note: try? container.decodeIfPresent(String.self, forKey: .note),
            requestedByHousehold: (try? container.decodeIfPresent(Bool.self, forKey: .requestedByHousehold)) ?? false,
            requests: (try? container.decodeIfPresent(Int.self, forKey: .requests)) ?? 0)
    }

    /// For previews and the optimistic row after a request is sent.
    init(
        key: String, name: String, kind: ShoppingStoreKind, status: ShoppingCatalogStatus, aliases: [String] = [],
        note: String? = nil, requestedByHousehold: Bool = false, requests: Int = 0
    ) {
        self.key = key
        self.name = name
        self.kind = kind
        self.status = status
        self.aliases = aliases
        self.note = note
        self.requestedByHousehold = requestedByHousehold
        self.requests = requests
    }
}

nonisolated struct ShoppingCatalogList: Decodable, Sendable {
    let items: [ShoppingCatalogItem]
}

/// A store this household asked for (`.../shopping/requests`).
nonisolated struct ShoppingStoreRequest: Decodable, Hashable, Sendable, Identifiable {
    let id: String
    /// `nil` when the member typed a name the catalog doesn't have.
    let key: String?
    let name: String
    let status: ShoppingCatalogStatus
    let note: String?
    let requestedBy: String
    let requestedAt: Date
    /// The store location picked from nearby stores, when there was one.
    var place: ShoppingStorePlace? = nil

    private enum CodingKeys: String, CodingKey {
        case id, key, name, status, note, requestedBy, requestedAt, place
    }
}

/// One store location: its name and street address.
nonisolated struct ShoppingStorePlace: Codable, Hashable, Sendable {
    let name: String
    let address: String
}

nonisolated struct ShoppingStoreRequestList: Decodable, Sendable {
    let items: [ShoppingStoreRequest]
}

/// The `{"request": …}` envelope `POST .../shopping/requests` answers with.
nonisolated struct ShoppingStoreRequestEnvelope: Decodable, Sendable {
    let request: ShoppingStoreRequest
}

/// The body of `POST .../shopping/requests`: a catalog `key`, or a `name` the member typed.
nonisolated struct CreateShoppingStoreRequest: Encodable, Equatable, Sendable {
    var key: String?
    var name: String?
    var note: String?
    /// How the member found it: `catalog`, `nearby`, or `typed`. `nil` lets the API decide.
    var source: String? = nil
    /// The location picked from nearby stores.
    var place: ShoppingStorePlace? = nil

    /// Asks for a store picked from the stores near the household.
    static func nearby(_ store: NearbyGroceryStore) -> CreateShoppingStoreRequest {
        CreateShoppingStoreRequest(
            key: nil, name: String(store.name.prefix(ShoppingRequestLimits.maxNameLength)), note: nil,
            source: "nearby",
            place: ShoppingStorePlace(name: String(store.name.prefix(100)), address: String(store.address.prefix(200))))
    }

    /// Asks for a catalog entry.
    static func key(_ key: String, note: String? = nil) -> CreateShoppingStoreRequest {
        CreateShoppingStoreRequest(key: key, name: nil, note: Self.trimmedNote(note))
    }

    /// Asks for a store by the name the member typed, the last resort.
    static func name(_ name: String, note: String? = nil) -> CreateShoppingStoreRequest {
        CreateShoppingStoreRequest(
            key: nil,
            name: String(
                name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(
                    ShoppingRequestLimits.maxNameLength)),
            note: Self.trimmedNote(note), source: "typed")
    }

    /// The note within the API's limit, or `nil` when it's blank.
    private static func trimmedNote(_ note: String?) -> String? {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : String(trimmed.prefix(ShoppingRequestLimits.maxNoteLength))
    }

    private enum CodingKeys: String, CodingKey {
        case key, name, note, source, place
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(key, forKey: .key)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(note, forKey: .note)
        try container.encodeIfPresent(source, forKey: .source)
        try container.encodeIfPresent(place, forKey: .place)
    }
}

/// What every household asked DinnerOS to add, totalled per store
/// (`GET /shopping/requests/summary`). Only the people who run DinnerOS can read it.
nonisolated struct StoreRequestSummary: Decodable, Sendable {
    let items: [StoreRequestTally]
    let households: Int
    let custom: Int
}

/// One store's requests across households.
nonisolated struct StoreRequestTally: Decodable, Hashable, Sendable, Identifiable {
    let key: String
    let name: String
    let status: ShoppingCatalogStatus
    let inCatalog: Bool
    /// A name someone typed that matched no known store, to match up by hand.
    let custom: Bool
    let households: Int
    let sources: [String: Int]
    let places: [ShoppingStorePlace]
    let notes: [String]
    let lastRequestedAt: Date

    var id: String { key }

    /// "2 picked nearby · 1 from the list · 1 typed"
    var sourceSummary: String {
        var parts: [String] = []
        if let n = sources["nearby"], n > 0 { parts.append(String(localized: "\(n) picked nearby")) }
        if let n = sources["catalog"], n > 0 { parts.append(String(localized: "\(n) from the list")) }
        if let n = sources["typed"], n > 0 { parts.append(String(localized: "\(n) typed")) }
        return parts.joined(separator: " · ")
    }
}
