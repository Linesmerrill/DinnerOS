import Foundation

/// Every place something outside the app can open it to: a Home Screen quick action, a widget,
/// or a `dinneros://` link. They all go through `AppIntentRouter.open(_:)`, and the signed-in tab
/// shell (`MainTabView`) is the one place that acts on them, so a destination waits through
/// sign-in, Face ID at launch and household setup, and lands once.
nonisolated enum AppDestination: Equatable, Sendable {
    /// Tonight's meal on the Menu, or the Menu on this week when nothing is planned tonight.
    case tonight
    /// The Add a Recipe choices.
    case addRecipe
    /// The Menu's All Meals search, open with the keyboard up.
    case searchMeals
    /// A recipe's page on the Menu (a widget's meal).
    case recipe(id: String, name: String)
    /// Plan this week with Autopilot.
    case autopilot
    case shop
    case menu

    init(widgetLink: DinnerWidgetLink) {
        switch widgetLink {
        case .recipe(let id, let name): self = .recipe(id: id, name: name)
        case .autopilot: self = .autopilot
        case .shop: self = .shop
        case .menu: self = .menu
        }
    }

    /// The widgets' links (`DinnerWidgetLink`), and `dinneros://tonight`, `dinneros://add-recipe`
    /// and `dinneros://search`. Invitation and invite code links are not places: they're handled
    /// by `HouseholdStore` and `PlusStore`.
    init?(url: URL) {
        if let link = DinnerWidgetLink(url: url) {
            self.init(widgetLink: link)
            return
        }
        guard url.scheme == "dinneros" else { return nil }
        switch url.host {
        case "tonight": self = .tonight
        case "add-recipe": self = .addRecipe
        case "search": self = .searchMeals
        default: return nil
        }
    }
}

/// The Home Screen quick actions (press and hold the app icon), in `Info.plist` as
/// `UIApplicationShortcutItems`. The raw value is each item's `UIApplicationShortcutItemType`.
nonisolated enum QuickAction: String, CaseIterable, Sendable {
    case tonight = "dinneros.tonight"
    case addRecipe = "dinneros.add-recipe"
    case searchMeals = "dinneros.search-meals"

    /// An item's type, as the system hands it over. `nil` for one this build doesn't know (an
    /// older or newer build's).
    init?(type: String) {
        self.init(rawValue: type)
    }

    var destination: AppDestination {
        switch self {
        case .tonight: .tonight
        case .addRecipe: .addRecipe
        case .searchMeals: .searchMeals
        }
    }

    /// The QA hook's short name: `tonight`, `add-recipe` or `search-meals`.
    var shortName: String {
        String(rawValue.dropFirst("dinneros.".count))
    }

    init?(shortName: String) {
        self.init(rawValue: "dinneros.\(shortName)")
    }
}

/// Which of tonight's meals the Tonight's Dinner quick action opens: the first main dish planned
/// for today, in the order the household added them, or an add-on when that's all there is (as
/// Siri's answer does). `nil` when nothing is planned tonight, or `today` isn't in the shown week.
nonisolated enum TonightMeal {
    static func entry(in plan: Plan?, today: PlanDay?) -> PlanEntry? {
        guard let plan, let today else { return nil }
        let tonight = plan.entries(on: today)
        return tonight.first { !$0.recipe.isAddon } ?? tonight.first
    }
}
