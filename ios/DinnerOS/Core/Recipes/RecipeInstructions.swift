import Foundation

/// Response to `GET /api/v1/households/{householdId}/recipes/{recipeId}/instructions`: the
/// recipe's steps rendered for one serving size, with the household's specialty ingredient
/// choices already applied.
///
/// The API decides *what* a step says; the app decides only how it looks. Joining every
/// segment's `text` gives the step's `text`, so nothing here needs character offsets.
nonisolated struct RecipeInstructions: Decodable, Equatable, Sendable {
    let recipeID: String
    let recipeName: String
    /// The serving size every amount is for.
    let servings: Int
    let servingOptions: [Int]
    /// `false` when the server couldn't read the household's choices, so the steps read as
    /// the recipe was written.
    let specialtiesApplied: Bool
    let steps: [InstructionStep]
    /// The specialty ingredients that read differently because of the household's choices.
    let substitutions: [InstructionSubstitution]
    /// Specialty ingredients the household hasn't decided about. They read as the card wrote
    /// them, so the screen can offer the choice.
    let unchosenSpecialties: [InstructionSpecialtyRef]
    /// `false` when the server couldn't read what the household leaves out, or doesn't know how.
    var leftOutApplied = false
    /// The recipe's ingredients in its order, as the household cooks them. Empty from an older
    /// server.
    var ingredients: [InstructionIngredient] = []
    /// The cooking screen's checklist, built by the server; `nil` from an older server, when the
    /// app builds it itself (`CookChecklist`).
    var checklist: InstructionChecklist? = nil
    /// USDA safe internal temperatures for the meat and seafood in it, shown under the steps with
    /// `safeTemperaturesSource`. Empty from an older server, or when there's none.
    var safeTemperatures: [InstructionSafeTemperature] = []
    var safeTemperaturesSource = ""
    /// What this meal shares with the week's meals still to come: how much to use and what to
    /// keep. Empty from an older server, or when it shares nothing.
    var saveForLater: [InstructionSaveForLater] = []
    /// What the Recipe Card shows beside the steps. Empty from an older server.
    var card = InstructionCard()

    private enum CodingKeys: String, CodingKey {
        case recipeID = "recipeId"
        case recipeName, servings, servingOptions, specialtiesApplied, steps, substitutions
        case unchosenSpecialties, leftOutApplied, ingredients, checklist
        case safeTemperatures, safeTemperaturesSource, saveForLater, card
    }

    static let empty = RecipeInstructions(
        recipeID: "", recipeName: "", servings: 0, servingOptions: [], specialtiesApplied: false,
        steps: [], substitutions: [], unchosenSpecialties: [])

    /// The state of the recipe ingredient at `index` in the recipe's list, when the server sent it.
    func ingredient(at index: Int) -> InstructionIngredient? {
        ingredients.first { $0.index == index }
    }
}

/// One recipe ingredient as the household cooks it (`InstructionIngredient`).
nonisolated struct InstructionIngredient: Decodable, Equatable, Sendable, Identifiable {
    /// Position in the recipe's ingredient list.
    let index: Int
    /// The key a skip for the ingredient is made with.
    let ingredientKey: String
    let name: String
    /// Set when the household leaves it out of this recipe.
    var leftOut: InstructionLeftOut? = nil
    /// Set when it is a specialty ingredient the household makes from store ingredients.
    var component: InstructionComponent? = nil
    /// The amount to show, a packet read as a kitchen measure ("2 Tbsp"); `nil` from an older
    /// server or when there's no amount.
    var amountText: String? = nil
    /// The protein cooked instead, when the meal swaps it ("Ground Beef").
    var swapName: String? = nil

    var id: Int { index }
    var isLeftOut: Bool { leftOut != nil }

    private enum CodingKeys: String, CodingKey {
        case index, ingredientKey, name, leftOut, component, amountText, swapName
    }

    init(
        index: Int, ingredientKey: String, name: String, leftOut: InstructionLeftOut? = nil,
        component: InstructionComponent? = nil
    ) {
        self.index = index
        self.ingredientKey = ingredientKey
        self.name = name
        self.leftOut = leftOut
        self.component = component
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            index: try container.decode(Int.self, forKey: .index),
            ingredientKey: try container.decode(String.self, forKey: .ingredientKey),
            name: (try? container.decode(String.self, forKey: .name)) ?? "",
            leftOut: container.decodeLenient(InstructionLeftOut.self, forKey: .leftOut),
            component: container.decodeLenient(InstructionComponent.self, forKey: .component))
        amountText = container.decodeLenient(String.self, forKey: .amountText)
        swapName = container.decodeLenient(String.self, forKey: .swapName)
    }
}

