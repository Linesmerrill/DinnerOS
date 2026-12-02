import Foundation

/// What one prep card shows, apart from the view: the amount to keep out, the freezer bags
/// at the chosen count, the leftover line, the button's name, and what VoiceOver says
/// (docs/shopping-providers.md#the-prep-plan).
///
/// The card is a picture of the counter, not a paragraph: a "this week" amount to weigh out
/// and one frozen bag per future dinner. Every number here comes from the API — the bag size,
/// its thaw time, and the leftover each travel with their count — so changing the count can
/// never show another count's thaw time or leftover.
nonisolated struct PrepCardPresentation: Equatable, Sendable {
    let card: PrepCard
    /// The bag count in effect: the member's choice, or the API's suggestion, always within
    /// `bagRange`.
    let bags: Int
    let locale: Locale

    init(card: PrepCard, chosenBags: Int? = nil, locale: Locale = .autoupdatingCurrent) {
        self.card = card
        self.locale = locale
        let suggested = card.portions?.portions ?? 0
        let range = Self.bagRange(for: card)
        self.bags = min(max(chosenBags ?? suggested, range.lowerBound), range.upperBound)
    }

    // MARK: - Bag count

    /// The most whole dinner-sized bags the surplus holds; zero when it holds none, or when
    /// the card isn't freezable.
    var maxBags: Int { Self.bagRange(for: card).upperBound }

    /// The counts the add/remove controls move through. At least one bag whenever there is
    /// one to freeze: "none" is Skip, and a finished card with no bags would read as the
    /// suggestion to the API.
    var bagRange: ClosedRange<Int> { Self.bagRange(for: card) }

    var canAddBag: Bool { bags < bagRange.upperBound }
    var canRemoveBag: Bool { bags > bagRange.lowerBound }
    /// True when there is a bag row at all.
    var hasBags: Bool { bags > 0 }

    private static func bagRange(for card: PrepCard) -> ClosedRange<Int> {
        guard card.freezable, let plan = card.portions else { return 0...0 }
        let most = max(plan.options.map(\.portions).max() ?? 0, plan.portions)
        return most > 0 ? 1...most : 0...0
    }

    // MARK: - Amounts

    /// The pack line under the name, "24 oz pack".
    var packText: String? {
        guard let bought = card.boughtText, !bought.isEmpty else { return nil }
        return String(localized: "\(bought) pack")
    }

    /// The "this week" readout, "10 oz".
    var keepText: String {
        if let reserved = card.portions?.reservedText, !reserved.isEmpty { return reserved }
        if let needed = card.neededText, !needed.isEmpty { return needed }
        return card.needed + " " + card.unit
    }

    /// Who the kept amount is for: "for Tuesday's Citrus Pork Tacos". Meals already cooked
    /// are left out when any are still ahead; a card with no planned meals says "this week".
    var keepCaption: String {
        String(localized: "for \(mealsPhrase)")
    }

    /// One bag's readout, "10 oz" — every bag is one dinner, so they are all the same size.
    var bagText: String {
        guard let plan = card.portions else { return "" }
        return plan.option(bags)?.sizeText ?? plan.portionSizeText
    }

    /// One bag's thaw time, short enough for a small card: "about 3 hr to thaw".
    var thawText: String {
        guard let thaw else { return "" }
        if thaw.hours > 0, thaw.hours < 24 {
            return String(localized: "about \(thaw.hours) hr to thaw")
        }
        return String(localized: "\(thaw.summary) to thaw")
    }

    /// The small line under the bags when less than a bag is left:
    /// "4 oz left over. Throw it in for a little more protein, or toss it.". `nil` when nothing is.
    var leftoverLine: String? {
        guard let leftover = leftoverText else { return nil }
        return String(localized: "\(leftover) left over. \(leftoverAdvice)")
    }

    /// What to do with less than a bag. Meat can go into the meal as extra protein.
    private var leftoverAdvice: String {
        card.category == "meat-seafood"
            ? String(localized: "Throw it in for a little more protein, or toss it.")
            : String(localized: "Cook it in or toss it.")
    }

    /// Names what the button actually does: whole dinner-sized bags, or just "Done".
    var buttonTitle: String {
        switch bags {
        case 0: String(localized: "Done")
        case 1: String(localized: "Freeze 1 Bag")
        default: String(localized: "Freeze \(bags) Bags")
        }
    }

    /// True when there's nothing to freeze, only a little left over to cook in or toss. It
    /// isn't something to put away, so the banner lists it apart from the bags.
    var isExtraOnly: Bool { card.freezable && !hasBags && leftoverText != nil }

    /// The extra, "6 oz", for a card that is only extra.
    var extraText: String? { isExtraOnly ? leftoverText : nil }

    /// True when the bag count is the API's suggestion, so its ready-made banner words fit.
    private var isSuggestedCount: Bool { bags == (card.portions?.portions ?? 0) || !card.freezable }

    /// The banner row's short line on what to do with it: "23 oz left after this week" to
    /// freeze, "4 oz extra" when there's less than a bag, or "Keep 10 oz" when it doesn't
    /// freeze. The API's words when it sent them; the same words built here for another count.
    var glanceText: String {
        if isSuggestedCount, let text = card.glanceText, !text.isEmpty { return text }
        if hasBags {
            if let rest = card.restText, !rest.isEmpty { return String(localized: "\(rest) left after this week") }
            return bags == 1
                ? String(localized: "1 bag, \(bagText)") : String(localized: "\(bags) bags, \(bagText) each")
        }
        if let leftoverText { return String(localized: "\(leftoverText) extra") }
        return String(localized: "Keep \(keepText)")
    }

    /// The small line under the banner row, how what's left splits up so the two lines add
    /// up: "Freeze 2 bags of 10 oz, 3 oz extra.", or why less than a bag isn't frozen. `nil`
    /// when there's nothing to add. What the pantry had stays on the card (build 123, Hark:
    /// "You already have 9 oz." under "2 bags, 10 oz each" added up to nothing).
    var glanceNote: String? {
        if isSuggestedCount, card.glanceText?.isEmpty == false {
            guard let note = card.glanceNote, !note.isEmpty else { return nil }
            return note
        }
        if isExtraOnly { return PrepBannerPresentation.extrasNote }
        guard hasBags else { return nil }
        guard let rest = card.restText, !rest.isEmpty else {
            // An older server: the row already says the bags, so only the extra is left.
            return leftoverText.map { String(localized: "Plus \($0) extra.") }
        }
        let freeze =
            bags == 1
            ? String(localized: "Freeze 1 bag of \(bagText)") : String(localized: "Freeze \(bags) bags of \(bagText)")
        guard let leftoverText else { return freeze + "." }
        return String(localized: "\(freeze), \(leftoverText) extra.")
    }

    /// "1 bag to freeze", for the banner and the count announcement.
    var bagCountText: String {
        bags == 1 ? String(localized: "1 bag to freeze") : String(localized: "\(bags) bags to freeze")
    }

    // MARK: - VoiceOver

    /// "Keep 10 ounces of ground pork out for Tuesday's Citrus Pork Tacos".
    var keepAccessibilityLabel: String {
        String(
            localized: "Keep \(Self.spoken(keepText)) of \(card.name.lowercased(with: locale)) out for \(mealsPhrase)")
    }

    /// "Freezer bag 1 of 2, 10 ounces, about 3 hours to thaw".
    func bagAccessibilityLabel(_ index: Int) -> String {
        let size = Self.spoken(bagText)
        guard let thaw else { return String(localized: "Freezer bag \(index) of \(bags), \(size)") }
        return String(localized: "Freezer bag \(index) of \(bags), \(size), \(thaw.summary) to thaw")
    }

    /// The leftover line as it should be read: ounces, not "oz".
    var leftoverAccessibilityLabel: String? {
        guard let leftover = leftoverText else { return nil }
        return String(localized: "\(Self.spoken(leftover)) left over. \(leftoverAdvice)")
    }

    /// Announced after a bag is added or removed.
    var bagCountAnnouncement: String { bagCountText }

    // MARK: - Details

    private var thaw: PantryThaw? {
        guard let plan = card.portions else { return nil }
        return plan.option(bags)?.thaw ?? plan.thaw
    }

    private var leftoverText: String? {
        guard card.freezable, let plan = card.portions else { return nil }
        let text: String?
        if let option = plan.option(bags) {
            text = option.leftoverText
        } else if bags == plan.portions {
            text = plan.leftoverText
        } else {
            text = nil
        }
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    private var mealsPhrase: String {
        let upcoming = card.meals.filter { !$0.past }
        let meals = upcoming.isEmpty ? card.meals : upcoming
        guard !meals.isEmpty else { return String(localized: "this week") }
        let names = meals.map { meal in
            meal.planDay.map { String(localized: "\($0.name(locale: locale))’s \(meal.recipeName)") }
                ?? meal.recipeName
        }
        return names.formatted(.list(type: .and).locale(locale))
    }

    /// "10 oz" as VoiceOver should say it, "10 ounces"; "3 lb 6 oz" as "3 pounds 6 ounces".
    /// Units other than weights are left as the API wrote them.
    static func spoken(_ amount: String) -> String {
        let words = amount.split(separator: " ").map(String.init)
        var out: [String] = []
        for (i, word) in words.enumerated() {
            let one = i > 0 && words[i - 1] == "1"
            // "9 oz." at the end of a sentence keeps its period.
            let mark = word.hasSuffix(".") || word.hasSuffix(",") ? String(word.suffix(1)) : ""
            switch word.dropLast(mark.count) {
            case "oz": out.append((one ? String(localized: "ounce") : String(localized: "ounces")) + mark)
            case "lb": out.append((one ? String(localized: "pound") : String(localized: "pounds")) + mark)
            default: out.append(word)
            }
        }
        return out.joined(separator: " ")
    }
}

/// The Shop and Pantry banner's short version of the session: the first card still to do,
/// or a row per card when there's more than one.
nonisolated struct PrepBannerPresentation: Equatable, Sendable {
    let session: PrepSession
    /// The card the banner shows — the first nobody has answered.
    let card: PrepCard?
    /// Every card still to do, in the session's order.
    let pendingCards: [PrepCard]

    /// How many rows the banner lists before "and N more".
    static let maxRows = 4

    init(session: PrepSession) {
        self.session = session
        self.pendingCards = session.cards.filter { !$0.isAnswered }
        self.card = pendingCards.first
    }

    /// True when the banner lists each item instead of showing one.
    var listsItems: Bool { pendingCards.count > 1 }

    private var presentations: [PrepCardPresentation] { pendingCards.map { PrepCardPresentation(card: $0) } }

    /// The items to put away: bags to freeze, or amounts to keep out. At most `maxRows`.
    var rows: [PrepCardPresentation] {
        Array(presentations.filter { !$0.isExtraOnly }.prefix(Self.maxRows))
    }

    /// The items with only a little left over, too little to freeze, in the rows left over.
    var extraRows: [PrepCardPresentation] {
        Array(presentations.filter(\.isExtraOnly).prefix(Self.maxRows - rows.count))
    }

    /// One row as VoiceOver reads it, its note included: "Ground Pork, 23 ounces left after this
    /// week. Freeze 2 bags of 10 ounces, 3 ounces extra".
    private static func spokenRow(_ row: PrepCardPresentation) -> String {
        var text = "\(row.card.name), \(PrepCardPresentation.spoken(row.glanceText))"
        if let note = row.glanceNote {
            let spoken = PrepCardPresentation.spoken(note)
            text += ". " + (spoken.hasSuffix(".") ? String(spoken.dropLast()) : spoken)
        }
        return text
    }

    /// The line under an item with less than a bag, the API's word when it sends one.
    static let extrasNote = String(localized: "Too little to freeze. Cook it in or toss it.")

    /// "1 bag to freeze" when anything is being frozen; otherwise what the rows are. Counts
    /// every item still to do, not only the rows shown: with five items and four rows it said
    /// "8 bags to freeze" for ten (Hark's build 123 review, round 12).
    var countTitle: String {
        let toPutAway = presentations.filter { !$0.isExtraOnly }
        let bags = toPutAway.reduce(0) { $0 + $1.bags }
        if bags == 1 { return String(localized: "1 bag to freeze") }
        if bags > 1 { return String(localized: "\(bags) bags to freeze") }
        if !toPutAway.isEmpty { return String(localized: "\(toPutAway.count) things to put away") }
        return String(localized: "A little extra this week")
    }

    /// "And 2 more", or `nil` when every item has a row.
    var moreText: String? {
        let more = pendingCards.count - rows.count - extraRows.count
        return more > 0 ? String(localized: "And \(more) more") : nil
    }

    /// "10 oz this week".
    var amountText: String? {
        guard let card else { return nil }
        return String(localized: "\(PrepCardPresentation(card: card).keepText) this week")
    }

    /// "1 bag to freeze", or "3 items to put away" when there is more than one card.
    var detailText: String? {
        if session.pending > 1 {
            return String(localized: "\(session.pending) items to put away")
        }
        guard let card else { return nil }
        let presentation = PrepCardPresentation(card: card)
        return presentation.hasBags ? presentation.bagCountText : nil
    }

    /// True when the detail line is about the freezer, so it takes the freezer's ice blue.
    var detailIsFreezer: Bool {
        guard session.pending <= 1, let card else { return false }
        return PrepCardPresentation(card: card).hasBags
    }

    /// The row read as one sentence.
    var accessibilityLabel: String {
        if listsItems {
            var parts = [String(localized: "Put the groceries away"), countTitle]
            parts += (rows + extraRows).map(Self.spokenRow)
            if let moreText { parts.append(moreText) }
            return parts.joined(separator: ". ")
        }
        guard let card else { return session.headline }
        let presentation = PrepCardPresentation(card: card)
        var parts = [
            String(localized: "Put the groceries away"), card.name,
            String(localized: "\(PrepCardPresentation.spoken(presentation.keepText)) this week"),
        ]
        if let detailText { parts.append(detailText) }
        return parts.joined(separator: ", ")
    }
}

/// The checklist's last screen, in words: a title, at most one line under it that says
/// something the title doesn't, and Go Back only when an item was skipped (Hark's build 123
/// review, round 12: "All Put Away" over "Everything's put away.", and Go Back with nothing
/// skipped).
nonisolated struct PrepSummaryText: Equatable, Sendable {
    let title: String
    let detail: String?
    /// The button back to the skipped items; `nil` when none was skipped.
    let goBackTitle: String?
    let systemImage: String

    /// `answers`: the answers given on this phone, for the bag counts chosen there before the
    /// API has them.
    init(session: PrepSession?, answers: [PendingPrepAnswer] = [], locale: Locale = .autoupdatingCurrent) {
        let skipped = (session?.cards ?? []).filter { $0.status == .skipped }
        if session == nil || session?.state == .nothingToPrep {
            title = String(localized: "Nothing to Prep")
            detail = String(localized: "Every pack was about the size this week needs.")
            goBackTitle = nil
            systemImage = "checkmark.seal"
        } else if skipped.isEmpty {
            title = String(localized: "All Put Away")
            // Where it all went, in one line, so the end isn't an empty screen (Hark's build 124
            // review): "3 bags in the freezer, 2 items in the fridge."
            detail = session.flatMap { Self.whereItWent(session: $0, answers: answers) }
            goBackTitle = nil
            systemImage = "checkmark.circle.fill"
        } else {
            let names = skipped.map(\.name).formatted(.list(type: .and).locale(locale))
            title = String(localized: "Done for Now")
            detail = String(localized: "You skipped \(names).")
            goBackTitle =
                skipped.count == 1
                ? String(localized: "Go Back to \(skipped[0].name)") : String(localized: "Go Back to the Skipped Ones")
            systemImage = "snowflake"
        }
    }
}

nonisolated extension PrepSummaryText {
    /// "3 bags in the freezer, 2 items in the fridge." from the finished cards: a card frozen in
    /// bags counts its bags, a pack already frozen counts as an item in the freezer, and the
    /// rest went in the fridge. `nil` when nothing was put away.
    static func whereItWent(session: PrepSession, answers: [PendingPrepAnswer]) -> String? {
        var chosen: [String: Int?] = [:]
        for answer in answers where answer.week == session.week && answer.status == .done {
            chosen.updateValue(answer.portions, forKey: answer.cardID)
        }
        var bags = 0
        var frozenItems = 0
        var fridgeItems = 0
        for card in session.cards where card.status == .done {
            let cardBags: Int
            if let pending = chosen[card.id] {
                // Saving still: the count chosen here, or the card's suggestion when none was.
                cardBags = card.freezable ? (pending ?? card.portions?.portions ?? 0) : 0
            } else {
                cardBags = card.frozenPortions
            }
            if cardBags > 0 {
                bags += cardBags
            } else if card.frozen {
                frozenItems += 1
            } else {
                fridgeItems += 1
            }
        }
        var parts: [String] = []
        if bags > 0 {
            parts.append(
                bags == 1 ? String(localized: "1 bag in the freezer") : String(localized: "\(bags) bags in the freezer")
            )
        }
        if frozenItems > 0 {
            parts.append(
                frozenItems == 1
                    ? String(localized: "1 item in the freezer")
                    : String(localized: "\(frozenItems) items in the freezer"))
        }
        if fridgeItems > 0 {
            parts.append(
                fridgeItems == 1
                    ? String(localized: "1 item in the fridge")
                    : String(localized: "\(fridgeItems) items in the fridge"))
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: ", ") + "."
    }
}

/// Where the checklist card rests against its bar. A block the bar would cut across (the bag
/// label, a suggestion, the reminder) starts just below the bar instead, so the card at rest
/// shows only whole blocks and the rest is a plain scroll away (Hark's build 123 review, round
/// 12: "Write on Each Bag" sat half under the bar).
nonisolated enum PrepFold {
    /// How far below the bar a pushed block starts.
    static let gap: CGFloat = 12

    /// `blocks`: each block's natural top and height in the scroll content, in order.
    /// `visible`: how much of the content shows above the bar at rest. Returns the block to
    /// start below the bar and how far to move it, or `nil` when no block is cut. The first
    /// block never moves, and neither does one that starts in the top half: moving it would
    /// leave a screen mostly empty (large text).
    static func push(blocks: [(top: CGFloat, height: CGFloat)], visible: CGFloat) -> (index: Int, amount: CGFloat)? {
        guard visible > 0 else { return nil }
        for (index, block) in blocks.enumerated() {
            if block.top >= visible { return nil }
            guard block.top + block.height > visible + 0.5 else { continue }
            guard index > 0, block.top > visible / 2 else { return nil }
            return (index, visible - block.top + gap)
        }
        return nil
    }
}
