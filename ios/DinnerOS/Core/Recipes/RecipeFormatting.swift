import Foundation

/// An ISO 8601 week such as `2026-W37`, the unit the API uses for order history.
nonisolated struct ISOWeek: Hashable, Sendable, Comparable {
    let year: Int
    let week: Int

    /// `nil` unless `string` is `YYYY-Www` naming a week that exists in that year.
    init?(_ string: String) {
        let parts = string.split(separator: "-W", omittingEmptySubsequences: false)
        guard
            parts.count == 2, parts[0].count == 4, parts[1].count == 2,
            let year = Int(parts[0]), let week = Int(parts[1]), (1...53).contains(week)
        else { return nil }
        self.year = year
        self.week = week
        // Week 53 only exists in some years.
        guard let monday = startDate, Self.calendar.component(.weekOfYear, from: monday) == week else { return nil }
    }

    /// Midnight UTC on the week's ISO Monday. A household's week may start on another day; show
    /// dates with `startDate(weekStartsOn:)`.
    var startDate: Date? {
        Self.calendar.date(
            from: DateComponents(weekday: 2, weekOfYear: week, yearForWeekOfYear: year))
    }

    /// Short month and year, for example "Sep 2026". Uses the week's Thursday, which
    /// always falls in the week's ISO year, so week 1 never reads as December. It's inside the
    /// week whichever day the household's week starts on.
    func monthAndYear(locale: Locale = .autoupdatingCurrent) -> String {
        guard let thursday = startDate.map({ $0.addingTimeInterval(3 * 86_400) }) else { return description }
        return thursday.formatted(Self.style(locale: locale).month(.abbreviated).year())
    }

    static func < (lhs: ISOWeek, rhs: ISOWeek) -> Bool {
        (lhs.year, lhs.week) < (rhs.year, rhs.week)
    }

    var description: String {
        "\(year)-W" + (week < 10 ? "0\(week)" : "\(week)")
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static func style(locale: Locale) -> Date.FormatStyle {
        // Dates are UTC midnights, so format in UTC to keep the day.
        Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, timeZone: .gmt)
    }
}

