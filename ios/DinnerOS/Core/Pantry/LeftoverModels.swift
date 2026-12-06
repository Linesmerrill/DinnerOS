import Foundation

/// What happens to what's left of an ingredient (`GET .../pantry/leftovers`). The server decides
/// each item's choice, suggestions included; the app only shows and changes it.
nonisolated enum LeftoverChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case keep
    case ask
    case dontKeep = "dont_keep"

    var id: String { rawValue }

    /// Merrill's words for the three choices.
    var title: String {
        switch self {
        case .keep: String(localized: "Keep in Pantry")
        case .ask: String(localized: "Ask me")
        case .dontKeep: String(localized: "Don’t keep")
        }
    }

    var systemImage: String {
        switch self {
        case .keep: "cabinet"
        case .ask: "questionmark.circle"
        case .dontKeep: "trash"
        }
    }
}

/// Where an item's choice came from.
nonisolated enum LeftoverSource: String, Codable, Sendable {
    /// The household chose it for this item.
    case yours
    /// The household's default.
    case household
    /// The server's suggestion.
    case suggested
}

/// A one-time answer for what's at home now, from putting the groceries away.
nonisolated enum LeftoverOnce: String, Codable, Sendable {
    case keep
    case toss
}

/// One item's choice.
nonisolated struct LeftoverItem: Decodable, Equatable, Identifiable, Sendable {
    let key: String
    let name: String
    let choice: LeftoverChoice
    let source: LeftoverSource
    var once: LeftoverOnce?

    var id: String { key }

    private enum CodingKeys: String, CodingKey { case key, name, choice, source, once }

    init(key: String, name: String, choice: LeftoverChoice, source: LeftoverSource, once: LeftoverOnce? = nil) {
        self.key = key
        self.name = name
        self.choice = choice
        self.source = source
        self.once = once
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = try c.decode(String.self, forKey: .name)
        choice = c.decodeLenient(LeftoverChoice.self, forKey: .choice) ?? .keep
        source = c.decodeLenient(LeftoverSource.self, forKey: .source) ?? .suggested
        once = c.decodeLenient(LeftoverOnce.self, forKey: .once)
    }
}

extension LeftoverItem {
    /// `items` matching `search` (`FuzzySearch`), best match first; all of them when blank.
    nonisolated static func matching(_ items: [LeftoverItem], search: String) -> [LeftoverItem] {
        FuzzySearchIndex(items, name: \.name, other: { [$0.key] }).search(search)
    }
}

/// One of the household's own per-item choices.
nonisolated struct LeftoverChoiceRecord: Decodable, Equatable, Identifiable, Sendable {
    let key: String
    let name: String
    let choice: LeftoverChoice
    var id: String { key }
}

/// The household's leftover choices.
nonisolated struct LeftoverOverview: Decodable, Equatable, Sendable {
    var defaultChoice: LeftoverChoice
    var choices: [LeftoverChoiceRecord]
    var items: [LeftoverItem]
    /// What "Keep what's left?" asks about when the groceries are put away.
    var keepWhatsLeft: [LeftoverItem]

    private enum CodingKeys: String, CodingKey {
        case defaultChoice = "default"
        case choices, items, keepWhatsLeft
    }

    init(
        defaultChoice: LeftoverChoice = .keep, choices: [LeftoverChoiceRecord] = [], items: [LeftoverItem] = [],
        keepWhatsLeft: [LeftoverItem] = []
    ) {
        self.defaultChoice = defaultChoice
        self.choices = choices
        self.items = items
        self.keepWhatsLeft = keepWhatsLeft
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        defaultChoice = c.decodeLenient(LeftoverChoice.self, forKey: .defaultChoice) ?? .keep
        choices = c.decodeLossyArray(LeftoverChoiceRecord.self, forKey: .choices)
        items = c.decodeLossyArray(LeftoverItem.self, forKey: .items)
        keepWhatsLeft = c.decodeLossyArray(LeftoverItem.self, forKey: .keepWhatsLeft)
    }
}

/// A pantry item a meal will leave some of, from `GET .../pantry/leftovers/meal`.
nonisolated struct MealLeftover: Decodable, Equatable, Identifiable, Sendable {
    let itemID: String
    let key: String
    let name: String
    /// `ask` (no answer yet) or `dontKeep` (tossed unless saved this time).
    let choice: LeftoverChoice

    var id: String { key }

    private enum CodingKeys: String, CodingKey {
        case itemID = "itemId"
        case key, name, choice
    }
}

nonisolated struct MealLeftoversResponse: Decodable, Sendable {
    let items: [MealLeftover]
}

nonisolated struct SetLeftoverDefaultRequest: Encodable, Sendable {
    let `default`: LeftoverChoice
}

nonisolated struct SetLeftoverChoiceRequest: Encodable, Sendable {
    let name: String
    let choice: LeftoverChoice
}

nonisolated struct RemoveLeftoverChoiceRequest: Encodable, Sendable {
    let name: String
}

nonisolated struct AnswerKeepWhatsLeftRequest: Encodable, Sendable {
    let name: String
    let keep: Bool
    let remember: Bool
}

/// The key the API files an item's choice under: `ingredients.NormalizeName`, lowercased with
/// accents and punctuation gone ("Crème Fraîche" is "creme fraiche").
nonisolated enum LeftoverKey {
    static func normalize(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .replacingOccurrences(of: "&", with: " and ")
        var out = ""
        var pendingSpace = false
        for scalar in folded.unicodeScalars {
            let isWord = ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "'"
            if isWord {
                if pendingSpace, !out.isEmpty { out.append(" ") }
                pendingSpace = false
                out.unicodeScalars.append(scalar)
            } else {
                pendingSpace = true
            }
        }
        return out
    }
}
