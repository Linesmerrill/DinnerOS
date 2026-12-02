import SwiftUI

/// The tab shell's selection and the navigation stacks a notification can open, in the
/// environment of everything the shell shows, including sheets presented over it (the bell).
/// `nil` outside the tab shell, where there are no tabs to switch.
///
/// One object instead of an action per screen, so a new screen or sheet gets tab switching
/// by being inside the shell, not by being wired to it.
@Observable
final class TabRouter {
    var selection: AppTab = .menu
    var menuPath = NavigationPath()
    var pantryPath = NavigationPath()
    var householdPath = NavigationPath()
    /// A tapped push of a type this build doesn't know opens the bell.
    var showsNotifications = false
    /// The free month checklist's Plan a Dinner: the Menu opens Add Recipes.
    var addMealsRequested = false
    /// The free month checklist's Add a Recipe: the Menu opens the Add a Recipe choices.
    var addRecipeRequested = false
    /// A quick action or link for the Menu itself: tonight's meal, or the meal search.
    var menuRequest: MenuRequest?
    /// All Meals opens its search with the keyboard up (the Search Meals quick action).
    var mealSearchRequested = false

    /// Set by the tab shell (`MainTabView.configureRouter()`).
    @ObservationIgnored var check = NotificationSubjectCheck(pantryItemExists: { _ in true })
    /// Shows a week on the Shop tab. Set by the tab shell, which owns the shopping store.
    @ObservationIgnored var showWeek: (ISOWeek) -> Void = { _ in }

    /// Switches to Shop and shows `week`, for example from a grocery list.
    func openShop(_ week: ISOWeek) {
        selection = .shop
        showWeek(week)
    }

    /// Opens a notification's screen, or the nearest one when its subject is gone, and
    /// returns what it opened. The bell and tapped pushes both come here.
    @discardableResult
    func open(_ destination: NotificationDestination) async -> NotificationDestination {
        let resolved = await NotificationRouting.resolve(destination, check: check)
        show(resolved)
        return resolved
    }

    /// Opens a quick action's, widget's or link's destination (`AppDestination`) from the first
    /// screen of its tab. Setting the stack, never adding to it, so asking twice doesn't stack.
    func open(_ destination: AppDestination) {
        showsNotifications = false
        switch destination {
        case .shop:
            selection = .shop
            return
        case .tonight:
            menuRequest = .tonight
        case .searchMeals:
            menuRequest = .searchMeals
        case .addRecipe:
            addRecipeRequested = true
        case .autopilot, .menu, .recipe:
            break
        }
        selection = .menu
        switch destination {
        case .recipe(let id, let name):
            menuPath = NavigationPath([RecipeSummary.placeholder(id: id, name: name, imageURLString: nil)])
        case .tonight:
            // The Menu replaces the stack once it knows tonight's meal, so pressing it again on
            // that meal's page doesn't go back and forward.
            break
        default:
            menuPath = NavigationPath()
        }
    }

    /// Switches to a destination as it is, without checking its subject.
    func show(_ destination: NotificationDestination) {
        switch destination {
        case .pantryItem(let id):
            selection = .pantry
            pantryPath = NavigationPath([PantryItemRoute(itemID: id)])
        case .pantryThaw, .pantry:
            selection = .pantry
            pantryPath = NavigationPath()
        case .shopWeek(let week):
            openShop(week)
        case .shop:
            selection = .shop
        case .plusInvites:
            selection = .household
            householdPath = NavigationPath([PlusInvitesRoute()])
        case .notifications:
            showsNotifications = true
        }
    }
}

/// Give a Free Month, opened from a notification that an invite counted.
struct PlusInvitesRoute: Hashable {}

/// What a quick action or link asks of the Menu once it's on screen.
enum MenuRequest: Equatable {
    /// Tonight's meal, or this week when nothing is planned tonight.
    case tonight
    /// All Meals' search, open with the keyboard up.
    case searchMeals
}
