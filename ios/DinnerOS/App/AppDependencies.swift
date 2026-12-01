import SwiftUI
import UIKit

/// Builds the app's long-lived services from configuration. `DinnerOSApp` is the only
/// place concrete implementations are chosen.
final class AppDependencies {
    /// The app's one set of services. The app delegate and App Intents share it, so Siri acts
    /// on the same signed-in session and stores the screens show, even when it launches the
    /// app in the background.
    static let shared = AppDependencies()

    let configuration: AppConfiguration
    /// Whether screens are showing saved answers because the network can't be reached.
    let offline: OfflineStatus
    /// Every `GET`'s last answer, replayed offline.
    let responseCache: ResponseCache
    /// Saves the week ahead for use offline.
    let prefetch: OfflinePrefetch
    let session: AuthSession
    /// Face ID (or Touch ID, Optic ID) sign-in: the offer, the toggle, and the lock.
    let biometricLock: BiometricLock
    let households: HouseholdStore
    let recipes: RecipeLibrary
    /// Import bookkeeping: what the importer couldn't map. Read only by the Household tab.
    let importReviews: ImportReviewStore
    /// The global recipe catalog: Shared Recipes and catalog search.
    let discover: DiscoverStore
    /// What the household should do next, as red dots on the Household tab and its rows.
    let nextSteps: NextStepsStore
    /// Settings the server holds, such as Join the Beta's link.
    let appSettings: AppSettingsStore
    let plans: PlanStore
    let widgets: WidgetSync
    let pantry: PantryStore
    /// Whether the household keeps what's left of each ingredient (build 124).
    let leftovers: LeftoversStore
    let thaw: ThawStore
    let specialties: SpecialtyStore
    /// Ingredients the household leaves off its grocery list on purpose.
    let grocerySkips: GrocerySkipStore
    let sameItems: SameItemStore
    let autopilot: AutopilotStore
    /// DinnerOS Plus: whether the household has it, the purchase screen, and invite codes.
    let plus: PlusStore
    let events: EventReporter
    let notifications: NotificationStore
    /// Push permission, this device's token, and tapped pushes.
    let push: PushNotificationStore
    let shopping: ShoppingStore
    /// Add Item and "Your usuals" (decision 651).
    let usuals: UsualsStore
    let menu: MenuStore
    let planner: MealPlanner
    let pairings: PairingsStore
    /// What goes with dinner: chips with tacos, bread with soup (decisions 715-719).
    let companions: CompanionsStore
    /// "Try Something Similar": re-picking one planned meal.
    let mealSwaps: MealSwapStore
    /// Calendar and weather context for Autopilot, derived on this device.
    let deviceContext: AutopilotDeviceContext
    /// Destinations App Intents open.
    let intentRouter = AppIntentRouter()
    /// `nil` when the build has no Google client ID; the Google button is then hidden.
    let googleSignIn: GoogleSignInService?

