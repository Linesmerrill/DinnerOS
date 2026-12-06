import Foundation

/// Calendar dates in the API's `YYYY-MM-DD` form.
nonisolated enum PantryDate {
    /// Gregorian, whatever calendar the device uses, because the API's dates are Gregorian.
    static func calendar(timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// Midnight at the start of the date in `timeZone`. `nil` unless `string` names a real date.
    static func date(from string: String, timeZone: TimeZone) -> Date? {
        let parts = string.split(separator: "-", omittingEmptySubsequences: false)
        guard
            parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
            parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
            let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else { return nil }
        let gregorian = Self.calendar(timeZone: timeZone)
        guard let date = gregorian.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        // Rejects dates the calendar would roll over, such as February 30.
        let components = gregorian.dateComponents([.year, .month, .day], from: date)
        guard components.year == year, components.month == month, components.day == day else { return nil }
        return date
    }

    static func string(from date: Date, timeZone: TimeZone) -> String {
        let components = calendar(timeZone: timeZone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }
}

/// How soon an item expires, relative to today in the device's time zone.
nonisolated struct PantryExpiry: Equatable, Sendable {
    let date: Date
    /// Whole calendar days from today; negative once expired.
    let daysRemaining: Int
    let timeZone: TimeZone

    /// Days within which an expiry date is highlighted.
    static let soonDays = 3

    init?(expiresOn: String?, today: Date = .now, timeZone: TimeZone = .autoupdatingCurrent) {
        guard let expiresOn, let date = PantryDate.date(from: expiresOn, timeZone: timeZone) else { return nil }
        let calendar = PantryDate.calendar(timeZone: timeZone)
        guard let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: date).day else {
            return nil
        }
        self.date = date
        self.daysRemaining = days
        self.timeZone = timeZone
    }

    var isExpired: Bool { daysRemaining < 0 }
    var isSoon: Bool { (0...Self.soonDays).contains(daysRemaining) }

    /// "Expires today", "Expires in 3 days", or a date for far-off expiries. A recommended date
    /// (frozen food, or anything dated from when it was put away) is about quality, so it reads
    /// as best by: "Best by Jan 29, 2027", "Best by tomorrow".
    ///
    /// Once the date has passed, either kind reads the same, with the date: "Past its date, Nov
    /// 27, 2026". The pill beside it already says Expired; "Past its best-by date" on one row and
    /// "Expired" on the next read as two different problems (Hark's build 123 review, round 12).
    func text(locale: Locale = .autoupdatingCurrent, frozen: Bool = false) -> String {
        if daysRemaining < 0 {
            let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone)
            return String(localized: "Past its date, \(date.formatted(style))")
        }
        if frozen {
            let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone)
            switch daysRemaining {
            case 0: return String(localized: "Best by today")
            case 1: return String(localized: "Best by tomorrow")
            default: return String(localized: "Best by \(date.formatted(style))")
            }
        }
        switch daysRemaining {
        case 0:
            return String(localized: "Expires today")
        case 1:
            return String(localized: "Expires tomorrow")
        case 2...30:
            return String(localized: "Expires in \(daysRemaining) days")
        default:
            let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone)
            return String(localized: "Expires \(date.formatted(style))")
        }
    }
}

/// Display text for pantry values.
nonisolated enum PantryFormat {
    /// For example "1½ cups" or "2". `nil` when no amount was recorded.
    static func amount(_ item: PantryItem, locale: Locale = .autoupdatingCurrent) -> String? {
        guard let quantity = RecipeFormat.quantity(item.quantity, value: item.quantityValue, locale: locale) else {
            return nil
        }
        let code = item.unit ?? PantryUnit.defaultCode
        var unit = RecipeFormat.unitLabel(code, sourceUnit: code, plural: RecipeFormat.isPlural(item.quantityValue))
        if unit.isEmpty, code == PantryUnit.defaultCode, let noun = item.countNoun {
            // "3 onions", not a bare "3" (Hark's build 121 review).
            unit = noun.word(for: item.quantityValue)
        }
        return unit.isEmpty ? quantity : "\(quantity) \(unit)"
    }

    /// How a freezer item's thaw estimate reads under its amount, for example
    /// "4 portions · about 5 hours to thaw". The estimate is per portion, because that
    /// is what somebody actually takes out of the freezer.
    static func thawText(_ frozen: PantryFrozen) -> String {
        let thaw = String(localized: "\(frozen.thaw.summary) to thaw")
        guard frozen.portions > 1 else { return capitalizingFirst(thaw) }
        return String(localized: "\(frozen.portions) portions") + " · " + thaw
    }

    /// Uppercases the first character only, so "about 5 hours" starts a line properly
    /// without touching "PM" or a brand name further along.
    private static func capitalizingFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return String(first).uppercased() + text.dropFirst()
    }
}

// MARK: - Grouping and filtering

/// The status segments above the pantry list.
nonisolated enum PantryStatusFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case low
    case out

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .low: String(localized: "Low")
        case .out: String(localized: "Out")
        }
    }

    func includes(_ status: PantryStatus) -> Bool {
        switch self {
        case .all: true
        case .low: status == .low
        case .out: status == .out
        }
    }

    /// An item past its date counts as out, whatever its status says: Out shows it and Low
    /// doesn't.
    func includes(_ item: PantryItem, today: Date = .now, timeZone: TimeZone = .autoupdatingCurrent) -> Bool {
        includes(item.shownStatus(today: today, timeZone: timeZone).filterStatus)
    }
}

