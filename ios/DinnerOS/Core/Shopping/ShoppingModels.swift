import Foundation

/// Provider keys (`ShoppingProvider` path parameter). Phase 8a hands lists to Walmart only.
nonisolated enum ShoppingProviderKey {
    static let walmart = "walmart"
    /// The Kroger family of stores; the API names the banner (Fry's).
    static let kroger = "kroger"
    /// Instacart: the list becomes a page on Instacart, where the member picks the store.
    static let instacart = "instacart"
}

/// The API's shopping limits, mirrored for input validation.
nonisolated enum ShoppingLimits {
    /// A line's package count, and a confirmed line's.
    static let packages = 1...99
    /// `checkedOffKeys`, `excludeKeys`, and `lines` each hold at most this many entries.
    static let maxKeys = 300
    static let maxDisplayNameLength = 100
    static let maxStoreNumberLength = 6
    static let maxStoreNameLength = 100
}

// MARK: - Providers and store

/// What a provider can do (`ShoppingCapabilities`).
nonisolated struct ShoppingCapabilities: Decodable, Hashable, Sendable {
    /// How a list is handed off, for example `cart_link`.
    let handoff: String
    let pasteProductLink: Bool
    let storeID: Bool
    /// A member signs in to the store before the cart can be filled (Kroger).
    let customerAccount: Bool

    init(handoff: String, pasteProductLink: Bool, storeID: Bool, customerAccount: Bool = false) {
        self.handoff = handoff
        self.pasteProductLink = pasteProductLink
        self.storeID = storeID
        self.customerAccount = customerAccount
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        handoff = try container.decode(String.self, forKey: .handoff)
        pasteProductLink = try container.decode(Bool.self, forKey: .pasteProductLink)
        storeID = try container.decode(Bool.self, forKey: .storeID)
        customerAccount = try container.decodeIfPresent(Bool.self, forKey: .customerAccount) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case handoff, pasteProductLink, customerAccount
        case storeID = "storeId"
    }
}

/// An enabled shopping provider (`ShoppingProvider`).
nonisolated struct ShoppingProvider: Decodable, Hashable, Sendable, Identifiable {
    let key: String
    let name: String
    /// Handoff links carry affiliate tracking, so the commission disclosure must be shown.
    let affiliateTracked: Bool
    let capabilities: ShoppingCapabilities
    /// The API's words for the commission, shown next to the store's button; `nil` from an older
    /// API or when links aren't tracked.
    var affiliateDisclosure: String? = nil
    /// The store brands the provider serves when it serves several ("Fry's", "Ralphs"); `name`
    /// is then the family's ("Kroger"). `nil` for one brand (decision 652).
    var banners: [String]? = nil

    var id: String { key }

    /// "Fry's, Ralphs, and King Soopers", or the first three and how many more; `nil` for one
    /// brand.
    var bannerSummary: String? {
        guard let banners, banners.count > 1 else { return nil }
        if banners.count <= 3 { return banners.formatted(.list(type: .and)) }
        let more = banners.count - 3
        return String(localized: "\(banners.prefix(3).joined(separator: ", ")), and \(more) more")
    }

    /// Whether this build can hand a list off to the provider: Walmart cart links, or a Kroger
    /// store's cart filled by the API.
    var isSupported: Bool {
        (key == ShoppingProviderKey.walmart && capabilities.handoff == "cart_link")
            || (key == ShoppingProviderKey.kroger && writesCart)
            || (key == ShoppingProviderKey.instacart && opensListPage)
    }

    /// The API makes a page of the list on the store's site (Instacart): products are matched
    /// there by name, so nothing is saved per ingredient and the store is picked there.
    var opensListPage: Bool { capabilities.handoff == "list_page" }

    /// The API adds the list to the member's signed-in cart itself; the link only opens it.
    var writesCart: Bool { capabilities.handoff == "cart_write" }
}

nonisolated struct ShoppingProviderList: Decodable, Sendable {
    let items: [ShoppingProvider]
}

