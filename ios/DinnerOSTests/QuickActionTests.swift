import Foundation
import SwiftUI
import Testing
import UIKit

@testable import DinnerOS

/// Home Screen quick actions and the one router every outside destination goes through.
@MainActor
struct QuickActionTests {
    // MARK: Shortcut types

    @Test func eachShortcutTypeOpensItsDestination() {
        #expect(QuickAction(type: "dinneros.tonight")?.destination == .tonight)
        #expect(QuickAction(type: "dinneros.add-recipe")?.destination == .addRecipe)
        #expect(QuickAction(type: "dinneros.search-meals")?.destination == .searchMeals)
        // Another build's type, or none, opens nothing.
        #expect(QuickAction(type: "dinneros.shop") == nil)
        #expect(QuickAction(type: "") == nil)
    }

    /// The types in Info.plist are the ones the app knows, in the order they show.
    @Test func infoPlistListsTheThreeInOrder() throws {
        let items = try #require(
            Bundle.main.object(forInfoDictionaryKey: "UIApplicationShortcutItems") as? [[String: Any]])
        #expect(
            items.compactMap { $0["UIApplicationShortcutItemType"] as? String } == QuickAction.allCases.map(\.rawValue))
        #expect(
            items.compactMap { $0["UIApplicationShortcutItemTitle"] as? String } == [
                "Tonight’s Dinner", "Add a Recipe", "Search Meals",
            ])
        #expect(
            items.compactMap { $0["UIApplicationShortcutItemIconSymbolName"] as? String } == [
                "fork.knife", "plus", "magnifyingglass",
            ])
        for item in items {
            let title = try #require(item["UIApplicationShortcutItemTitle"] as? String)
            #expect(!title.contains("—") && !title.contains("–"), "\(title) has a dash")
        }
    }

    @Test func handlingAShortcutAsksTheRouter() {
        let router = AppIntentRouter()
        #expect(
            QuickActions.handle(
                UIApplicationShortcutItem(type: "dinneros.add-recipe", localizedTitle: "x"), router: router))
        #expect(router.pendingDestination == .addRecipe)
        let other = AppIntentRouter()
        #expect(
            !QuickActions.handle(
                UIApplicationShortcutItem(type: "com.example.other", localizedTitle: "x"), router: other))
        #expect(other.pendingDestination == nil)
    }

    @Test func qaHookNamesTheSameShortcuts() {
        #expect(QuickAction(shortName: "tonight") == .tonight)
        #expect(QuickAction(shortName: "add-recipe") == .addRecipe)
        #expect(QuickAction(shortName: "search-meals") == .searchMeals)
        #expect(QuickAction(shortName: "nope") == nil)
        #expect(QuickAction.allCases.allSatisfy { QuickAction(shortName: $0.shortName) == $0 })
        #if DEBUG
            #expect(
                QuickActions.qaLaunchItem(environment: ["QA_QUICK_ACTION": "search-meals"])?.type
                    == "dinneros.search-meals")
            #expect(QuickActions.qaLaunchItem(environment: [:]) == nil)
            #expect(QuickActions.qaLaunchItem(environment: ["QA_QUICK_ACTION": "nope"]) == nil)
        #endif
    }

    // MARK: Links

    @Test func linksMapToTheSameDestinations() {
        #expect(AppDestination(url: URL(string: "dinneros://tonight")!) == .tonight)
        #expect(AppDestination(url: URL(string: "dinneros://add-recipe")!) == .addRecipe)
        #expect(AppDestination(url: URL(string: "dinneros://search")!) == .searchMeals)
        // The widgets' links come through the same router.
        #expect(
            AppDestination(url: DinnerWidgetLink.recipe(id: "r1", name: "Tacos").url)
                == .recipe(id: "r1", name: "Tacos"))
        #expect(AppDestination(url: DinnerWidgetLink.autopilot.url) == .autopilot)
        #expect(AppDestination(url: DinnerWidgetLink.shop.url) == .shop)
        #expect(AppDestination(url: DinnerWidgetLink.menu.url) == .menu)
        // Invitations aren't places; another scheme isn't ours.
        #expect(AppDestination(url: URL(string: "dinneros://invite?token=x")!) == nil)
        #expect(AppDestination(url: URL(string: "dinneros://referral/ABC")!) == nil)
        #expect(AppDestination(url: URL(string: "https://example.com/tonight")!) == nil)
        #expect(AppDestination(url: URL(string: "dinneros://qa-quick-action?type=tonight")!) == nil)
    }

    // MARK: The router

    @Test func aDestinationWaitsUntilTaken() {
        // Signed out, or still setting up: nothing takes it, so it waits for the tab shell.
        let router = AppIntentRouter()
        #expect(router.open(.searchMeals))
        #expect(router.pendingDestination == .searchMeals)
        #expect(router.pendingDestination == .searchMeals)
        // Signed in: the tab shell takes it once.
        #expect(router.take() == .searchMeals)
        #expect(router.pendingDestination == nil)
        #expect(router.take() == nil)
    }

    @Test func repeatsDoNotStack() {
        var clock = Date(timeIntervalSince1970: 1_000)
        let router = AppIntentRouter(now: { clock })
        #expect(router.open(.addRecipe))
        // Tapped again before the app took it.
        #expect(!router.open(.addRecipe))
        #expect(router.take() == .addRecipe)
        // Handed over again a moment later (a launch can do this): ignored.
        clock += 0.4
        #expect(!router.open(.addRecipe))
        #expect(router.pendingDestination == nil)
        // Pressed again later: opens again (the tab shell replaces, never stacks).
        clock += 2
        #expect(router.open(.addRecipe))
        #expect(router.take() == .addRecipe)
    }

    @Test func theLatestDifferentDestinationWins() {
        let router = AppIntentRouter()
        router.open(.tonight)
        #expect(router.open(.searchMeals))
        #expect(router.take() == .searchMeals)
        // A different place right after one opened isn't a repeat.
        #expect(router.open(.tonight))
        #expect(router.take() == .tonight)
    }

    @Test func unsavedChangesKeepTheSheetAndDropTheDestination() {
        let router = AppIntentRouter()
        let form = UUID()
        router.setHold(form, true)
        router.open(.addRecipe)
        #expect(router.take() == nil)
        // Dropped, not saved for later: saving the form doesn't jump somewhere afterwards.
        router.setHold(form, false)
        #expect(router.take() == nil)
        #expect(router.open(.addRecipe))
        #expect(router.take() == .addRecipe)
    }

    @Test func dismissingSheetsCountsEachTime() {
        let router = AppIntentRouter()
        router.dismissSheets()
        router.dismissSheets()
        #expect(router.sheetDismissal == 2)
    }

    // MARK: The tab shell

    @Test func eachDestinationOpensFromTheTopOfItsTab() {
        let tabs = TabRouter()
        tabs.selection = .pantry
        tabs.menuPath = NavigationPath([DiscoverRoute(), DiscoverRoute()])
        tabs.showsNotifications = true

        tabs.open(.tonight)
        #expect(tabs.selection == .menu)
        #expect(tabs.menuRequest == .tonight)
        #expect(!tabs.showsNotifications)
        // The Menu sets the stack once it knows tonight's meal (one replace, no back and forth).
        #expect(tabs.menuPath.count == 2)

        tabs.menuRequest = nil
        tabs.open(.searchMeals)
        #expect(tabs.menuRequest == .searchMeals)
        #expect(tabs.menuPath.isEmpty)

        tabs.menuRequest = nil
        tabs.menuPath = NavigationPath([DiscoverRoute()])
        tabs.open(.addRecipe)
        #expect(tabs.addRecipeRequested)
        #expect(tabs.menuPath.isEmpty)
        #expect(tabs.menuRequest == nil)

        tabs.open(.recipe(id: "r1", name: "Tacos"))
        #expect(tabs.menuPath.count == 1)
        // Twice: still one screen deep.
        tabs.open(.recipe(id: "r1", name: "Tacos"))
        #expect(tabs.menuPath.count == 1)

        tabs.open(.shop)
        #expect(tabs.selection == .shop)
    }

    // MARK: Tonight

    private func plan(_ entries: [String]) throws -> Plan {
        try JSONCoding.makeDecoder().decode(Plan.self, from: Data(PlanFixtures.plan(entries: entries).utf8))
    }

    @Test func tonightOpensTheFirstMainDishPlannedToday() throws {
        let week = try plan([
            PlanFixtures.entry(id: "e1", recipeID: "bread", name: "Garlic Bread", day: "tue", isAddon: true),
            PlanFixtures.entry(id: "e2", recipeID: "pasta", name: "Pasta", day: "tue"),
            PlanFixtures.entry(id: "e3", recipeID: "soup", name: "Soup", day: "tue"),
            PlanFixtures.entry(id: "e4", recipeID: "tacos", name: "Tacos", day: "wed"),
        ])
        #expect(TonightMeal.entry(in: week, today: .tue)?.recipe.id == "pasta")
        #expect(TonightMeal.entry(in: week, today: .wed)?.recipe.id == "tacos")
    }

    @Test func tonightWithAnAddOnAloneOpensIt() throws {
        let week = try plan([PlanFixtures.entry(id: "e1", recipeID: "bread", day: "fri", isAddon: true)])
        #expect(TonightMeal.entry(in: week, today: .fri)?.recipe.id == "bread")
    }

    @Test func tonightWithNothingPlannedFallsBackToTheMenu() throws {
        let week = try plan([
            PlanFixtures.entry(id: "e1", recipeID: "tacos", day: "wed"),
            // Planned for the week but no day: not tonight.
            PlanFixtures.entry(id: "e2", recipeID: "soup", day: nil, date: nil),
        ])
        #expect(TonightMeal.entry(in: week, today: .mon) == nil)
        // An empty week, no plan loaded (offline with nothing saved), or another week shown.
        #expect(TonightMeal.entry(in: try plan([]), today: .mon) == nil)
        #expect(TonightMeal.entry(in: nil, today: .mon) == nil)
        #expect(TonightMeal.entry(in: week, today: nil) == nil)
    }
}