/// Display text for recipe values. Amounts come from the API per serving size and are
/// only formatted here, never scaled.
nonisolated enum RecipeFormat {
    // MARK: Quantities

    /// Kitchen-friendly text for an exact quantity: "2", "½", "1¾", or a short decimal
    /// when the fraction isn't a common one. Falls back to `value` when `quantity` can't
    /// be parsed. `nil` when there's no amount.
    static func quantity(_ quantity: String?, value: Double?, locale: Locale = .autoupdatingCurrent) -> String? {
        if let quantity, let fraction = Fraction(quantity) {
            return format(fraction, locale: locale)
        }
        return value.map { decimal($0, locale: locale) }
    }

    private static let glyphs: [Fraction: String] = [
        Fraction(1, 2): "½", Fraction(1, 3): "⅓", Fraction(2, 3): "⅔", Fraction(1, 4): "¼", Fraction(3, 4): "¾",
        Fraction(1, 5): "⅕", Fraction(2, 5): "⅖", Fraction(3, 5): "⅗", Fraction(4, 5): "⅘", Fraction(1, 6): "⅙",
        Fraction(5, 6): "⅚", Fraction(1, 8): "⅛", Fraction(3, 8): "⅜", Fraction(5, 8): "⅝", Fraction(7, 8): "⅞",
    ]

    private static func format(_ fraction: Fraction, locale: Locale) -> String {
        let whole = fraction.numerator / fraction.denominator
        let remainder = Fraction(fraction.numerator % fraction.denominator, fraction.denominator)
        if remainder.numerator == 0 {
            return whole.formatted(.number.locale(locale))
        }
        guard let glyph = glyphs[remainder] else {
            return decimal(Double(fraction.numerator) / Double(fraction.denominator), locale: locale)
        }
        // "1 ½", with a space, the way the server writes it.
        return whole == 0 ? glyph : whole.formatted(.number.locale(locale)) + " " + glyph
    }

    /// Text that never ends a line inside a size: "½-inch" and "1-inch" get a non-breaking
    /// hyphen, so a line never ends "½-" (Hark's review, build 122 round 5).
    static func unbroken(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"([0-9¼½¾⅓⅔⅛⅜⅝⅞])-(?=[A-Za-z])"#, with: "$1\u{2011}", options: .regularExpression)
    }

    /// An amount with another way to measure it, "1 tsp (or 1 bouillon cube)", as the amount
    /// ("1 tsp") and the other way ("or 1 bouillon cube"), so a cooking row keeps the amount in
    /// its column and says the other way under the name (Hark's build 136 review, item 1). Any
    /// other amount comes back as it is, with no other way.
    static func splitOrAmount(_ text: String?) -> (amount: String?, or: String?) {
        guard let text, let open = text.range(of: " (or "), text.hasSuffix(")"),
            open.lowerBound > text.startIndex
        else { return (text, nil) }
        let other = text[open.upperBound..<text.index(before: text.endIndex)]
        guard !other.isEmpty, !other.contains("(") else { return (text, nil) }
        return (String(text[..<open.lowerBound]), "or " + other)
    }

    /// The note under a cooking row's name: another way to measure it first, then how it's
    /// prepped. `nil` when there's neither.
    static func cookNote(or other: String?, prep: String?) -> String? {
        let parts = [other, prep].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// An amount's words as they wrap in a narrow column: a number stays with the word after it
    /// ("1 ½ cups", "15 oz"), so a line never ends on a bare number, but a long amount
    /// ("2 cans (15 oz each)") can take more than one line.
    static func amountWords(_ text: String) -> [String] {
        let glued = unbroken(kitchenFractions(text)).replacingOccurrences(
            of: #"(?<=[0-9¼½¾⅓⅔⅛⅜⅝⅞]) "#, with: "\u{00A0}", options: .regularExpression)
        return glued.split(separator: " ").map(String.init)
    }

    /// A dish's name that wraps only at spaces: "Stir-Fry" and "Cart-Style" get a non-breaking
    /// hyphen, so a title never breaks "Stir-" / "Fry" (Hark's build 123 review, round 12).
    static func unbrokenTitle(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?<=\p{L})-(?=\p{L})"#, with: "\u{2011}", options: .regularExpression)
    }

    /// An amount that stays on one line: "1 ½ Tbsp" and "¼ cup" never split between the number
    /// and the unit.
    static func unbrokenAmount(_ text: String) -> String {
        unbroken(kitchenFractions(text)).replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    /// An amount as written by a person or a source, in the kitchen form: "1 1/2 cups" and
    /// "1½ cups" read "1 ½ cups", "1/2 tsp" reads "½ tsp". Fractions without a glyph stay.
    static func kitchenFractions(_ text: String) -> String {
        let glyphFor: [String: String] = [
            "1/2": "½", "1/3": "⅓", "2/3": "⅔", "1/4": "¼", "3/4": "¾", "1/8": "⅛", "3/8": "⅜", "5/8": "⅝",
            "7/8": "⅞",
        ]
        var out = text
        for (fraction, glyph) in glyphFor {
            out = out.replacingOccurrences(
                of: #"(?<![0-9/])"# + NSRegularExpression.escapedPattern(for: fraction) + #"(?![0-9/])"#,
                with: glyph, options: .regularExpression)
        }
        // "1½" and "1  ½" read "1 ½".
        return out.replacingOccurrences(
            of: #"([0-9])\s*([½⅓⅔¼¾⅛⅜⅝⅞])"#, with: "$1 $2", options: .regularExpression)
    }

    /// An ingredient name in Title Case, the way the server sends it (copytext.IngredientName):
    /// "bow tie pasta" reads "Bow Tie Pasta", "cream of mushroom soup" reads "Cream of Mushroom
    /// Soup". A word with a capital inside it is the household's own spelling ("iPhone", "BBQ").
    /// A note after the name ("Lemon, zested") stays as written. Covers recipes saved before the
    /// server did this.
    static func displayName(_ name: String) -> String {
        let head: Substring
        let tail: Substring
        if let comma = name.range(of: ", ") {
            (head, tail) = (name[..<comma.lowerBound], name[comma.lowerBound...])
        } else {
            (head, tail) = (Substring(name), "")
        }
        var first = true
        let words = head.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
            guard !word.isEmpty else { return "" }
            defer { first = false }
            if !first, minorWords.contains(word.lowercased()) { return String(word) }
            return word.split(separator: "-", omittingEmptySubsequences: false).map(capitalFirst).joined(separator: "-")
        }
        return words.joined(separator: " ") + tail
    }

    private static let minorWords: Set<String> = [
        "a", "an", "and", "as", "at", "by", "for", "from", "in", "of", "on", "or", "the", "to", "with", "&",
    ]

    /// `word` with its first letter capitalized, unless a later letter already is.
    private static func capitalFirst(_ word: Substring) -> String {
        guard let index = word.firstIndex(where: \.isLetter), word[index].isLowercase,
            word[word.startIndex..<index].allSatisfy({ "(\"“".contains($0) }),
            !word[word.index(after: index)...].contains(where: \.isUppercase)
        else { return String(word) }
        return String(word[..<index]) + word[index].uppercased() + String(word[word.index(after: index)...])
    }

    private static func decimal(_ value: Double, locale: Locale) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)).locale(locale))
    }

    /// A reduced, non-negative fraction parsed from `"n"` or `"n/d"`.
    private struct Fraction: Hashable {
        let numerator: Int
        let denominator: Int

        init(_ numerator: Int, _ denominator: Int) {
            let divisor = Self.gcd(numerator, denominator)
            self.numerator = divisor == 0 ? numerator : numerator / divisor
            self.denominator = divisor == 0 ? denominator : denominator / divisor
        }

        init?(_ string: String) {
            let parts = string.trimmingCharacters(in: .whitespaces).split(
                separator: "/", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), let numerator = Int(parts[0]), numerator >= 0 else { return nil }
            let denominator = parts.count == 2 ? Int(parts[1]) : 1
            guard let denominator, denominator > 0 else { return nil }
            self.init(numerator, denominator)
        }

        private static func gcd(_ a: Int, _ b: Int) -> Int {
            b == 0 ? a : gcd(b, a % b)
        }
    }

    // MARK: Units

    /// Whether a unit label should be plural for `value`.
    ///
    /// Only exactly one is singular: "0 cups", "½ cup", "1 cup", "1½ cups". A `> 1` test
    /// reads zero as singular and renders "0 cup". `nil` keeps the singular label, because
    /// an amount with no number to speak of has nothing to agree with.
    static func isPlural(_ value: Double?) -> Bool {
        guard let value else { return false }
        return value == 0 || value > 1
    }

    /// A label for a DinnerOS unit code. `count` has no label ("2 onions"). An unknown
    /// or empty code shows `sourceUnit` as written.
    static func unitLabel(_ unit: String, sourceUnit: String = "", plural: Bool) -> String {
        switch unit {
        case "count": ""
        case "clove": plural ? String(localized: "cloves") : String(localized: "clove")
        case "can": plural ? String(localized: "cans") : String(localized: "can")
        case "package": plural ? String(localized: "packages") : String(localized: "package")
        case "slice": plural ? String(localized: "slices") : String(localized: "slice")
        case "bunch": plural ? String(localized: "bunches") : String(localized: "bunch")
        case "pinch": plural ? String(localized: "pinches") : String(localized: "pinch")
        case "thumb": plural ? String(localized: "thumbs") : String(localized: "thumb")
        case "cup": plural ? String(localized: "cups") : String(localized: "cup")
        case "tsp": String(localized: "tsp")
        case "tbsp": String(localized: "Tbsp")
        case "floz": String(localized: "fl oz")
        case "oz": String(localized: "oz")
        case "lb": String(localized: "lb")
        case "g": String(localized: "g")
        case "kg": String(localized: "kg")
        case "ml": String(localized: "mL")
        case "l": String(localized: "L")
        default: abbreviatedUnit(sourceUnit)
        }
    }

    /// A unit as written by a source, in the app's one short form: "ounce" and "ounces" read
    /// "oz", "kcal" reads "Cal", "tablespoon" reads "Tbsp". Anything else stays as written.
    static func abbreviatedUnit(_ unit: String) -> String {
        let key = unit.trimmingCharacters(in: .whitespaces).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        switch key {
        case "ounce", "ounces", "oz": return String(localized: "oz")
        case "fluid ounce", "fluid ounces", "fl oz", "fl. oz", "floz": return String(localized: "fl oz")
        case "pound", "pounds", "lb", "lbs": return String(localized: "lb")
        case "gram", "grams", "g", "gr": return String(localized: "g")
        case "kilogram", "kilograms", "kg": return String(localized: "kg")
        case "milligram", "milligrams", "mg": return String(localized: "mg")
        case "milliliter", "milliliters", "millilitre", "millilitres", "ml": return String(localized: "mL")
        case "liter", "liters", "litre", "litres", "l": return String(localized: "L")
        case "tablespoon", "tablespoons", "tbsp", "tbs", "tbl": return String(localized: "Tbsp")
        case "teaspoon", "teaspoons", "tsp": return String(localized: "tsp")
        case "kcal", "cal", "cals", "calorie", "calories", "kilocalorie", "kilocalories":
            return String(localized: "Cal")
        default: return unit
        }
    }

    /// Quantity and unit together, for example "½ oz" or "2 cloves". `nil` when the
    /// source gave no amount ("salt, to taste").
    /// The server's `text` wins when it sends one; this is the same format, made here.
    static func amount(_ amount: RecipeAmount, locale: Locale = .autoupdatingCurrent) -> String? {
        if let text = amount.text?.trimmingCharacters(in: .whitespaces), !text.isEmpty { return text }
        guard let quantity = quantity(amount.quantity, value: amount.quantityValue, locale: locale) else {
            return nil
        }
        let unit = unitLabel(amount.unit, sourceUnit: amount.sourceUnit, plural: isPlural(amount.quantityValue))
        return unit.isEmpty ? quantity : "\(quantity) \(unit)"
    }

    // MARK: Counted names

    /// `name` as it reads after a bare count (`amount` with no unit): plural above one, so "2"
    /// over "Red Onion" reads "Red Onions" (Hark's recipe proofread: 637 lines like "2 Lime").
    /// Only the last word of the name changes; a note after ", " stays. A name the count
    /// doesn't make plural ("Broccoli", "Naan Bread"), one already plural, and an amount with a
    /// unit ("2 cans", "1 jar") keep the name as it is.
    static func countedName(_ name: String, amount: String?) -> String {
        guard let amount, let value = bareCount(amount), value > 1 else { return name }
        let head: Substring
        let tail: Substring
        if let comma = name.range(of: ", ") {
            (head, tail) = (name[..<comma.lowerBound], name[comma.lowerBound...])
        } else {
            (head, tail) = (Substring(name), "")
        }
        let lastStart = head.lastIndex(of: " ").map { head.index(after: $0) } ?? head.startIndex
        let last = String(head[lastStart...])
        guard let plural = plural(last) else { return name }
        return String(head[..<lastStart]) + plural + tail
    }

    /// The number in an amount that is only a number ("2", "1½", "1 1/2", "0.5"), or `nil` when
    /// it has a unit or other words.
    static func bareCount(_ amount: String) -> Double? {
        let glyphs: [Character: Double] = [
            "½": 0.5, "⅓": 1.0 / 3, "⅔": 2.0 / 3, "¼": 0.25, "¾": 0.75, "⅛": 0.125, "⅜": 0.375, "⅝": 0.625,
            "⅞": 0.875, "⅕": 0.2, "⅖": 0.4, "⅗": 0.6, "⅘": 0.8, "⅙": 1.0 / 6, "⅚": 5.0 / 6,
        ]
        let text = amount.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        var total = 0.0
        for part in text.split(separator: " ") {
            var digits = ""
            var glyph = 0.0
            for character in part {
                if let value = glyphs[character] {
                    guard glyph == 0 else { return nil }
                    glyph = value
                } else if character.isASCII, character.isNumber || character == "." || character == "/" {
                    guard glyph == 0 else { return nil }
                    digits.append(character)
                } else {
                    return nil
                }
            }
            if digits.contains("/") {
                let pieces = digits.split(separator: "/")
                guard pieces.count == 2, let top = Double(pieces[0]), let bottom = Double(pieces[1]), bottom > 0
                else { return nil }
                total += top / bottom
            } else if !digits.isEmpty {
                guard let number = Double(digits) else { return nil }
                total += number
            }
            total += glyph
        }
        return total
    }

    /// The plural of one word of an ingredient name, or `nil` when it stays as it is: a word
    /// that's already plural, one a count doesn't make plural, or one in capitals ("BBQ").
    static func plural(_ word: String) -> String? {
        let lower = word.lowercased()
        guard let lastLetter = word.last, lastLetter.isLetter, word.contains(where: \.isLowercase) else { return nil }
        // The part after a hyphen decides: "Demi-Baguette" reads "Demi-Baguettes".
        let key = lower.split(separator: "-").last.map(String.init) ?? lower
        if unchangedByCount.contains(key) { return nil }
        if let irregular = irregularPlurals[key] {
            return String(word.dropLast(key.count)) + matchCase(irregular, to: String(word.suffix(key.count)))
        }
        if key.hasSuffix("s") && !key.hasSuffix("ss") { return nil }
        if ["s", "sh", "ch", "x", "z"].contains(where: { key.hasSuffix($0) }) { return word + "es" }
        if key.hasSuffix("y"), key.count > 1,
            let before = key.dropLast().last, !"aeiou".contains(before)
        {
            return String(word.dropLast()) + "ies"
        }
        return word + "s"
    }

    /// `plural` in the capitals of `original`: "Leaf" reads "Leaves".
    private static func matchCase(_ plural: String, to original: String) -> String {
        guard let first = original.first, first.isUppercase else { return plural }
        return plural.prefix(1).uppercased() + plural.dropFirst()
    }

    /// Names a count doesn't make plural: a count of these means heads, loaves or packs.
    private static let unchangedByCount: Set<String> = [
        "asparagus", "arugula", "basil", "beef", "bread", "broccoli", "broccolini", "butter", "cauliflower", "celery",
        "cheese", "chicken", "cilantro", "cod", "corn", "couscous", "cream", "crisp", "crunch", "demi-glace", "glace",
        "dill", "farro", "feta", "fish", "flour", "garlic", "ginger", "gnocchi", "granola", "gyoza", "honey", "hummus",
        "kale", "kimchi", "ketchup", "lettuce", "mayonnaise", "mayo", "meat", "milk", "mint", "mix", "mozzarella",
        "mustard", "naan", "oil", "orzo", "parmesan", "parsley", "pasta", "penne", "pesto", "pork", "quinoa", "ramen",
        "rice", "ricotta", "rigatoni", "salmon", "salsa", "salt", "sauce", "seasoning", "shrimp", "slaw", "spaghetti",
        "spinach", "squash", "stock", "sugar", "tilapia", "tofu", "udon", "vinegar", "water", "yogurt", "zest",
        "paste", "jam", "juice", "ciabatta", "focaccia", "sushi", "kielbasa", "chorizo", "prosciutto", "bacon",
        "sriracha", "tahini", "thyme", "rosemary", "oregano", "sage", "tarragon", "chives", "polenta", "risotto",
    ]

    private static let irregularPlurals: [String: String] = [
        "leaf": "leaves", "loaf": "loaves", "half": "halves", "knife": "knives", "tomato": "tomatoes",
        "potato": "potatoes", "mango": "mangoes", "avocado": "avocados", "jalapeño": "jalapeños",
        "jalapeno": "jalapenos", "chili": "chilies", "chile": "chiles", "radish": "radishes",
    ]

    // MARK: Other values

    /// The minutes to show for a recipe. The API's `cookMinutes` wins because sources report
    /// total time inconsistently (often below prep). Without it, the larger of prep and total
    /// time, which is how the API derives it. `nil` when nothing positive is known.
    static func displayMinutes(cook: Int?, prep: Int?, total: Int?) -> Int? {
        if let cook, cook > 0 { return cook }
        let known = [prep, total].compactMap { $0 }.filter { $0 > 0 }
        return known.max()
    }

    /// For example "30 min", "2 hr", or "4 hr 30 min".
    static func minutes(_ minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        switch (hours, rest) {
        case (0, _): return String(localized: "\(rest) min")
        case (_, 0): return String(localized: "\(hours) hr")
        default: return String(localized: "\(hours) hr \(rest) min")
        }
    }

    static func timesOrdered(_ count: Int) -> String {
        switch count {
        case 0: String(localized: "Not ordered yet")
        case 1: String(localized: "Ordered once")
        default: String(localized: "Ordered \(count) times")
        }
    }

    /// HelloFresh rates difficulty 1–3. Other sources show the raw level.
    static func difficulty(_ level: Int, source: String) -> String {
        switch (source, level) {
        case ("hellofresh", 1): String(localized: "Easy")
        case ("hellofresh", 2): String(localized: "Medium")
        case ("hellofresh", 3): String(localized: "Hard")
        default: String(localized: "Difficulty \(level)")
        }
    }
}