/// The household's provider and store (`ShoppingSettings`). Every field is `nil` until set.
nonisolated struct ShoppingSettings: Decodable, Hashable, Sendable {
    /// The default store, which weeks shop at unless a week picks another.
    let provider: String?
    let storeID: String?
    /// The picked store's name, from the store finder.
    let storeName: String?
    /// The store brand the household shops at ("Ralphs"), set from its store; `nil` from an
    /// older API or before a store is picked (decision 652).
    var providerName: String? = nil
    /// Every store the household set up, the default among them (decision 653).
    var stores: [ShoppingStoreChoice] = []
    /// Weeks that shop at a store other than the default.
    var trips: [ShoppingTripStore] = []
    let updatedBy: String?
    let updatedAt: Date?

    init(
        provider: String?, storeID: String?, storeName: String? = nil, providerName: String? = nil,
        stores: [ShoppingStoreChoice]? = nil, trips: [ShoppingTripStore] = [], updatedBy: String?, updatedAt: Date?
    ) {
        self.provider = provider
        self.storeID = storeID
        self.storeName = storeName
        self.providerName = providerName
        self.stores =
            stores ?? Self.oneStore(provider: provider, storeID: storeID, storeName: storeName, name: providerName)
        self.trips = trips
        self.updatedBy = updatedBy
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        storeID = try c.decodeIfPresent(String.self, forKey: .storeID)
        storeName = try c.decodeIfPresent(String.self, forKey: .storeName)
        providerName = try c.decodeIfPresent(String.self, forKey: .providerName)
        updatedBy = try c.decodeIfPresent(String.self, forKey: .updatedBy)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        // An older API names one store; it is the household's only one.
        stores =
            try c.decodeIfPresent([ShoppingStoreChoice].self, forKey: .stores)
            ?? Self.oneStore(provider: provider, storeID: storeID, storeName: storeName, name: providerName)
        trips = try c.decodeIfPresent([ShoppingTripStore].self, forKey: .trips) ?? []
    }

    /// The household's entry for `provider`, when it set that store up.
    func store(for provider: String) -> ShoppingStoreChoice? {
        stores.first { $0.provider == provider }
    }

    /// The store `week` shops at: the week's pick while that store is set up, else the default.
    func tripProvider(week: String) -> String? {
        if let trip = trips.first(where: { $0.week == week }), store(for: trip.provider) != nil {
            return trip.provider
        }
        return provider
    }

    private static func oneStore(
        provider: String?, storeID: String?, storeName: String?, name: String?
    ) -> [ShoppingStoreChoice] {
        guard let provider else { return [] }
        return [
            ShoppingStoreChoice(
                provider: provider, providerName: name ?? "", storeID: storeID, storeName: storeName, isDefault: true)
        ]
    }

    private enum CodingKeys: String, CodingKey {
        case provider, storeName, providerName, stores, trips
        case storeID = "storeId"
        case updatedBy, updatedAt
    }
}

/// One store a household set up.
nonisolated struct ShoppingStoreChoice: Decodable, Hashable, Sendable, Identifiable {
    let provider: String
    /// What the app calls the store: "Walmart", "Fry's", "Ralphs".
    let providerName: String
    let storeID: String?
    let storeName: String?
    var banner: String? = nil
    let isDefault: Bool

    var id: String { provider }

    private enum CodingKeys: String, CodingKey {
        case provider, providerName, storeName, banner, isDefault
        case storeID = "storeId"
    }
}

/// The store one week shops at, when it isn't the default.
/// A week's store picked without a connection, waiting to be sent. `provider` is `nil` to go
/// back to the default store.
nonisolated struct PendingTripStore: Codable, Hashable, Sendable {
    let householdID: String
    let week: String
    let provider: String?
}

nonisolated struct ShoppingTripStore: Codable, Hashable, Sendable {
    let week: String
    let provider: String
}

/// The body of `PUT .../settings/default` and `PUT .../weeks/{week}/store`; `nil` goes back to
/// the default.
nonisolated struct ShoppingStoreProviderRequest: Encodable, Equatable, Sendable {
    let provider: String?

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(provider, forKey: .provider)
    }

    private enum CodingKeys: String, CodingKey { case provider }
}

/// The body of `PUT .../shopping/settings`. A `nil` store is sent as `null`, which clears it.
nonisolated struct UpdateShoppingSettingsRequest: Encodable, Equatable, Sendable {
    var provider: String
    var storeID: String?
    /// The picked store's name, kept for display.
    var storeName: String?
    /// False sets the store up without making it the default.
    var makeDefault = true

    private enum CodingKeys: String, CodingKey {
        case provider, storeName, makeDefault
        case storeID = "storeId"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(provider, forKey: .provider)
        try container.encodeIfPresent(storeName, forKey: .storeName)
        // Absent means true to the API, as before several stores.
        if !makeDefault {
            try container.encode(false, forKey: .makeDefault)
        }
        if let storeID {
            try container.encode(storeID, forKey: .storeID)
        } else {
            try container.encodeNil(forKey: .storeID)
        }
    }
}