/// One grocery category of the pantry list.
nonisolated struct PantrySection: Equatable, Sendable, Identifiable {
    let category: String
    var items: [PantryItem]

    var id: String { category }
    var title: String { PantryCategory.title(category) }
}

/// Ordering, search, and grouping for the pantry list. The whole pantry is loaded, so these
/// run on device instead of sending the API's list filters.
nonisolated enum PantryList {
    /// Aisle order, then name ignoring case, then ID: the API's order, so an item applied
    /// after a change lands where a reload would put it.
    static func sorted(_ items: [PantryItem]) -> [PantryItem] {
        items.sorted(by: areInIncreasingOrder)
    }

    static func areInIncreasingOrder(_ lhs: PantryItem, _ rhs: PantryItem) -> Bool {
        let (leftRank, rightRank) = (PantryCategory.rank(lhs.category), PantryCategory.rank(rhs.category))
        if leftRank != rightRank {
            return leftRank < rightRank
        }
        if lhs.category != rhs.category {
            // Unknown categories: keep each one together.
            return lhs.category < rhs.category
        }
        let (leftName, rightName) = (lhs.displayName.lowercased(), rhs.displayName.lowercased())
        if leftName != rightName {
            return leftName < rightName
        }
        return lhs.id < rhs.id
    }

    /// Whether the item matches `search` (`FuzzySearch`): its name, ingredient, aisle, other
    /// names, or note, with typos and in any word order, so "jalapeno" finds "Jalapeño" and
    /// "toamto paste" finds "Tomato Paste". Blank search matches everything.
    static func matches(_ item: PantryItem, search: String) -> Bool {
        !FuzzySearchIndex(pantryItems: [item]).search(search).isEmpty
    }

    /// `items` matching `search`, best match first (`FuzzySearch`); all of them, sorted, when
    /// the search is blank.
    static func search(_ items: [PantryItem], for search: String) -> [PantryItem] {
        let ordered = sorted(items)
        guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return ordered }
        return FuzzySearchIndex(pantryItems: ordered).search(search)
    }

    /// Matching items grouped by category, in aisle order; while searching, the aisle with the
    /// best match comes first and each aisle lists its best matches first. Empty categories are
    /// left out.
    static func sections(
        _ items: [PantryItem], search: String = "", status: PantryStatusFilter = .all, today: Date = .now,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> [PantrySection] {
        let visible = Self.search(items.filter { status.includes($0, today: today, timeZone: timeZone) }, for: search)
        var sections: [PantrySection] = []
        var indexByCategory: [String: Int] = [:]
        for item in visible {
            if let index = indexByCategory[item.category] {
                sections[index].items.append(item)
            } else {
                indexByCategory[item.category] = sections.count
                sections.append(PantrySection(category: item.category, items: [item]))
            }
        }
        return sections
    }

    /// The item an add would merge into: the same catalog ingredient, or the same name.
    /// A hint only; the API decides by normalized key.
    static func existingItem(in items: [PantryItem], named name: String, ingredientID: String?) -> PantryItem? {
        if let ingredientID, let match = items.first(where: { $0.ingredientID == ingredientID }) {
            return match
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return items.first {
            $0.displayName.compare(trimmed, options: options) == .orderedSame
                || $0.key.compare(trimmed, options: options) == .orderedSame
        }
    }
}

/// What an item's status pill says: its status, or Expired once its date has passed. The API
/// counts an expired item as none at home, so the grocery list buys it again.
nonisolated enum PantryShownStatus: Equatable, Sendable {
    case status(PantryStatus)
    case expired

    var title: String {
        switch self {
        case .status(let status): status.title
        case .expired: String(localized: "Expired")
        }
    }

    /// The status the Low and Out filters sort it under: expired is out.
    var filterStatus: PantryStatus {
        switch self {
        case .status(let status): status
        case .expired: .out
        }
    }
}

extension PantryItem {
    /// The usage estimate a pantry row shows: none once the item is past its date. A full green
    /// "~100% left" ring beside a red Expired pill said "plenty here" and "none here" at once
    /// (Hark's build 123 review, round 12); the amount line still says how much there is.
    nonisolated func shownEstimate(today: Date = .now, timeZone: TimeZone = .autoupdatingCurrent) -> PantryEstimate? {
        isExpired(today: today, timeZone: timeZone) ? nil : estimate
    }

    /// Expired or past its best-by date, and not already marked out.
    nonisolated func isExpired(today: Date = .now, timeZone: TimeZone = .autoupdatingCurrent) -> Bool {
        shownExpiry(today: today, timeZone: timeZone)?.isExpired ?? false
    }

    /// What the status pill says: Expired for an item past its date, else its status.
    nonisolated func shownStatus(today: Date = .now, timeZone: TimeZone = .autoupdatingCurrent) -> PantryShownStatus {
        isExpired(today: today, timeZone: timeZone) ? .expired : .status(status)
    }

    /// The best-by date to show, or `nil` for an item that's out: nothing left means nothing to
    /// go bad.
    nonisolated func shownExpiry(today: Date = .now, timeZone: TimeZone = .autoupdatingCurrent) -> PantryExpiry? {
        guard status != .out else { return nil }
        return PantryExpiry(expiresOn: expiresOn, today: today, timeZone: timeZone)
    }
}