    init(configuration: AppConfiguration = .main) {
        self.configuration = configuration
        // `AsyncImage` loads through `URLSession.shared`. The default cache is tiny, so recipe photos
        // scrolled back into view would download again; card-sized URLs keep entries small.
        URLCache.shared = URLCache(memoryCapacity: 48 * 1024 * 1024, diskCapacity: 256 * 1024 * 1024)
        let transport = URLSessionTransport()
        #if DEBUG
            // UI tests can slow the put-away checklist's saves (QA_PREP_SAVE_DELAY_SECONDS).
            let apiTransport = QASlowTransport.wrapping(transport, environment: ProcessInfo.processInfo.environment)
        #else
            let apiTransport: any HTTPTransport = transport
        #endif
        let offline = OfflineStatus()
        self.offline = offline
        let responseCache = OfflineStatus.cache(reportingTo: offline)
        self.responseCache = responseCache
        Task.detached(priority: .background) { responseCache.prune() }
        let client = configuration.apiBaseURL.map {
            APIClient(baseURL: $0, transport: apiTransport, cache: responseCache)
        }
        let authenticator: any BiometricAuthenticating
        var requiresBiometrics = true
        #if DEBUG
            // UI tests can stand in for Face ID with DINNEROS_FAKE_BIOMETRICS.
            if let fake = FakeBiometricAuthenticator.fromEnvironment(ProcessInfo.processInfo.environment) {
                authenticator = fake
                requiresBiometrics = false
            } else {
                authenticator = LocalBiometricAuthenticator()
            }
            // UI tests can start from a Keychain as builds before 124 left it, with a signed-in
            // session only behind Face ID, to reach the one-time lock screen.
            if ProcessInfo.processInfo.environment["DINNEROS_QA_OLD_FACE_ID_KEYCHAIN"] == "1",
                BiometricSetting().isOn, !BiometricSetting().isSignedOut
            {
                try? KeychainTokenStore().clear()
            }
        #else
            authenticator = LocalBiometricAuthenticator()
        #endif
        session = AuthSession(
            api: client.map { AuthAPI(client: $0) }, store: KeychainTokenStore(),
            protectedStore: KeychainProtectedSessionStore(requiresBiometrics: requiresBiometrics),
            biometricSetting: BiometricSetting())
        biometricLock = BiometricLock(session: session, authenticator: authenticator)
        biometricLock.isAppActive = { UIApplication.shared.applicationState == .active }
        households = HouseholdStore(
            session: session,
            api: client.map { HouseholdsAPI(client: $0) },
            selection: UserDefaultsHouseholdSelection(),
            inviteURLScheme: configuration.urlScheme,
            inviteLinkHost: configuration.appLinkDomain)
        recipes = RecipeLibrary(session: session, api: client.map { RecipesAPI(client: $0) })
        importReviews = ImportReviewStore(session: session, api: client.map { RecipesAPI(client: $0) })
        discover = DiscoverStore(session: session, api: client.map { CatalogAPI(client: $0) })
        nextSteps = NextStepsStore(session: session, api: client.map { NextStepsAPI(client: $0) })
        appSettings = AppSettingsStore(session: session, api: client.map { AppSettingsAPI(client: $0) })
        // A recipe added from the catalog is the household's from then on, so
        // the library refreshes rather than guessing at the new row.
        discover.recipeWasAdded = { [recipes] _ in
            await recipes.recipeWasAdded()
        }
        // Grocery lists and the Shop tab share check-offs: confirming an order checks lines off.
        let groceryChecks = UserDefaultsGroceryChecks()
        let plans = PlanStore(session: session, api: client.map { PlansAPI(client: $0) }, checks: groceryChecks)
        self.plans = plans
        let menu = MenuStore(session: session, api: client.map { MenuAPI(client: $0) })
        self.menu = menu
        planner = MealPlanner(plans: plans, library: recipes, households: households)
        let pantry = PantryStore(
            session: session,
            api: client.map { PantryAPI(client: $0) },
            ingredientsAPI: client.map { IngredientsAPI(client: $0) })
        self.pantry = pantry
        leftovers = LeftoversStore(session: session, api: client.map { PantryAPI(client: $0) })
        let thaw = ThawStore(session: session, api: client.map { PantryAPI(client: $0) })
        self.thaw = thaw
        prefetch = OfflinePrefetch(plans: plans, library: recipes, pantry: pantry, thaw: thaw, offline: offline)
        let notifications = NotificationStore(
            session: session, api: client.map { NotificationsAPI(client: $0) })
        self.notifications = notifications
        let push = PushNotificationStore(session: session, api: client.map { DeviceTokensAPI(client: $0) })
        self.push = push
        // Sign-out deletes this device's token while requests are still authorized.
        session.willSignOut = { [push] in
            await push.unregisterForSignOut()
        }
        push.onNotificationReceived = { [notifications] in
            await notifications.refreshUnreadCount()
        }
        // Pantry reads and changes can create notifications, so the badge follows them.
        pantry.onChange = { [notifications] in
            Task { await notifications.refreshUnreadCount() }
        }
        grocerySkips = GrocerySkipStore(session: session, api: client.map { GrocerySkipsAPI(client: $0) })
        sameItems = SameItemStore(session: session, api: client.map { SameItemsAPI(client: $0) })
        specialties = SpecialtyStore(session: session, api: client.map { SpecialtiesAPI(client: $0) })
        // A recorded batch restocks its pantry item.
        specialties.onBatchRecorded = { [pantry] item, householdID in
            pantry.applyChangedItem(item, householdID: householdID)
        }
        autopilot = AutopilotStore(
            session: session, api: client.map { AutopilotAPI(client: $0) }, prompts: UserDefaultsAutopilotPrompts())
        let plus = PlusStore(
            session: session, api: client.map { PlusAPI(client: $0) },
            purchaser: PlusPurchasers.make(apiKey: configuration.revenueCatAPIKey))
        self.plus = plus
        // Suggestions are for today on, in the household's time zone.
        autopilot.timeZone = { [households] in households.current?.household.planningTimeZone ?? .autoupdatingCurrent }
        // Planning a week is part of Plus: a tapped Plan the Week opens the purchase screen.
        autopilot.plusRequired = { [plus] in plus.showsPurchase = true }
        let location = CoreLocationSource()
        let deviceContext = AutopilotDeviceContext(
            calendar: EventKitCalendarSource(), location: location, weather: WeatherKitSource(),
            settings: UserDefaultsDeviceContextSettings())
        // Location permission arrives from CoreLocation a moment after launch, not on demand.
        location.onAuthorizationChange = { [weak deviceContext] in deviceContext?.refreshAuthorization() }
        self.deviceContext = deviceContext
        // Generate and Plan Again send the week's calendar and weather bands, in the household's
        // time zone, from whatever the member allowed. It never prompts.
        autopilot.deviceSignals = { [households, deviceContext] week in
            let timeZone = households.current?.household.planningTimeZone ?? .autoupdatingCurrent
            return await deviceContext.signals(for: week, timeZone: timeZone, weekStartsOn: households.weekStartsOn)
        }
        // Accepting a proposal returns the plan, so the Menu shows it without reloading the plan. The
        // menu reloads too: its proposal card and Autopilot badges changed.
        autopilot.planDidChange = { [plans, menu] plan in
            plans.present(plan)
            if let week = ISOWeek(plan.week) {
                Task { await menu.reloadWeek(week) }
            }
        }
        // Add-on pairings change the plan (an add-on entry) and the week's grocery list, so
        // every result goes back through `PlanStore`, and a new rule refreshes the profile.
        let pairings = PairingsStore(
            session: session, api: client.map { AutopilotAPI(client: $0) }, plans: plans, planner: planner)
        self.pairings = pairings
        pairings.planDidChange = { [plans, menu] plan in
            plans.present(plan)
            if let week = ISOWeek(plan.week) {
                Task { await menu.reloadWeek(week) }
            }
        }
        pairings.profileDidChange = { [autopilot] profile in
            autopilot.present(profile)
        }
        // A saved or deleted companion changes what the week suggests.
        let companions = CompanionsStore(session: session, api: client.map { CompanionsAPI(client: $0) })
        self.companions = companions
        companions.onChange = { [pairings] in
            Task { await pairings.reload() }
        }
        // Swapping a planned meal for a similar one returns the whole plan, so the week and
        // its grocery list follow without a reload, and the Menu's cards and badges refresh.
        let mealSwaps = MealSwapStore(
            session: session, api: client.map { AutopilotAPI(client: $0) }, households: households)
        self.mealSwaps = mealSwaps
        mealSwaps.planDidChange = { [plans, menu] plan in
            plans.present(plan)
            if let week = ISOWeek(plan.week) {
                Task { await menu.reloadWeek(week) }
            }
        }
        let shopping = ShoppingStore(
            session: session, api: client.map { ShoppingAPI(client: $0) }, checks: groceryChecks,
            // Cart links open the Walmart app when it's installed (a universal link), otherwise Safari.
            openURL: { url in await UIApplication.shared.open(url) },
            // Saved products are checked on Walmart from this phone before each hand-off; the
            // server never fetches Walmart.
            productCheck: WalmartProductCheck())
        self.shopping = shopping
        usuals = UsualsStore(session: session, api: client.map { ShoppingAPI(client: $0) })
        // Add to List on the recipe page and Menu cards writes the week's added items.
        planner.usuals = usuals
        // Every plan the server returns patches the Menu screen's cards and week counts, and
        // re-matches the Shop tab when it changes what the week's grocery list asks for.
        let widgets = WidgetSync(plans: plans, library: recipes)
        self.widgets = widgets
        plans.planDidChange = { [menu, shopping, widgets] plan in
            menu.applyPlan(plan)
            Task { await shopping.planDidChange(plan) }
            widgets.planChanged()
        }
        // A confirmed order records pantry purchases.
        shopping.onPantryChanged = { [pantry, notifications] in
            await pantry.refresh()
            await notifications.refreshUnreadCount()
        }
        events = EventReporter(
            session: session, api: client.map { EventsAPI(client: $0) },
            storage: FileEventQueueStorage.applicationSupport())
        googleSignIn = GoogleOAuthConfiguration(clientID: configuration.googleIOSClientID).map {
            GoogleSignInService(configuration: $0, transport: transport)
        }
    }
}

extension EnvironmentValues {
    @Entry var googleSignIn: GoogleSignInService? = nil
}