/// A typed Walmart store number: 1–6 digits. The API drops leading zeros.
nonisolated enum ShoppingStoreNumber {
    /// The trimmed number, or `nil` when the text is empty.
    static func normalized(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Why `text` can't be sent, or `nil` when it's empty or valid.
    static func error(_ text: String) -> String? {
        guard let number = normalized(text) else { return nil }
        let isValid =
            number.count <= ShoppingLimits.maxStoreNumberLength && number.allSatisfy { $0.isASCII && $0.isNumber }
        return isValid ? nil : String(localized: "A store number is 1 to 6 digits.")
    }
}

// MARK: - Saved products

/// An exact amount with display text (`ShoppingAmount`).
nonisolated struct ShoppingAmount: Decodable, Hashable, Sendable {
    /// Exact, as `"n"` or `"n/d"`.
    let quantity: String
    let quantityValue: Double
    /// A DinnerOS unit code.
    let unit: String
    let text: String
}

/// How a saved product names the provider's product: the pasted link, or the item ID.
nonisolated enum ShoppingProductReference: Equatable, Sendable {
    case url(String)
    case itemID(String)
}

nonisolated struct ShoppingPackageSizeInput: Encodable, Equatable, Sendable {
    /// Exact, as produced by `PantryQuantity.parse`.
    var quantity: String
    var unit: String
}

/// The body of `PUT .../preferences/{ingredientKey}`. A `nil` package size is sent as `null`
/// (unknown), and a `nil` ingredient name is omitted (the API's default).
nonisolated struct ShoppingPreferenceRequest: Encodable, Equatable, Sendable {
    var product: ShoppingProductReference
    var displayName: String
    var packageSize: ShoppingPackageSizeInput?
    var ingredientName: String?
    /// One package's price. `.keep` omits the key, so the stored price stays.
    var price: FieldChange<Int> = .keep
    /// The recipe a product is saved for alone ("Just for Tacos"), with a per-recipe key.
    var recipeName: String? = nil
    /// Makes it the product every recipe uses: the API removes the per-recipe ones.
    var everyRecipe = false

    private enum CodingKeys: String, CodingKey {
        case productURL = "productUrl"
        case productID = "productId"
        case displayName, packageSize, ingredientName
        case price = "priceCents"
        case recipeName, everyRecipe
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch product {
        case .url(let url): try container.encode(url, forKey: .productURL)
        case .itemID(let id): try container.encode(id, forKey: .productID)
        }
        try container.encode(displayName, forKey: .displayName)
        if let packageSize {
            try container.encode(packageSize, forKey: .packageSize)
        } else {
            try container.encodeNil(forKey: .packageSize)
        }
        try container.encodeIfPresent(ingredientName, forKey: .ingredientName)
        try container.encodeChange(price, forKey: .price)
        try container.encodeIfPresent(recipeName, forKey: .recipeName)
        if everyRecipe {
            try container.encode(true, forKey: .everyRecipe)
        }
    }
}

/// The product a household buys for an ingredient (`ShoppingPreference`).
nonisolated struct ShoppingPreference: Decodable, Hashable, Sendable, Identifiable {
    let id: String
    let provider: String
    let ingredientKey: String
    /// `nil` for a `name:` key.
    let ingredientID: String?
    let ingredientName: String
    let productID: String
    /// Rebuilt by the API from the item ID, never the pasted text.
    let productURLString: String
    let displayName: String
    /// `nil` when unknown.
    let packageSize: ShoppingAmount?
    let createdBy: String
    let createdAt: Date
    let updatedBy: String
    let updatedAt: Date
    /// One package's price; `nil` when unknown or from a server without prices.
    var priceCents: Int? = nil
    var priceUpdatedAt: Date? = nil
    /// Who set the price: `member`, or `provider` (Walmart's price at a check).
    var priceSource: String? = nil
    /// The latest check a phone reported for this product; `nil` until one is.
    var check: ShoppingProductCheckState? = nil
    /// That check found the product gone from Walmart; `nil` from an older server.
    var needsRechoosingFlag: Bool? = nil
    /// A member flagged it while cooking to pick a different one; `nil` from an older server.
    var changeRequested: Bool? = nil
    /// The note on that flag ("Get lo mein noodles"); `nil` when none or from an older server.
    var changeNote: String? = nil
    /// Set on a product chosen for one recipe only; `nil` on the household's usual one.
    var recipeID: String? = nil
    var recipeName: String? = nil
    /// "Just for Tacos" from the API, or `nil`.
    var note: String? = nil

    /// Gone from Walmart at the last check: it can't go in a cart until it's re-chosen.
    var needsRechoosing: Bool { needsRechoosingFlag ?? false }

    private enum CodingKeys: String, CodingKey {
        case id, provider, ingredientKey
        case ingredientID = "ingredientId"
        case ingredientName
        case productID = "productId"
        case productURLString = "productUrl"
        case displayName, packageSize, createdBy, createdAt, updatedBy, updatedAt, priceCents, priceUpdatedAt
        case priceSource, check, changeRequested, changeNote
        case needsRechoosingFlag = "needsRechoosing"
        case recipeID = "recipeId"
        case recipeName, note
    }
}

/// A saved product's latest check on Walmart, as a phone reported it.
nonisolated struct ShoppingProductCheckState: Decodable, Hashable, Sendable {
    let status: String
    let checkedAt: Date
    var name: String? = nil
    var priceCents: Int? = nil
}

/// The product check a line or exclusion went with.
nonisolated struct ShoppingLineCheck: Decodable, Hashable, Sendable {
    let status: String
    let checkedAt: Date
    var decision: String? = nil
    /// The saved product's last recorded check, not one reported with the request.
    var saved: Bool? = nil
}

nonisolated struct ShoppingPreferenceList: Decodable, Sendable {
    let items: [ShoppingPreference]
}

/// Saved Products, split so what needs attention comes first: products no longer on Walmart,
/// then those still missing a package size.
nonisolated struct SavedProductGroups: Equatable, Sendable {
    /// Gone from Walmart at the last check, in the given order.
    let needsRechoosing: [ShoppingPreference]
    /// No package size saved, in the given order.
    let needsPackageSize: [ShoppingPreference]
    /// Everything else, in the given order.
    let complete: [ShoppingPreference]

    init(_ preferences: [ShoppingPreference]) {
        needsRechoosing = preferences.filter(\.needsRechoosing)
        let rest = preferences.filter { !$0.needsRechoosing }
        needsPackageSize = rest.filter { $0.packageSize == nil }
        complete = rest.filter { $0.packageSize != nil }
    }
}

/// What a Check Amount warning's fix does to the product's package size.
nonisolated enum ShoppingPackageSizeFix: Equatable, Sendable {
    /// No size is saved.
    case add
    /// A size is saved, but the recipe's amount can't be measured against it.
    case change

    var title: String {
        switch self {
        case .add: String(localized: "Add Package Size")
        case .change: String(localized: "Change Package Size")
        }
    }
}

// MARK: - Match and handoff

/// One selected line of a match or handoff request.
nonisolated struct ShoppingLineSelection: Encodable, Equatable, Sendable {
    var ingredientKey: String
    /// Overrides the computed package count; omitted to keep it.
    var packages: Int?
}

/// The body of `POST .../match` and `POST .../handoffs`. `nil` fields are omitted.
nonisolated struct ShoppingMatchRequest: Encodable, Equatable, Sendable {
    /// Exactly these lines are candidates, whatever their status.
    var lines: [ShoppingLineSelection]?
    var checkedOffKeys: [String]?
    var excludeKeys: [String]?
    /// The phone's checks of the products this cart sends, with the member's decisions.
    var productChecks: [ShoppingProductCheckReport]?

    private enum CodingKeys: String, CodingKey {
        case lines, checkedOffKeys, excludeKeys, productChecks
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(lines, forKey: .lines)
        try container.encodeIfPresent(checkedOffKeys, forKey: .checkedOffKeys)
        try container.encodeIfPresent(excludeKeys, forKey: .excludeKeys)
        try container.encodeIfPresent(productChecks, forKey: .productChecks)
    }
}

/// Why a line's package count needs checking. Unknown values decode as-is.
nonisolated struct ShoppingCheckReason: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let unitNotConvertible = ShoppingCheckReason(rawValue: "unit_not_convertible")
    static let noPackageSize = ShoppingCheckReason(rawValue: "no_package_size")
    static let packageCountCapped = ShoppingCheckReason(rawValue: "package_count_capped")
}

