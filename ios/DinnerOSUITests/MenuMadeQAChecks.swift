import XCTest

/// Made badges on the Menu's meal cards (Hark's build 124 review: Garlic Bread, made with Beef
/// Flautas, had no Made badge beside theirs on the upright iPad). An add-on shows Made like a
/// main dish when it's made.
enum MenuMadeQAChecks {
    /// One meal card as the screen reads it: whether it's an add-on, its day, and whether it
    /// says Made.
    struct Card: Equatable {
        let name: String
        let day: String
        let isAddOn: Bool
        let isMade: Bool
    }

    /// The card a spoken label describes: "Garlic Bread, Sunday, 15 minutes, quick, add-on,
    /// Serves 2, Made". `nil` for a label that isn't a meal card's.
    static func card(label: String, isAddOn: Bool) -> Card? {
        let parts = label.components(separatedBy: ", ")
        guard parts.count >= 2 else { return nil }
        return Card(name: parts[0], day: parts[1], isAddOn: isAddOn, isMade: parts.contains("Made"))
    }

    /// Problems with `cards`: an add-on planned for the night of a dinner that was made that
    /// doesn't say Made. The test household marks its add-on made with its dinner
    /// (scripts/qa-starter-library.sh menu), so this holds there.
    static func problems(_ cards: [Card], screen: String) -> [String] {
        var out: [String] = []
        for addOn in cards where addOn.isAddOn {
            let dinners = cards.filter { !$0.isAddOn && $0.day == addOn.day }
            if dinners.contains(where: \.isMade), !addOn.isMade {
                out.append("\(screen): \(addOn.name) has no Made badge beside its \(addOn.day) dinner’s")
            }
        }
        return out
    }

    /// Reads the meal cards on the screen in one snapshot and checks their Made badges.
    @MainActor
    static func check(_ app: XCUIApplication, screen: String) -> [String] {
        guard let root = try? app.snapshot() else { return [] }
        var cards: [Card] = []
        func labels(_ element: any XCUIElementSnapshot) -> [String] {
            [element.label] + element.children.flatMap(labels)
        }
        func walk(_ element: any XCUIElementSnapshot) {
            if element.identifier.hasPrefix(MenuQAChecks.cardPrefix) {
                let isAddOn = element.identifier.hasPrefix(MenuQAChecks.addOnPrefix)
                if let label = labels(element).first(where: { $0.components(separatedBy: ", ").count >= 3 }),
                    let card = card(label: label, isAddOn: isAddOn)
                {
                    cards.append(card)
                }
                return
            }
            element.children.forEach(walk)
        }
        walk(root)
        print("QA-INFO: \(screen) meal cards \(cards.map { "\($0.name) \($0.day)\($0.isMade ? " Made" : "")" })")
        return problems(cards, screen: screen)
    }
}
