import Foundation

/// A day of the week (`PlanDay` in `api/openapi.yaml`). Cases are Monday first, the ISO order;
/// a household's week may start on another day (`ISOWeek+Planning.swift`).
nonisolated enum PlanDay: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case mon, tue, wed, thu, fri, sat, sun

    var id: String { rawValue }

    /// The ISO index, Monday 0 through Sunday 6. For a household's order, use
    /// `position(inWeekStartingOn:)`.
    var offset: Int {
        PlanDay.allCases.firstIndex(of: self) ?? 0
    }
}

/// A plan's status (`PlanStatus`). A status from a newer server decodes as-is and is
/// treated as locked, because the app doesn't know its rules.
nonisolated struct PlanStatus: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let draft = PlanStatus(rawValue: "draft")
    static let finalized = PlanStatus(rawValue: "finalized")

    var title: String {
        switch self {
        case .draft: String(localized: "Draft")
        case .finalized: String(localized: "Finalized")
        default: rawValue.capitalized
        }
    }
}

/// The recipe snapshot stored on an entry when it was added.
nonisolated struct PlanEntryRecipe: Decodable, Hashable, Sendable {
    let id: String
    let name: String
    let imageURLString: String?
    /// An add-on planned alongside a meal, such as garlic bread with pasta. `false` from a
    /// server that doesn't mark them; `MenuStore.isAddOn` falls back to the menu's own card.
    var isAddon = false

    var imageURL: URL? { imageURLString.flatMap { URL(string: $0) } }

    fileprivate enum CodingKeys: String, CodingKey {
        case id, name, isAddon
        case imageURLString = "imageUrl"
    }
}

nonisolated extension PlanEntryRecipe {
    /// `isAddon` is additive, so it's read leniently.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            imageURLString: try container.decodeIfPresent(String.self, forKey: .imageURLString),
            isAddon: container.decodeLenient(Bool.self, forKey: .isAddon) ?? false)
    }
}

/// How an entry was added (`PlanEntry.origin`). Unknown values decode as-is.
nonisolated struct PlanEntryOrigin: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let manual = PlanEntryOrigin(rawValue: "manual")
    /// Added by accepting an Autopilot proposal.
    static let autopilot = PlanEntryOrigin(rawValue: "autopilot")
}

/// A planned recipe (`PlanEntry`).
nonisolated struct PlanEntry: Decodable, Hashable, Sendable, Identifiable {
    let id: String
    let recipe: PlanEntryRecipe
    /// `nil` when the entry is planned for the week but not a particular day.
    let day: PlanDay?
    /// `YYYY-MM-DD` in the household's time zone; `nil` when unscheduled.
    let date: String?
    let servings: Int
    let note: String
    let addedBy: String
    let addedAt: Date
    /// `nil` from a server older than Autopilot, which only had manual entries.
    var origin: PlanEntryOrigin?
    /// Protein swaps or doubles chosen for this entry; empty when it's the original recipe.
    var customizations: [PlanEntryCustomization] = []
    /// The household's "did you make it?" answer, whoever gave it, from the server; `nil` until
    /// someone answers, or from an older server.
    var outcome: MealOutcome? = nil

    var isFromAutopilot: Bool { origin == .autopilot }

    private enum CodingKeys: String, CodingKey {
        case id, recipe, day, date, servings, note, addedBy, addedAt, origin, customizations, outcome
    }
}

nonisolated extension PlanEntry {
    /// `customizations` is additive, so it's read leniently.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            recipe: try container.decode(PlanEntryRecipe.self, forKey: .recipe),
            day: try container.decodeIfPresent(PlanDay.self, forKey: .day),
            date: try container.decodeIfPresent(String.self, forKey: .date),
            servings: try container.decode(Int.self, forKey: .servings),
            note: try container.decode(String.self, forKey: .note),
            addedBy: try container.decode(String.self, forKey: .addedBy),
            addedAt: try container.decode(Date.self, forKey: .addedAt),
            origin: try container.decodeIfPresent(PlanEntryOrigin.self, forKey: .origin),
            customizations: container.decodeLossyArray(PlanEntryCustomization.self, forKey: .customizations),
            outcome: container.decodeLenient(MealOutcome.self, forKey: .outcome))
    }
}