nonisolated struct ShoppingLineConfirmationStatus: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let pending = ShoppingLineConfirmationStatus(rawValue: "pending")
    static let confirmed = ShoppingLineConfirmationStatus(rawValue: "confirmed")
    static let skipped = ShoppingLineConfirmationStatus(rawValue: "skipped")
}

/// What a member said about a handed-off line (`ShoppingLineConfirmation`).
nonisolated struct ShoppingLineConfirmation: Decodable, Hashable, Sendable {
    let status: ShoppingLineConfirmationStatus
    let packages: Int?
    let purchaseID: String?
    let confirmedAt: Date?
    let skippedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case status, packages
        case purchaseID = "purchaseId"
        case confirmedAt, skippedAt
    }
}

/// The saved product a line matched.
nonisolated struct ShoppingLineProduct: Decodable, Hashable, Sendable {
    let productID: String
    let displayName: String
    let productURLString: String
    let packageSize: ShoppingAmount?
    /// A member flagged this product while cooking: pick a different one. Older servers leave it out.
    var changeRequested = false
    /// What they want instead, in their words ("Get lo mein noodles"); empty when they didn't say.
    var changeNote = ""

    private enum CodingKeys: String, CodingKey {
        case productID = "productId"
        case displayName
        case productURLString = "productUrl"
        case packageSize, changeRequested, changeNote
    }

    init(
        productID: String, displayName: String, productURLString: String, packageSize: ShoppingAmount?,
        changeRequested: Bool = false
    ) {
        self.productID = productID
        self.displayName = displayName
        self.productURLString = productURLString
        self.packageSize = packageSize
        self.changeRequested = changeRequested
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        productID = try container.decode(String.self, forKey: .productID)
        displayName = try container.decode(String.self, forKey: .displayName)
        productURLString = try container.decode(String.self, forKey: .productURLString)
        packageSize = try container.decodeIfPresent(ShoppingAmount.self, forKey: .packageSize)
        changeRequested = container.decodeLenientBool(forKey: .changeRequested) ?? false
        changeNote = (try? container.decode(String.self, forKey: .changeNote)) ?? ""
    }
}