/// The skip that leaves an ingredient out of a recipe. Deleting it puts the ingredient back.
nonisolated struct InstructionLeftOut: Decodable, Equatable, Sendable {
    let skipID: String
    /// `recipe` (this dish) or `always` (every dish).
    let scope: GrocerySkipScope
    /// True when it's left out of this week's meal only; `nil` from an older server.
    var once: Bool? = nil

    var isOnce: Bool { once == true }

    private enum CodingKeys: String, CodingKey {
        case skipID = "skipId"
        case scope, once
    }
}

/// A specialty ingredient as the household makes it: a component of the meal, such as a crema
/// made from sour cream, roasted red peppers, and paprika.
nonisolated struct InstructionComponent: Decodable, Equatable, Sendable {
    let specialtyID: String
    let specialtyName: String
    let optionName: String
    /// The store ingredients, with amounts for the servings when they convert.
    let parts: [String]

    private enum CodingKeys: String, CodingKey {
        case specialtyID = "specialtyId"
        case specialtyName, optionName, parts
    }

    init(specialtyID: String, specialtyName: String, optionName: String, parts: [String]) {
        self.specialtyID = specialtyID
        self.specialtyName = specialtyName
        self.optionName = optionName
        self.parts = parts
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            specialtyID: try container.decode(String.self, forKey: .specialtyID),
            specialtyName: try container.decode(String.self, forKey: .specialtyName),
            optionName: container.decodeLenient(String.self, forKey: .optionName) ?? "",
            parts: container.decodeLossyArray(String.self, forKey: .parts))
    }
}

nonisolated extension RecipeInstructions {
    /// Additive fields are read leniently: an older server that sends only steps still works.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            recipeID: try container.decode(String.self, forKey: .recipeID),
            recipeName: (try? container.decode(String.self, forKey: .recipeName)) ?? "",
            servings: (try? container.decode(Int.self, forKey: .servings)) ?? 0,
            servingOptions: container.decodeLossyArray(Int.self, forKey: .servingOptions),
            specialtiesApplied: (try? container.decode(Bool.self, forKey: .specialtiesApplied)) ?? false,
            steps: container.decodeLossyArray(InstructionStep.self, forKey: .steps),
            substitutions: container.decodeLossyArray(InstructionSubstitution.self, forKey: .substitutions),
            unchosenSpecialties: container.decodeLossyArray(InstructionSpecialtyRef.self, forKey: .unchosenSpecialties),
            leftOutApplied: container.decodeLenientBool(forKey: .leftOutApplied) ?? false,
            ingredients: container.decodeLossyArray(InstructionIngredient.self, forKey: .ingredients))
        checklist = container.decodeLenient(InstructionChecklist.self, forKey: .checklist)
        safeTemperatures = container.decodeLossyArray(InstructionSafeTemperature.self, forKey: .safeTemperatures)
        safeTemperaturesSource = (try? container.decode(String.self, forKey: .safeTemperaturesSource)) ?? ""
        saveForLater = container.decodeLossyArray(InstructionSaveForLater.self, forKey: .saveForLater)
        card = container.decodeLenient(InstructionCard.self, forKey: .card) ?? InstructionCard()
    }

    /// The note for the recipe ingredient keyed `key`, when there is one.
    func saveForLater(ingredientKey key: String?) -> InstructionSaveForLater? {
        guard let key, !key.isEmpty else { return nil }
        return saveForLater.first { $0.ingredientKey == key }
    }
}

/// The Recipe Card's side panel: a tip, the tools to get out, and the pantry staples.
nonisolated struct InstructionCard: Decodable, Equatable, Sendable {
    struct Staple: Decodable, Equatable, Sendable, Identifiable {
        let name: String
        /// "2 Tbsp"; empty when the recipe gives none.
        let amountText: String
        var id: String { name }

        private enum CodingKeys: String, CodingKey { case name, amountText }

        init(name: String, amountText: String = "") {
            self.name = name
            self.amountText = amountText
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            amountText = container.decodeLenient(String.self, forKey: .amountText) ?? ""
        }
    }

    var tip = ""
    var tools: [String] = []
    var staples: [Staple] = []

    var isEmpty: Bool { tip.isEmpty && tools.isEmpty && staples.isEmpty }

    private enum CodingKeys: String, CodingKey { case tip, tools, staples }

    init(tip: String = "", tools: [String] = [], staples: [Staple] = []) {
        self.tip = tip
        self.tools = tools
        self.staples = staples
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tip = container.decodeLenient(String.self, forKey: .tip) ?? ""
        tools = container.decodeLossyArray(String.self, forKey: .tools)
        staples = container.decodeLossyArray(Staple.self, forKey: .staples)
    }
}