/// A choice made for one customizable ingredient of an entry, such as swapping the protein.
nonisolated struct PlanEntryCustomization: Codable, Hashable, Sendable {
    let ingredientKey: String
    let choiceID: String
    /// For example "Ground Beef"; empty when the server didn't send one.
    var label: String = ""

    private enum CodingKeys: String, CodingKey {
        case ingredientKey
        case choiceID = "choiceId"
        case label
    }

    init(ingredientKey: String, choiceID: String, label: String = "") {
        self.ingredientKey = ingredientKey
        self.choiceID = choiceID
        self.label = label
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ingredientKey = try container.decode(String.self, forKey: .ingredientKey)
        choiceID = try container.decode(String.self, forKey: .choiceID)
        label = container.decodeLenient(String.self, forKey: .label) ?? ""
    }
}

/// Body of `PUT .../plans/{week}/entries/{entryId}/customization`. Empty `selections` resets
/// the entry to the original recipe.
nonisolated struct PlanCustomizationRequest: Encodable, Equatable, Sendable {
    struct Selection: Encodable, Hashable, Sendable {
        let ingredientKey: String
        let choiceID: String

        private enum CodingKeys: String, CodingKey {
            case ingredientKey
            case choiceID = "choiceId"
        }
    }

    let selections: [Selection]
}

/// A household's plan for one ISO week (`Plan`).
nonisolated struct Plan: Decodable, Equatable, Sendable {
    let householdID: String
    let week: String
    let startDate: String
    let endDate: String
    let status: PlanStatus
    /// In the order they were added.
    var entries: [PlanEntry]
    /// `nil` for a week nobody has planned.
    let createdAt: Date?
    let updatedAt: Date?

    /// Entries planned for `day`, or unscheduled entries when `day` is `nil`, in the
    /// order they were added.
    func entries(on day: PlanDay?) -> [PlanEntry] {
        entries.filter { $0.day == day }
    }

    private enum CodingKeys: String, CodingKey {
        case householdID = "householdId"
        case week, startDate, endDate, status, entries, createdAt, updatedAt
    }
}

/// One week in `GET .../plans?from&to` (`PlanSummary`).
nonisolated struct PlanSummary: Decodable, Equatable, Sendable, Identifiable {
    let week: String
    let startDate: String
    let status: PlanStatus
    let entryCount: Int
    let updatedAt: Date?

    var id: String { week }
}

nonisolated struct PlanListResponse: Decodable, Equatable, Sendable {
    let items: [PlanSummary]
}

/// Response to `POST .../plans/{week}/entries`.
nonisolated struct AddPlanEntryResponse: Decodable, Equatable, Sendable {
    let entry: PlanEntry
    let plan: Plan
}

/// Response to `POST .../plans/{week}/entries/{entryId}/move`: the meal in its new week, and
/// both weeks after the move.
nonisolated struct MovePlanEntryResponse: Decodable, Equatable, Sendable {
    let entry: PlanEntry
    let from: Plan
    let to: Plan
}

// MARK: - Requests

/// Body of `POST .../plans/{week}/entries/{entryId}/move`. Without a day the API keeps the
/// meal's night when it's free in the new week.
nonisolated struct MovePlanEntryRequest: Encodable, Equatable, Sendable {
    var week: String
}

/// Body of `POST .../plans/{week}/entries`. A `nil` day or empty note is omitted.
nonisolated struct NewPlanEntry: Encodable, Equatable, Sendable {
    var recipeID: String
    var day: PlanDay?
    var servings: Int
    var note: String = ""

    private enum CodingKeys: String, CodingKey {
        case recipeID = "recipeId"
        case day, servings, note
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(recipeID, forKey: .recipeID)
        try container.encodeIfPresent(day, forKey: .day)
        try container.encode(servings, forKey: .servings)
        if !note.isEmpty {
            try container.encode(note, forKey: .note)
        }
    }
}