/// A grocery line with a saved product (`ShoppingHandoffLine`).
nonisolated struct ShoppingHandoffLine: Decodable, Hashable, Sendable, Identifiable {
    /// Stable within one match or handoff only, for example `l1`.
    let id: String
    let ingredientKey: String
    let ingredientID: String?
    let name: String
    let category: String
    let amounts: [ShoppingAmount]
    let quantityText: String
    let unquantified: Bool
    let groceryStatus: GroceryItemStatus
    let product: ShoppingLineProduct
    let computedPackages: Int
    /// What the cart link asks for.
    let packages: Int
    let packagesOverridden: Bool
    let checkAmount: Bool
    let reason: ShoppingCheckReason?
    /// For example "Check amount: 4 cloves doesn't convert to a 3 ct package".
    let reasonText: String?
    /// For example "3 × 16 oz covers 36 oz", or "1 × 1 ct covers this week (4 cloves)".
    let coverageText: String
    /// The rule the count was computed under: `per_week` or `per_amount`.
    let coverage: String
    /// True when one package is assumed to cover the week because the need couldn't be
    /// measured against it. `checkAmount` is false in that case.
    let coversWeek: Bool
    /// What to search for to find this product again.
    let searchTerms: ShoppingSearchTerms
    /// `nil` on a match.
    let confirmation: ShoppingLineConfirmation?
    /// On a match, what the week's Walmart hand-off already put in the cart for this line.
    /// `nil` when nothing has been sent this week, and on stored handoffs.
    var cart: ShoppingLineCart? = nil
    /// The planned recipes this line is for; `nil` from a server that doesn't send them.
    var recipeRefs: [GroceryRecipe]? = nil
    /// What was paid for the line, all its packages together; `nil` until someone adds it.
    var priceCents: Int? = nil
    /// Whether a confirmed line became a pantry purchase; `nil` until confirmed.
    var pantry: ShoppingLinePantry? = nil
    /// The line split by meal; `nil` on a stored handoff and from a server without meal grouping.
    var shareRefs: [GroceryShare]? = nil
    /// The product check the line went with; `nil` when none was reported.
    var check: ShoppingLineCheck? = nil
    /// Added by hand and needed by no meal (decision 651); `nil` from an older server.
    var addedRef: Bool? = nil
    /// Other names the household said are this item (decision 661); `nil` from an older server.
    var alsoCalledRefs: [SameItemName]? = nil
    /// Where Change Product can save ("Just for Tacos", "Every Recipe"); `nil` from an older
    /// server.
    var productChoices: ShoppingProductChoices? = nil

    /// An item a member added, which can be taken off the list.
    var isAdded: Bool { addedRef ?? false }

    var alsoCalled: [SameItemName] { alsoCalledRefs ?? [] }

    /// Walmart had it out of stock for pickup and delivery at the check. It still goes in.
    var mayBeUnavailable: Bool { check?.status == WalmartProductStatus.unavailable.rawValue }

    /// Sent without a check because the member chose Send Anyway.
    var sentAnyway: Bool { check?.decision == ProductCheckDecision.sendAnyway.rawValue }

    /// The planned recipes this line is for, sorted by name. Empty for an extra, and on
    /// handoffs stored before the API recorded them.
    var recipes: [GroceryRecipe] { recipeRefs ?? [] }

    /// Each meal's part of the line. The line is still one purchase with one package count.
    var shares: [GroceryShare] { shareRefs ?? [] }

    /// Packages already in the Walmart cart.
    var sentPackages: Int { cart?.sentPackages ?? 0 }

    /// Sent before and not wanted in larger numbers, as the API matched it: the Shop tab lists
    /// it under "In Walmart Cart".
    var isInCart: Bool {
        guard let cart else { return false }
        return cart.sentPackages > 0 && cart.addPackages == 0
    }

    /// How a Check Amount warning is fixed from the Shop tab: every reason but a capped count
    /// is about the product's package size, so the warning opens the product focused on it.
    /// `nil` when there's no warning or the size can't fix it.
    var packageSizeFix: ShoppingPackageSizeFix? {
        guard checkAmount else { return nil }
        switch reason {
        case .noPackageSize?: return .add
        case .unitNotConvertible?: return .change
        default: return nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, ingredientKey
        case ingredientID = "ingredientId"
        case name, category, amounts, quantityText, unquantified, groceryStatus, product, computedPackages, packages,
            packagesOverridden, checkAmount, reason, reasonText, coverageText, coverage, coversWeek, searchTerms,
            confirmation, cart
        case recipeRefs = "recipes"
        case priceCents, pantry
        case shareRefs = "shares"
        case check
        case addedRef = "added"
        case alsoCalledRefs = "alsoCalled"
        case productChoices
    }
}

/// Where a line's product can be changed: for one of the meals that use the ingredient, or for
/// every recipe (`productChoices`). A line under a per-recipe key (`<ingredientKey>@<recipeId>`)
/// is that meal's own product.
nonisolated struct ShoppingProductChoices: Decodable, Hashable, Sendable {
    /// One meal a product can be chosen for alone.
    struct Recipe: Decodable, Hashable, Sendable {
        let recipeID: String
        let recipeName: String
        /// The saved-product key for this meal's own product.
        let key: String

        private enum CodingKeys: String, CodingKey {
            case recipeID = "recipeId"
            case recipeName, key
        }
    }

    /// The ingredient's own key: saved with `everyRecipe`, it's the product every recipe uses.
    let ingredientKey: String
    /// The meals this week that can each have their own product, in plan order.
    let recipes: [Recipe]
    /// The meal this line's product was chosen for; `nil` on the household's usual product.
    var forRecipe: GroceryRecipe? = nil
    /// "Just for Tacos", or `nil`.
    var note: String? = nil
}

/// What confirming a line did to the pantry. Unknown values decode as-is.
nonisolated struct ShoppingLinePantry: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// A pantry purchase with leftovers that count down as meals are cooked.
    static let tracked = ShoppingLinePantry(rawValue: "tracked")
    /// A fresh item used up this week, so no purchase was recorded.
    static let notTracked = ShoppingLinePantry(rawValue: "not_tracked")

    /// "Used this week" or "Added to pantry"; `nil` for a value this build doesn't know.
    var text: String? {
        switch self {
        case .tracked: String(localized: "Added to pantry")
        case .notTracked: String(localized: "Used this week")
        default: nil
        }
    }
}

/// What a match line already has in the Walmart cart (`ShoppingLineCart`). A cart link can only
/// add, so what went down is removed by the member in the Walmart app.
nonisolated struct ShoppingLineCart: Decodable, Hashable, Sendable {
    let sentPackages: Int
    let addPackages: Int
    let removePackages: Int
}

/// Why a product in the cart isn't one of the match's lines. Unknown values decode as-is.
nonisolated struct ShoppingSentReason: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let notOnList = ShoppingSentReason(rawValue: "not_on_list")
    static let productChanged = ShoppingSentReason(rawValue: "product_changed")
    static let notIncluded = ShoppingSentReason(rawValue: "not_included")
}