// MARK: - Servings

/// One ingredient as shown for a chosen serving size.
nonisolated struct IngredientLine: Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    /// `nil` when the recipe has no amount for this ingredient at this size.
    let amount: String?
    let isPantryStaple: Bool
    let category: String
    var imageURL: URL? = nil
    /// For example `["Soy", "Wheat"]`; empty when unknown.
    var allergens: [String] = []
    /// How it's prepared: "minced". Shown after the name on the recipe page only.
    var note: String? = nil

    /// "Garlic, minced", or just the name.
    var nameWithNote: String {
        guard let note, !note.isEmpty else { return name }
        return "\(name), \(note)"
    }

    /// The name as it reads under its amount: plural after a bare count above one ("2" over
    /// "Red Onions"). `name` stays as the recipe has it, for matching.
    var shownName: String { RecipeFormat.countedName(name, amount: amount) }

    /// `shownName` with the note: "Red Onions, sliced".
    var shownNameWithNote: String {
        guard let note, !note.isEmpty else { return shownName }
        return "\(shownName), \(note)"
    }
}

extension Recipe {
    /// Serving sizes the recipe was authored for, ascending. Falls back to the sizes
    /// found in ingredient amounts when `servings` is empty.
    nonisolated var servingOptions: [Int] {
        let sizes = servings.isEmpty ? ingredients.flatMap { $0.amounts.map(\.servings) } : servings
        return Array(Set(sizes.filter { $0 > 0 })).sorted()
    }

    /// The household's default when the recipe offers it, else the smallest larger
    /// size, else the largest. `nil` when the recipe has no sizes.
    nonisolated func preferredServings(householdDefault: Int?) -> Int? {
        let options = servingOptions
        guard let target = householdDefault else { return options.first }
        return options.first { $0 >= target } ?? options.last
    }

    /// Ingredients with the amounts authored for `servings`. Amounts are never derived
    /// from another size: a size without an authored amount shows none.
    nonisolated func ingredientLines(servings: Int, locale: Locale = .autoupdatingCurrent) -> [IngredientLine] {
        ingredients.enumerated().map { index, ingredient in
            IngredientLine(
                id: "\(index)-\(ingredient.ingredientID)",
                name: ingredient.name,
                amount: ingredient.amounts.first { $0.servings == servings }
                    .flatMap { RecipeFormat.amount($0, locale: locale) },
                isPantryStaple: ingredient.pantryStaple,
                category: ingredient.category,
                imageURL: ingredient.imageURL,
                allergens: ingredient.allergens,
                note: ingredient.note?.trimmingCharacters(in: .whitespaces))
        }
    }
}