/// "Use 4 oz. Save 4 oz for Beef Stir Fry on Thursday.", from the server.
nonisolated struct InstructionSaveForLater: Decodable, Equatable, Sendable, Identifiable {
    /// The recipe ingredient it is, when the recipe lists it.
    let ingredientIndex: Int?
    /// That ingredient's key, as the checklist rows carry it.
    let ingredientKey: String?
    let name: String
    let text: String
    /// The step list's reminder: "Save 4 oz for Beef Stir Fry".
    let short: String
    var id: String { "\(ingredientIndex ?? -1)|\(name)" }
}

/// "Chicken Breasts: 165°F", from the server.
nonisolated struct InstructionSafeTemperature: Decodable, Equatable, Sendable, Identifiable {
    let name: String
    let fahrenheit: Int
    let text: String
    var id: String { name }
}

nonisolated struct InstructionStep: Decodable, Equatable, Sendable, Identifiable {
    /// 1-based.
    let index: Int
    /// The step in one to three words ("Cook Pasta"); empty from an older server, or when nothing
    /// in it says what it's for.
    var title = ""
    /// The whole step, the same string the segments join to.
    let text: String
    /// The recipe's own wording, `nil` unless a substitution changed the step.
    let originalText: String?
    let imageURLString: String?
    let segments: [InstructionSegment]
    let notes: [InstructionNote]
    /// Every ingredient the step names is left out, so there's nothing to do in it.
    var leftOut = false
    /// The step's cooking times in text order, named by the server; empty from an older server.
    var timers: [InstructionTimer] = []

    var id: Int { index }
    var imageURL: URL? { imageURLString.flatMap { URL(string: $0) } }

    private enum CodingKeys: String, CodingKey {
        case index, title, text, originalText, segments, notes, leftOut, timers
        case imageURLString = "imageUrl"
    }

    init(
        index: Int, text: String, originalText: String? = nil, imageURLString: String? = nil,
        segments: [InstructionSegment] = [], notes: [InstructionNote] = [], leftOut: Bool = false
    ) {
        self.index = index
        self.text = text
        self.originalText = originalText
        self.imageURLString = imageURLString
        self.segments = segments
        self.notes = notes
        self.leftOut = leftOut
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            index: try container.decode(Int.self, forKey: .index),
            text: try container.decode(String.self, forKey: .text),
            originalText: container.decodeLenient(String.self, forKey: .originalText),
            imageURLString: container.decodeLenient(String.self, forKey: .imageURLString),
            segments: container.decodeLossyArray(InstructionSegment.self, forKey: .segments),
            notes: container.decodeLossyArray(InstructionNote.self, forKey: .notes),
            leftOut: container.decodeLenientBool(forKey: .leftOut) ?? false)
        timers = container.decodeLossyArray(InstructionTimer.self, forKey: .timers)
        title = container.decodeLenient(String.self, forKey: .title) ?? ""
    }
}

nonisolated extension InstructionStep {
    /// What VoiceOver says: the step's sentence with spicy ingredients announced as spicy, and
    /// left-out ones announced as left out, so neither depends on seeing color or a strikethrough.
    var spokenText: String {
        guard !segments.isEmpty else { return text }
        return segments.reduce(into: "") { spoken, segment in
            if segment.isTimer, let timer = segment.timer {
                spoken += " " + InstructionTimer.chipText(timer)
                return
            }
            switch (segment.isIngredient, segment.leftOut, segment.spicy) {
            case (true, true, _): spoken += String(localized: "\(segment.text) (skipped)")
            case (true, false, true): spoken += "spicy \(segment.text)"
            default: spoken += segment.text
            }
        }
    }

    /// The ingredients the step names, in the order it names them.
    var ingredientSegments: [InstructionSegment] { segments.filter(\.isIngredient) }
}