/// A product the week's hand-off put in the cart that isn't a match line (`ShoppingSentLine`).
nonisolated struct ShoppingSentLine: Decodable, Hashable, Sendable, Identifiable {
    let ingredientKey: String
    let name: String
    let product: ShoppingLineProduct
    let sentPackages: Int
    let removePackages: Int
    let reason: ShoppingSentReason
    /// The API's display text, for example "No longer on the list; remove 2 in the Walmart app".
    let text: String

    var id: String { "\(ingredientKey)|\(product.productID)" }
}

/// What the week's current hand-off put in the cart (`ShoppingCartState`).
nonisolated struct ShoppingCartState: Decodable, Hashable, Sendable {
    let handoffID: String
    let sentAt: Date
    let other: [ShoppingSentLine]

    private enum CodingKeys: String, CodingKey {
        case handoffID = "handoffId"
        case sentAt, other
    }
}

/// The search the API suggests for a grocery line (`ShoppingSearchTerms`).
///
/// These are words to search Walmart with, not results: DinnerOS has no product-search API, so
/// it can't filter `avoid` out itself and shows it to the member instead.
nonisolated struct ShoppingSearchTerms: Decodable, Hashable, Sendable {
    /// What to search for, for example "fresh whole Garlic".
    let query: String
    /// The words added ahead of the ingredient name, for example ["fresh", "whole"]. Empty when
    /// the category has no bias, or the name already states a form ("Garlic Powder").
    let qualifiers: [String]
    /// Wrong-form products to skip, for example ["powder", "minced", "dried"].
    let avoid: [String]
    /// One sentence explaining the bias, or empty when none was applied.
    let why: String

    /// For a line the API didn't send terms for, such as a saved product opened from the
    /// Saved Products screen.
    static func plain(_ name: String) -> ShoppingSearchTerms {
        ShoppingSearchTerms(query: name, qualifiers: [], avoid: [], why: "")
    }
}

/// Why a grocery line isn't in the cart (`ShoppingExcludedLine.reason`). Unknown values decode as-is.
nonisolated struct ShoppingExclusionReason: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let inPantry = ShoppingExclusionReason(rawValue: "in_pantry")
    static let pantryHint = ShoppingExclusionReason(rawValue: "pantry_hint")
    static let houseMade = ShoppingExclusionReason(rawValue: "house_made")
    /// Frozen pantry stock covers it, so the cart leaves it alone.
    static let inFreezer = ShoppingExclusionReason(rawValue: "in_freezer")
    static let checkedOff = ShoppingExclusionReason(rawValue: "checked_off")
    static let excluded = ShoppingExclusionReason(rawValue: "excluded")
    static let notSelected = ShoppingExclusionReason(rawValue: "not_selected")
    /// No saved product yet: the line needs one chosen.
    static let noProduct = ShoppingExclusionReason(rawValue: "no_product")
    static let notOnList = ShoppingExclusionReason(rawValue: "not_on_list")
    /// The household left it out (`skipScope` says how). Never sent; shown struck through under
    /// its meal so it can be put back.
    static let skipped = ShoppingExclusionReason(rawValue: "skipped")
    /// The check found the saved product gone from Walmart. Never sent; it needs re-choosing or
    /// leaving out.
    static let productGone = ShoppingExclusionReason(rawValue: "product_gone")
    /// The check couldn't read the saved product and the member hasn't decided.
    static let productUnverified = ShoppingExclusionReason(rawValue: "product_unverified")
    /// Left out of this cart by the member: gone, or couldn't be checked.
    static let leftOutGone = ShoppingExclusionReason(rawValue: "left_out_gone")
    static let leftOutUnverified = ShoppingExclusionReason(rawValue: "left_out_unverified")

    /// No hand-off until the member decides about the line.
    var needsDecision: Bool { self == .productGone || self == .productUnverified }
}

/// A grocery line left out of the cart (`ShoppingExcludedLine`).
nonisolated struct ShoppingExcludedLine: Decodable, Hashable, Sendable, Identifiable {
    let ingredientKey: String
    let ingredientID: String?
    /// Empty for `not_on_list`.
    let name: String
    let category: String
    let amounts: [ShoppingAmount]
    let quantityText: String
    let unquantified: Bool
    let groceryStatus: GroceryItemStatus?
    let reason: ShoppingExclusionReason
    /// The API's display text, for example "Choose a Walmart product".
    let text: String
    /// What to search for when choosing a product for this line.
    let searchTerms: ShoppingSearchTerms
    /// The meals the line is for; `nil` from a server that doesn't send them.
    var recipeRefs: [GroceryRecipe]? = nil
    var shareRefs: [GroceryShare]? = nil
    /// How a `skipped` line was left out; `nil` otherwise.
    var skipScope: GrocerySkipScope? = nil
    /// The saved product and its check, on a line excluded because of that check.
    var product: ShoppingLineProduct? = nil
    var check: ShoppingLineCheck? = nil
    /// As on `ShoppingHandoffLine`.
    var addedRef: Bool? = nil
    var alsoCalledRefs: [SameItemName]? = nil
    var productChoices: ShoppingProductChoices? = nil

    var recipes: [GroceryRecipe] { recipeRefs ?? [] }
    var shares: [GroceryShare] { shareRefs ?? [] }
    var isAdded: Bool { addedRef ?? false }
    var alsoCalled: [SameItemName] { alsoCalledRefs ?? [] }

    var id: String { "\(reason.rawValue)|\(ingredientKey)|\(skipScope?.rawValue ?? "")" }

    private enum CodingKeys: String, CodingKey {
        case ingredientKey
        case ingredientID = "ingredientId"
        case name, category, amounts, quantityText, unquantified, groceryStatus, reason, text, searchTerms
        case recipeRefs = "recipes"
        case shareRefs = "shares"
        case skipScope, product, check
        case addedRef = "added"
        case alsoCalledRefs = "alsoCalled"
        case productChoices
    }
}