/// Body of `PATCH .../plans/{week}/entries/{entryId}`. Fields left `nil` are omitted
/// and don't change; `day: .some(nil)` sends `"day": null`, which unschedules.
nonisolated struct PlanEntryChanges: Encodable, Equatable, Sendable {
    var day: PlanDay??
    var servings: Int?
    var note: String?

    var isEmpty: Bool { day == nil && servings == nil && note == nil }

    private enum CodingKeys: String, CodingKey {
        case day, servings, note
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let day {
            if let day {
                try container.encode(day, forKey: .day)
            } else {
                try container.encodeNil(forKey: .day)
            }
        }
        try container.encodeIfPresent(servings, forKey: .servings)
        try container.encodeIfPresent(note, forKey: .note)
    }
}

/// The API's limits on plan requests, mirrored for input validation in the UI.
nonisolated enum PlanLimits {
    static let maxEntriesPerWeek = 50
    static let maxNoteLength = 500
    /// `GET .../plans` covers at most this many weeks.
    static let maxListWeeks = 26
}

// MARK: - Grocery list

/// Response to `GET .../plans/{week}/grocery` (`GroceryList`).
nonisolated struct GroceryList: Decodable, Equatable, Sendable {
    let week: String
    let status: PlanStatus
    /// `false` until the household pantry exists (Phase 7).
    let pantryApplied: Bool
    /// In aisle order; empty categories are left out.
    let categories: [GroceryCategory]
    let skipped: [GrocerySkippedEntry]
    /// The household's specialty ingredient choices were applied. `false` from a server without
    /// specialty ingredients.
    var specialtiesApplied = false
    /// The house-made specialty ingredients the week uses (docs/specialty-ingredients.md).
    var batches: [GroceryBatch] = []
    /// Ingredients the household chose not to buy. They are deliberately **not** in
    /// `categories` or `allItems`, so nothing asks anyone to buy them, but they still carry
    /// their amounts and recipes so the app can say what is being skipped and why it was
    /// wanted. A different thing from `skipped`, which is about plan entries. An item skipped
    /// with `recipe` is only the left-out meals' part: the same ingredient can also be in
    /// `categories` for other meals.
    var skippedItems: [GroceryItem] = []
    /// The week's planned recipes in plan order, each once. Every item's `shares` name one.
    /// Empty from a server without meal grouping.
    var meals: [GroceryMeal] = []

    var isEmpty: Bool { categories.allSatisfy { $0.items.isEmpty } && batches.isEmpty }

    var allItems: [GroceryItem] { categories.flatMap(\.items) }
}

extension GroceryList {
    private enum CodingKeys: String, CodingKey {
        case week, status, pantryApplied, categories, skipped, specialtiesApplied, batches, skippedItems, meals
    }

    /// The specialty fields are additive, so they're read leniently: a response without them, or
    /// with batches this build can't read, still shows the list.
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            week: try container.decode(String.self, forKey: .week),
            status: try container.decode(PlanStatus.self, forKey: .status),
            pantryApplied: try container.decode(Bool.self, forKey: .pantryApplied),
            categories: try container.decode([GroceryCategory].self, forKey: .categories),
            skipped: try container.decode([GrocerySkippedEntry].self, forKey: .skipped),
            specialtiesApplied: (try? container.decodeIfPresent(Bool.self, forKey: .specialtiesApplied)) ?? false,
            batches: (try? container.decodeIfPresent([GroceryBatch].self, forKey: .batches)) ?? [],
            skippedItems: container.decodeLossyArray(GroceryItem.self, forKey: .skippedItems),
            meals: container.decodeLossyArray(GroceryMeal.self, forKey: .meals))
    }
}

/// One planned recipe a grocery list can be grouped under (`GroceryMeal`).
nonisolated struct GroceryMeal: Decodable, Hashable, Sendable, Identifiable {
    let recipeID: String
    let recipeName: String
    var imageURL: String? = nil
    var isAddon = false
    /// The first day it's planned on; `nil` when unscheduled.
    var day: String? = nil
    /// The earlier week ("2026-W49") it was moved from when that week's groceries were bought or
    /// sent to a store and some of its lines are still to buy, so Shop asks whether they were
    /// bought then (`MovedMealPrompt`). `nil` otherwise, and from an older server.
    var movedFromBoughtWeek: String? = nil

    var id: String { recipeID }

    private enum CodingKeys: String, CodingKey {
        case recipeID = "recipeId"
        case recipeName
        case imageURL = "imageUrl"
        case isAddon, day, movedFromBoughtWeek
    }
}