/// One run of a step: plain text, or an ingredient the recipe lists.
nonisolated struct InstructionSegment: Decodable, Equatable, Sendable {
    enum Kind: String, Decodable, Sendable {
        case text
        case ingredient
        /// A time the card didn't write, like the 5 minutes a pan heats: no words, only a timer
        /// to tap (`timer`).
        case timer
    }

    let kind: Kind
    let text: String
    let ingredientID: String?
    /// What the segment stands for, after any substitution.
    let name: String?
    /// The amount for the rendered serving size, `nil` when there is none to show.
    let amount: InstructionAmount?
    /// The ingredient brings heat. Never the only signal the app shows for it.
    let spicy: Bool
    /// The household's specialty choice changed this mention.
    let substituted: Bool
    let specialtyID: String?
    let specialtyName: String?
    /// The household leaves this ingredient out of the recipe. Shown struck through, never
    /// hidden: the step still reads as written.
    var leftOut = false
    /// `amount` is this step's share of the ingredient ("1 tbsp" of the recipe's 3), as the card
    /// wrote it, rather than the whole amount.
    var part = false
    /// On a `.timer` segment, the timer it stands for.
    var timer: InstructionTimer? = nil

    var isIngredient: Bool { kind == .ingredient }
    /// A timer with no words of its own; it never splits or joins text.
    var isTimer: Bool { kind == .timer && timer != nil }

    private enum CodingKeys: String, CodingKey {
        case kind, text, name, amount, spicy, substituted, leftOut, part, timer
        case ingredientID = "ingredientId"
        case specialtyID = "specialtyId"
        case specialtyName
    }

    init(
        kind: Kind, text: String, ingredientID: String? = nil, name: String? = nil,
        amount: InstructionAmount? = nil, spicy: Bool = false, substituted: Bool = false,
        specialtyID: String? = nil, specialtyName: String? = nil, leftOut: Bool = false
    ) {
        self.leftOut = leftOut
        self.kind = kind
        self.text = text
        self.ingredientID = ingredientID
        self.name = name
        self.amount = amount
        self.spicy = spicy
        self.substituted = substituted
        self.specialtyID = specialtyID
        self.specialtyName = specialtyName
    }

    /// A kind this build doesn't know reads as plain text, so a newer server never blanks a step.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: (try? container.decode(Kind.self, forKey: .kind)) ?? .text,
            text: try container.decode(String.self, forKey: .text),
            ingredientID: container.decodeLenient(String.self, forKey: .ingredientID),
            name: container.decodeLenient(String.self, forKey: .name),
            amount: container.decodeLenient(InstructionAmount.self, forKey: .amount),
            spicy: (try? container.decode(Bool.self, forKey: .spicy)) ?? false,
            substituted: (try? container.decode(Bool.self, forKey: .substituted)) ?? false,
            specialtyID: container.decodeLenient(String.self, forKey: .specialtyID),
            specialtyName: container.decodeLenient(String.self, forKey: .specialtyName),
            leftOut: container.decodeLenientBool(forKey: .leftOut) ?? false)
        part = container.decodeLenientBool(forKey: .part) ?? false
        timer = container.decodeLenient(InstructionTimer.self, forKey: .timer)
    }
}

nonisolated struct InstructionAmount: Decodable, Equatable, Sendable {
    let quantity: String
    let quantityValue: Double
    let unit: String
    /// The amount spelled for people ("1 ½ cups"); show this.
    let text: String
}

/// A sentence under a step: what to use instead, when a swapped word can't say it.
nonisolated struct InstructionNote: Decodable, Equatable, Sendable, Identifiable {
    let kind: String
    let specialtyID: String?
    let text: String

    var id: String { (specialtyID ?? "") + "\u{0}" + text }

    /// The step names an ingredient the household leaves out (`left_out`), rather than one it
    /// substitutes.
    var isLeftOut: Bool { kind == "left_out" }

    private enum CodingKeys: String, CodingKey {
        case kind, text
        case specialtyID = "specialtyId"
    }
}

nonisolated struct InstructionSubstitution: Decodable, Equatable, Sendable, Identifiable {
    let specialtyID: String
    let specialtyKey: String
    let specialtyName: String
    let optionID: String
    let optionName: String
    /// `store_alternative` or `house_made_batch`.
    let type: String
    /// `household` when a member chose it, `strategy` when the household's default did.
    let source: String
    let text: String

    var id: String { specialtyID }
    var isDefaultChoice: Bool { source == "strategy" }

    private enum CodingKeys: String, CodingKey {
        case specialtyID = "specialtyId"
        case specialtyKey, specialtyName
        case optionID = "optionId"
        case optionName, type, source, text
    }
}

nonisolated struct InstructionSpecialtyRef: Decodable, Equatable, Sendable, Identifiable {
    let id: String
    let key: String
    let name: String
}