/// One add-to-cart link (`ShoppingCartLink`). Open them in order; each fills the same cart.
nonisolated struct ShoppingCartLink: Decodable, Hashable, Sendable {
    let urlString: String
    let lineIDs: [String]
    /// Distinct products in the link.
    let itemCount: Int

    var url: URL? { URL(string: urlString) }

    private enum CodingKeys: String, CodingKey {
        case urlString = "url"
        case lineIDs = "lineIds"
        case itemCount
    }
}

/// Response to `POST .../match` (`ShoppingProposal`): nothing is stored.
nonisolated struct ShoppingProposal: Decodable, Hashable, Sendable {
    let provider: String
    let week: String
    let storeID: String?
    /// Lines with a saved product, in aisle order.
    let lines: [ShoppingHandoffLine]
    let excluded: [ShoppingExcludedLine]
    let cartLinks: [ShoppingCartLink]
    let affiliateTracked: Bool
    /// The API's words for the commission; `nil` from an older API or when links aren't tracked.
    var affiliateDisclosure: String? = nil
    /// Set on a match once this week's list went to Walmart; `cartLinks` then add only what
    /// isn't in the cart yet.
    var cart: ShoppingCartState? = nil
    /// The week's planned recipes in plan order; `nil` on a stored handoff and from a server
    /// without meal grouping.
    var mealRefs: [GroceryMeal]? = nil

    var meals: [GroceryMeal] { mealRefs ?? [] }

    /// Lines still to send: never sent, or wanted in larger numbers than the cart holds.
    var linesToSend: [ShoppingHandoffLine] {
        lines.filter { !$0.isInCart }
    }

    /// Lines already in the Walmart cart at the matched count or more.
    var linesInCart: [ShoppingHandoffLine] {
        lines.filter(\.isInCart)
    }

    /// Products in the cart that aren't lines: off the list, replaced, or left out.
    var otherInCart: [ShoppingSentLine] {
        cart?.other ?? []
    }

    /// Lines without a saved product. The API lists them in `excluded`, not `lines`.
    var needsProduct: [ShoppingExcludedLine] {
        excluded.filter { $0.reason == .noProduct }
    }

    /// Lines whose product is gone or couldn't be checked, still waiting on a decision. They're
    /// shown under their meal.
    var needsDecision: [ShoppingExcludedLine] {
        excluded.filter { $0.reason.needsDecision }
    }

    /// Lines left out for any other reason: at home, checked off, left out because the product
    /// is gone, and so on. What the household left out on purpose isn't here; it's shown struck
    /// through under its meal. Neither are lines waiting on a decision.
    var notIncluded: [ShoppingExcludedLine] {
        excluded.filter { $0.reason != .noProduct && $0.reason != .skipped && !$0.reason.needsDecision }
    }

    /// What the household left out: for this week, always, or out of single meals.
    var leftOut: [ShoppingExcludedLine] {
        excluded.filter { $0.reason == .skipped }
    }

    private enum CodingKeys: String, CodingKey {
        case provider, week
        case storeID = "storeId"
        case lines, excluded, cartLinks, affiliateTracked, affiliateDisclosure, cart
        case mealRefs = "meals"
    }
}

nonisolated struct ShoppingHandoffStatus: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// Some line is pending.
    static let open = ShoppingHandoffStatus(rawValue: "open")
    static let done = ShoppingHandoffStatus(rawValue: "done")
}

/// A stored handoff (`ShoppingHandoff`): a proposal snapshot with an ID and confirmations.
nonisolated struct ShoppingHandoff: Decodable, Hashable, Sendable, Identifiable {
    let id: String
    let status: ShoppingHandoffStatus
    let createdBy: String
    let createdAt: Date
    let updatedAt: Date
    let proposal: ShoppingProposal

    var week: String { proposal.week }
    var lines: [ShoppingHandoffLine] { proposal.lines }
    var cartLinks: [ShoppingCartLink] { proposal.cartLinks }

    init(
        id: String, status: ShoppingHandoffStatus, createdBy: String, createdAt: Date, updatedAt: Date,
        proposal: ShoppingProposal
    ) {
        self.id = id
        self.status = status
        self.createdBy = createdBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.proposal = proposal
    }

    private enum CodingKeys: String, CodingKey {
        case id, status, createdBy, createdAt, updatedAt
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            status: try container.decode(ShoppingHandoffStatus.self, forKey: .status),
            createdBy: try container.decode(String.self, forKey: .createdBy),
            createdAt: try container.decode(Date.self, forKey: .createdAt),
            updatedAt: try container.decode(Date.self, forKey: .updatedAt),
            proposal: try ShoppingProposal(from: decoder))
    }
}

nonisolated struct ShoppingHandoffList: Decodable, Sendable {
    let items: [ShoppingHandoff]
}

// MARK: - Confirm

/// One line a member says was ordered.
nonisolated struct ConfirmedOrderLine: Encodable, Equatable, Sendable {
    var lineID: String
    /// What was ordered; omitted to use the line's count.
    var packages: Int?
    /// What was paid for the line, all packages together; omitted when unknown.
    var priceCents: Int? = nil

    private enum CodingKeys: String, CodingKey {
        case lineID = "lineId"
        case packages, priceCents
    }
}