extension GroceryMeal {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            recipeID: try container.decode(String.self, forKey: .recipeID),
            recipeName: try container.decode(String.self, forKey: .recipeName),
            imageURL: container.decodeLenient(String.self, forKey: .imageURL),
            isAddon: container.decodeLenientBool(forKey: .isAddon) ?? false,
            day: container.decodeLenient(String.self, forKey: .day),
            movedFromBoughtWeek: container.decodeLenient(String.self, forKey: .movedFromBoughtWeek))
    }
}

/// A component of a meal (`GroceryComponent`): the store ingredients a specialty ingredient —
/// a sauce, crema, paste, or blend — became, which can be left out of the meal as a whole.
nonisolated struct GroceryComponent: Decodable, Hashable, Sendable {
    let specialtyID: String
    let specialtyName: String
    /// The recipe line the component replaced: the key to skip to leave it all out. Empty for a
    /// house-made batch, which serves several meals.
    var ingredientKey: String = ""

    private enum CodingKeys: String, CodingKey {
        case specialtyID = "specialtyId"
        case specialtyName, ingredientKey
    }
}

extension GroceryComponent {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            specialtyID: try container.decode(String.self, forKey: .specialtyID),
            specialtyName: try container.decode(String.self, forKey: .specialtyName),
            ingredientKey: container.decodeLenient(String.self, forKey: .ingredientKey) ?? "")
    }
}

/// The part of a grocery item one meal needs (`GroceryShare`). The item stays one purchase.
nonisolated struct GroceryShare: Decodable, Hashable, Sendable {
    let recipeID: String
    let recipeName: String
    /// This meal's amount ("2 cloves"); empty when it gave none, or the share is `combined`.
    var quantityText: String = ""
    var unquantified = false
    /// Made for several meals together (a house-made batch), so no amount is split out.
    var combined = false
    /// A line added for this meal directly, such as an accepted pairing.
    var extra = false
    /// Set when the share is part of a component of the meal.
    var component: GroceryComponent? = nil

    private enum CodingKeys: String, CodingKey {
        case recipeID = "recipeId"
        case recipeName, quantityText, unquantified, combined, extra, component
    }
}

extension GroceryShare {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            recipeID: try container.decode(String.self, forKey: .recipeID),
            recipeName: try container.decode(String.self, forKey: .recipeName),
            quantityText: container.decodeLenient(String.self, forKey: .quantityText) ?? "",
            unquantified: container.decodeLenientBool(forKey: .unquantified) ?? false,
            combined: container.decodeLenientBool(forKey: .combined) ?? false,
            extra: container.decodeLenientBool(forKey: .extra) ?? false,
            component: container.decodeLenient(GroceryComponent.self, forKey: .component))
    }
}

nonisolated struct GroceryCategory: Decodable, Equatable, Sendable, Identifiable {
    /// A catalog category code such as `produce` or `meat-seafood`.
    let category: String
    let items: [GroceryItem]

    var id: String { category }

    var title: String { Self.title(for: category) }

    static func title(for code: String) -> String {
        switch code {
        case "produce": String(localized: "Produce")
        case "meat-seafood": String(localized: "Meat & Seafood")
        case "dairy-eggs": String(localized: "Dairy & Eggs")
        case "bakery": String(localized: "Bakery")
        case "deli": String(localized: "Deli")
        case "pantry": String(localized: "Pantry")
        case "spices": String(localized: "Spices")
        case "condiments": String(localized: "Condiments")
        case "frozen": String(localized: "Frozen")
        case "beverages": String(localized: "Beverages")
        case "other": String(localized: "Other")
        default: code.replacingOccurrences(of: "-", with: " ").capitalized
        }
    }
}

