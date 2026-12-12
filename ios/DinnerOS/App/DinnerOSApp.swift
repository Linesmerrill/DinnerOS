import SwiftUI

@main
struct DinnerOSApp: App {
    /// Owns `AppDependencies`, so the push device token and tapped pushes reach them.
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var activation = PlanRefresh.Tracker()

    private var dependencies: AppDependencies { appDelegate.dependencies }

    init() {
        // The UI tests pick the cooking screen's view as the app starts (`QA_COOK_VIEW`).
        if let pick = CookStepsView.launchOverride(environment: ProcessInfo.processInfo.environment) {
            if pick.isEmpty {
                UserDefaults.standard.removeObject(forKey: CookStepsView.storageKey)
            } else {
                UserDefaults.standard.set(pick, forKey: CookStepsView.storageKey)
            }
        }
        // And the Appearance they start in (`QA_APPEARANCE`): Match device unless a test asks.
        if let appearance = AppAppearance.launchOverride(environment: ProcessInfo.processInfo.environment) {
            UserDefaults.standard.set(appearance.rawValue, forKey: AppAppearance.storageKey)
        }
        // And the timer tray back in its first corner, unless a test keeps it (`QA_TIMER_TRAY`).
        if TimerTrayCorner.launchResets(environment: ProcessInfo.processInfo.environment) {
            UserDefaults.standard.removeObject(forKey: TimerTrayCorner.storageKey)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // Light, dark or the device's, for every screen and sheet (Household > Appearance).
                .appAppearance()
                // Every copy in the app shows the same Copied HUD, above sheets too.
                .copiedHUD()
                // Where fades and pinned bars cover the content, for the UI tests (`QACovers`).
                .qaCoversElement()
                .environment(\.appConfiguration, dependencies.configuration)
                .environment(\.googleSignIn, dependencies.googleSignIn)
                .environment(dependencies.session)
                .environment(dependencies.biometricLock)
                .biometricSignIn(dependencies.biometricLock, configuration: dependencies.configuration)
                .environment(dependencies.households)
                .environment(dependencies.recipes)
                .environment(dependencies.importReviews)
                .environment(dependencies.discover)
                .environment(dependencies.nextSteps)
                .environment(dependencies.appSettings)
                .environment(dependencies.plans)
                .environment(dependencies.pantry)
                .environment(dependencies.leftovers)
                .environment(dependencies.thaw)
                .environment(dependencies.specialties)
                .environment(dependencies.grocerySkips)
                .environment(dependencies.sameItems)
                .environment(dependencies.autopilot)
                .environment(dependencies.plus)
                .environment(dependencies.events)
                .environment(dependencies.notifications)
                .environment(dependencies.push)
                .environment(dependencies.shopping)
                .environment(dependencies.usuals)
                .environment(dependencies.menu)
                .environment(dependencies.planner)
                .environment(dependencies.pairings)
                .environment(dependencies.companions)
                .environment(dependencies.mealSwaps)
                .environment(dependencies.deviceContext)
                .environment(dependencies.intentRouter)
                .environment(dependencies.offline)
                .task { await BuildChannelStore.shared.resolve() }
                .task {
                    // Back online: reload what's on screen so saved answers give way to live ones.
                    let dependencies = dependencies
                    dependencies.offline.onReconnect = {
                        Task {
                            await dependencies.plans.reload()
                            await dependencies.menu.reload()
                            await dependencies.pantry.refresh()
                            await dependencies.thaw.load()
                            // A week's store picked offline goes before the Shop tab reloads.
                            await dependencies.shopping.flushTripPicks()
                            // Put-away answers waiting to save go now, not after their wait.
                            dependencies.shopping.retryPrepSavesNow()
                            await dependencies.shopping.reload()
                            // Items added offline go now.
                            await dependencies.usuals.flush()
                            // So do leftover choices.
                            await dependencies.leftovers.flush()
                            // So do recipes hidden or reported in Shared Recipes.
                            await dependencies.discover.flushHides()
                            await dependencies.recipes.refresh()
                            await dependencies.prefetch.run()
                        }
                    }
                    dependencies.offline.start()
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    switch phase {
                    case .active: dependencies.biometricLock.sceneChanged(to: .active)
                    case .inactive: dependencies.biometricLock.sceneChanged(to: .inactive)
                    case .background: dependencies.biometricLock.sceneChanged(to: .background)
                    @unknown default: break
                    }
                    let events = dependencies.events
                    switch phase {
                    case .active:
                        events.appDidBecomeActive()
                        // Another member may have moved meals while this device sat in the
                        // background; the plan and menu reload without needing a pull.
                        if activation.phaseChanged(to: phase) {
                            let plans = dependencies.plans
                            let menu = dependencies.menu
                            Task {
                                async let week: Void = plans.reload()
                                await menu.reload()
                                await week
                            }
                        }
                        let notifications = dependencies.notifications
                        Task { await notifications.refreshUnreadCount() }
                        // Notices permission changed in Settings, and re-registers so a
                        // rotated device token reaches the API.
                        let push = dependencies.push
                        Task { await push.refresh() }
                        // Back from Walmart: "Did you order these?"
                        let shopping = dependencies.shopping
                        Task { await shopping.appDidBecomeActive() }
                        // A new day, or someone else's change: keep the widgets current.
                        dependencies.widgets.planChanged()
                        // Save the week ahead for use offline, once the household has loaded.
                        let prefetch = dependencies.prefetch
                        Task {
                            try? await Task.sleep(for: .seconds(4))
                            await prefetch.run()
                        }
                    case .background:
                        _ = activation.phaseChanged(to: phase)
                        BackgroundActivity.run(named: "Send events") {
                            await events.appDidEnterBackground()
                        }
                    default:
                        break
                    }
                }
                // Never log these URLs: invitation links carry a secret token.
                .onOpenURL { url in
                    #if DEBUG
                        // QA: a quick action from the background (`QuickActions.handleQALink`).
                        if QuickActions.handleQALink(url) { return }
                    #endif
                    // A widget or a place in the app: the meal, tonight, Autopilot, or Shop.
                    if let destination = AppDestination(url: url) {
                        dependencies.intentRouter.open(destination)
                        return
                    }
                    // Custom-scheme links: an invite code (dinneros://referral/CODE) or a
                    // household invitation (dinneros://invite?token=...).
                    if !dependencies.plus.handleOpenURL(url) {
                        dependencies.households.handleOpenURL(url)
                    }
                }
                // Signed out: the widgets stop showing this household's dinners.
                .onChange(of: dependencies.session.state) { _, state in
                    if case .signedOut = state {
                        dependencies.widgets.clear()
                        // The next account never sees this one's saved answers.
                        dependencies.responseCache.clear()
                    }
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    // Universal links: a shared invite code (https://dinneros.app/invite/CODE) or a
                    // household invitation (https://api.tlps.dev/invite#token=...).
                    if let url = activity.webpageURL, !dependencies.plus.handleOpenURL(url) {
                        dependencies.households.handleOpenURL(url)
                    }
                }
                // Last, so every `.dsSheet` above knows whether this is the Duo's cover screen.
                .dsSheetStyleReader()
        }
    }
}