/// One line of `POST .../handoffs/{handoffId}/prices`. A `nil` price is sent as `null`,
/// which clears it.
nonisolated struct ShoppingLinePrice: Encodable, Equatable, Sendable {
    var lineID: String
    var priceCents: Int?

    private enum CodingKeys: String, CodingKey {
        case lineID = "lineId"
        case priceCents
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(lineID, forKey: .lineID)
        try container.encodeNullable(priceCents, forKey: .priceCents)
    }
}

/// The body of `POST .../handoffs/{handoffId}/prices`: at most `ShoppingLimits.maxKeys` lines.
nonisolated struct ShoppingLinePricesRequest: Encodable, Equatable, Sendable {
    var lines: [ShoppingLinePrice]
}

/// The body of `POST .../handoffs/{handoffId}/confirm`.
nonisolated enum ConfirmShoppingOrderRequest: Encodable, Equatable, Sendable {
    /// Every line that isn't skipped, at its package count.
    case all
    /// These lines; `skipRest` marks the other pending lines as not ordered.
    case lines([ConfirmedOrderLine], skipRest: Bool)

    private enum CodingKeys: String, CodingKey {
        case all, lines, skipRest
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .all:
            try container.encode(true, forKey: .all)
        case .lines(let lines, let skipRest):
            try container.encode(lines, forKey: .lines)
            if skipRest {
                try container.encode(true, forKey: .skipRest)
            }
        }
    }
}

/// A pantry purchase recorded for a confirmed line.
nonisolated struct ShoppingConfirmedPurchase: Decodable, Hashable, Sendable {
    let lineID: String
    let ingredientKey: String
    /// `false` when the line was already confirmed; the first purchase is returned.
    let created: Bool
    /// Read leniently: the order is recorded even when this build can't read the purchase.
    let purchase: PantryPurchase?
    let item: PantryItem?

    private enum CodingKeys: String, CodingKey {
        case lineID = "lineId"
        case ingredientKey, created, purchase, item
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lineID = try container.decode(String.self, forKey: .lineID)
        ingredientKey = try container.decode(String.self, forKey: .ingredientKey)
        created = try container.decode(Bool.self, forKey: .created)
        purchase = try? container.decodeIfPresent(PantryPurchase.self, forKey: .purchase)
        item = try? container.decodeIfPresent(PantryItem.self, forKey: .item)
    }
}

/// Response to `POST .../confirm`.
nonisolated struct ConfirmShoppingOrderResponse: Decodable, Hashable, Sendable {
    let handoff: ShoppingHandoff
    let purchases: [ShoppingConfirmedPurchase]
}

// MARK: - Formatting

nonisolated enum ShoppingText {
    /// The commission disclosure: the API's words when it sent them, else these.
    static func affiliateDisclosure(_ fromAPI: String?, appName: String) -> String {
        if let fromAPI, !fromAPI.isEmpty { return fromAPI }
        return String(
            localized: "\(appName) may earn a commission when you buy through this link. Your price stays the same.")
    }

    /// "1 package" or "3 packages".
    static func packages(_ count: Int) -> String {
        count == 1 ? String(localized: "1 package") : String(localized: "\(count) packages")
    }

    /// "In Walmart cart · 2".
    static func inCart(_ count: Int, store: String = "Walmart") -> String {
        String(localized: "In \(store) cart · \(count)")
    }

    /// A link can't take packages out of the cart, so the member does: "Remove 1 in the Walmart app".
    static func removeInWalmart(_ count: Int, store: String = "Walmart") -> String {
        String(localized: "Remove \(count) in the \(store) app")
    }

    /// What the next "Open in Walmart" adds to a line already in the cart: "Adds 1 more".
    static func addsMore(_ count: Int) -> String {
        String(localized: "Adds \(count) more")
    }

    /// A sent line against the count wanted now: "In Walmart cart · 2", with "Adds 1 more" or
    /// "Remove 1 in the Walmart app" when they differ.
    static func cartStatus(sent: Int, wanted: Int, store: String = "Walmart") -> String {
        if wanted > sent {
            return "\(inCart(sent, store: store)) · \(addsMore(wanted - sent))"
        }
        if wanted < sent {
            return "\(inCart(sent, store: store)) · \(removeInWalmart(sent - wanted, store: store))"
        }
        return inCart(sent, store: store)
    }

    static let everythingInCart = everythingInCart(in: "Walmart")

    static func everythingInCart(in store: String, listPage: Bool = false) -> String {
        listPage
            ? String(localized: "Everything is already on your \(store) list")
            : String(localized: "Everything is already in your \(store) cart")
    }

    /// After the API filled a signed-in cart (Fry's): "Added to your Fry's cart".
    static func addedToCart(in store: String) -> String {
        String(localized: "Added to your \(store) cart. Check out there.")
    }

    /// Under a line that went in although Walmart had it out of stock.
    static let mayBeUnavailable = String(localized: "Out of stock on Walmart. It may come back.")

    /// Under a line sent without a check.
    static let sentAnyway = String(localized: "Not checked. You chose Send Anyway.")

    /// While the phone checks products: "Checking 3 of 12 on Walmart…".
    static func checking(_ done: Int, of total: Int) -> String {
        String(localized: "Checking \(min(done + 1, total)) of \(total) on Walmart…")
    }
}