/// Whether an item needs buying (`GroceryItemStatus`). Unknown values decode as-is.
nonisolated struct GroceryItemStatus: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let toBuy = GroceryItemStatus(rawValue: "toBuy")
    /// Every contributing recipe marks the item as a pantry staple.
    static let pantryHint = GroceryItemStatus(rawValue: "pantryHint")
    /// The household pantry has it (Phase 7).
    static let inPantry = GroceryItemStatus(rawValue: "inPantry")
    /// Frozen pantry stock covers it. Unlike `inPantry` the line stays on the list,
    /// de-emphasized, so somebody takes it out of the freezer in time; no export buys it.
    static let fromFreezer = GroceryItemStatus(rawValue: "fromFreezer")

    /// Whether the household still has to buy it. A status this build doesn't know counts
    /// as "buy it": leaving something off the shopping list is the damaging mistake, not
    /// putting something on it that turns out to be at home.
    var needsBuying: Bool {
        self != .inPantry && self != .fromFreezer
    }
}

/// One aggregated ingredient.
nonisolated struct GroceryItem: Decodable, Equatable, Sendable, Identifiable {
    let ingredientKey: String
    let name: String
    let amounts: [GroceryAmount]
    /// The amounts joined for display ("1 ½ + 8 oz"); empty when there are none.
    let quantityText: String
    /// At least one recipe gave no amount ("salt to taste").
    let unquantified: Bool
    let status: GroceryItemStatus
    let recipes: [GroceryRecipe]
    /// A specialty ingredient by its own name: not chosen yet, kept as is, or covered by a
    /// house-made batch in the pantry.
    var specialty = false
    var specialtyDetail: GrocerySpecialty?
    /// The specialty ingredients this item stands in for ("for Tex-Mex Paste in Smoky Pork
    /// Tacos"). Empty for ordinary items.
    var via: [GroceryVia] = []
    /// What put the item on the list besides a recipe, such as an accepted pairing ("Club
    /// Crackers for Chicken Noodle Soup"). Empty for ordinary items.
    var extras: [GroceryExtra] = []
    /// Set only on an item in `GroceryList.skippedItems`: which lifetime is skipping it.
    var skipScope: GrocerySkipScope?
    /// What the skip does, in the server's words. Set only on a skipped item.
    var skipText: String?
    /// The item split by meal, in `recipes` order. Empty from a server without meal grouping.
    var shares: [GroceryShare] = []
    /// "12 oz at home" when the pantry has some but not enough; the amounts are then the rest.
    var onHandText: String? = nil
    /// Other names the household said are this item (decision 661). Empty from an older server.
    var alsoCalled: [SameItemName] = []

    /// "Also covers Chipotle Powder", or `nil` when it goes by no other name.
    var alsoCalledText: String? { ShopMealText.alsoCalled(alsoCalled) }

    /// A skipped item and a listed one can share an ingredient (one meal left it out, another
    /// didn't), so a skipped item's identity includes how it was skipped.
    var id: String { skipScope.map { "\(ingredientKey)|\($0.rawValue)" } ?? ingredientKey }

    /// The pairing extras on this item, which can be taken off the week's list.
    var pairingExtras: [GroceryExtra] {
        extras.filter { $0.origin == .pairing }
    }

    /// The added items on this item (Add Item or usuals), which can be taken off the list.
    var addedExtras: [GroceryExtra] {
        extras.filter { $0.origin == .added }
    }

    /// The recipes put on the list with Add to List that ask for this item. Removing one takes
    /// all of that recipe's items off.
    var listedRecipeExtras: [GroceryExtra] {
        extras.filter { $0.origin == .listedRecipe }
    }

    /// A specialty ingredient the household hasn't chosen an option for.
    var needsSpecialtyChoice: Bool {
        specialty && specialtyDetail != nil && specialtyDetail?.choiceType == nil
    }

    /// Covered by a house-made batch in the pantry ("In pantry (house-made)").
    var isHouseMade: Bool {
        specialtyDetail?.houseMade == true
    }
}

extension GroceryItem {
    private enum CodingKeys: String, CodingKey {
        case ingredientKey, name, amounts, quantityText, unquantified, status, recipes, specialty,
            specialtyDetail, via, extras, skipScope, skipText, shares, onHandText, alsoCalled
    }

    /// The specialty fields are additive, so they're read leniently, like `GroceryList`'s.
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            ingredientKey: try container.decode(String.self, forKey: .ingredientKey),
            name: try container.decode(String.self, forKey: .name),
            amounts: try container.decode([GroceryAmount].self, forKey: .amounts),
            quantityText: try container.decode(String.self, forKey: .quantityText),
            unquantified: try container.decode(Bool.self, forKey: .unquantified),
            status: try container.decode(GroceryItemStatus.self, forKey: .status),
            recipes: try container.decode([GroceryRecipe].self, forKey: .recipes),
            specialty: (try? container.decodeIfPresent(Bool.self, forKey: .specialty)) ?? false,
            specialtyDetail: (try? container.decodeIfPresent(GrocerySpecialty.self, forKey: .specialtyDetail)) ?? nil,
            via: (try? container.decodeIfPresent([GroceryVia].self, forKey: .via)) ?? [],
            extras: container.decodeLossyArray(GroceryExtra.self, forKey: .extras),
            skipScope: (try? container.decodeIfPresent(GrocerySkipScope.self, forKey: .skipScope)) ?? nil,
            skipText: (try? container.decodeIfPresent(String.self, forKey: .skipText)) ?? nil,
            shares: container.decodeLossyArray(GroceryShare.self, forKey: .shares))
        onHandText = (try? container.decodeIfPresent(String.self, forKey: .onHandText)) ?? nil
        alsoCalled = container.decodeLossyArray(SameItemName.self, forKey: .alsoCalled)
    }
}

/// What put a grocery item on the list besides a recipe (`GroceryItem.extras`), separate
/// from `via`. Rendered the same way: one quiet line under the item.
nonisolated struct GroceryExtra: Decodable, Equatable, Sendable, Identifiable {
    /// Why it's on the list. Unknown origins decode as-is and are shown but not removable.
    nonisolated struct Origin: RawRepresentable, Decodable, Hashable, Sendable {
        let rawValue: String

        init(rawValue: String) {
            self.rawValue = rawValue
        }

        /// An accepted Autopilot pairing (docs/autopilot.md#add-on-pairings).
        static let pairing = Origin(rawValue: "pairing")
        /// A member added it by hand, or from their usuals (decision 651).
        static let added = Origin(rawValue: "added")
        /// A recipe's ingredient, put on the list with Add to List without planning the meal
        /// (decision 769). Removing it takes the whole recipe off the list.
        static let listedRecipe = Origin(rawValue: "listedRecipe")
    }

    /// Identifies the extra where it is stored, so it can be removed.
    let id: String
    let origin: Origin
    /// For example "Club Crackers for Chicken Noodle Soup".
    let text: String
}

nonisolated struct GroceryAmount: Decodable, Equatable, Sendable {
    let quantity: String
    let quantityValue: Double
    let unit: String
    let text: String
}

nonisolated struct GroceryRecipe: Decodable, Hashable, Sendable, Identifiable {
    let id: String
    let name: String
}

/// Why an entry couldn't contribute to the grocery list (`SkipReason`).
nonisolated struct GrocerySkipReason: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let recipeUnavailable = GrocerySkipReason(rawValue: "recipeUnavailable")
    static let servingsUnavailable = GrocerySkipReason(rawValue: "servingsUnavailable")

    var explanation: String {
        switch self {
        case .recipeUnavailable: String(localized: "The recipe is no longer in this household.")
        case .servingsUnavailable: String(localized: "The recipe no longer offers that serving size.")
        default: String(localized: "It couldn’t be included.")
        }
    }
}

nonisolated struct GrocerySkippedEntry: Decodable, Equatable, Sendable, Identifiable {
    let entryID: String
    let recipeID: String
    let recipeName: String
    let reason: GrocerySkipReason

    var id: String { entryID }

    private enum CodingKeys: String, CodingKey {
        case entryID = "entryId"
        case recipeID = "recipeId"
        case recipeName, reason
    }
}
