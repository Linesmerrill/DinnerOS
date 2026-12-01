import SwiftUI
import UIKit

/// Home Screen quick actions: a press and hold on the app icon (`UIApplicationShortcutItems` in
/// `Info.plist`). The system hands one over in the scene's connection options at a cold launch,
/// and to `windowScene(_:performActionFor:)` when the app was in the background. Both come here,
/// and from here to the one router every outside destination goes through.
enum QuickActions {
    /// Sends a quick action's destination to the router. `false` for a type this build doesn't
    /// know.
    @discardableResult
    static func handle(_ item: UIApplicationShortcutItem, router: AppIntentRouter = AppDependencies.shared.intentRouter)
        -> Bool
    {
        guard let action = QuickAction(type: item.type) else { return false }
        router.open(action.destination)
        return true
    }

    #if DEBUG
        /// QA only: the quick action a UI test launches with (`QA_QUICK_ACTION=tonight`), handed
        /// over as if it were in the scene's connection options. XCUITest can't press and hold
        /// the app icon reliably.
        static func qaLaunchItem(environment: [String: String] = ProcessInfo.processInfo.environment)
            -> UIApplicationShortcutItem?
        {
            guard let name = environment["QA_QUICK_ACTION"], let action = QuickAction(shortName: name) else {
                return nil
            }
            return UIApplicationShortcutItem(type: action.rawValue, localizedTitle: name)
        }

        /// QA only: `dinneros://qa-quick-action?type=tonight` brings the app back from the
        /// background with a quick action, through the same handler the system's uses.
        static func handleQALink(_ url: URL) -> Bool {
            guard url.scheme == "dinneros", url.host == "qa-quick-action" else { return false }
            let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "type" }?.value
            guard let name, let action = QuickAction(shortName: name) else { return true }
            handle(UIApplicationShortcutItem(type: action.rawValue, localizedTitle: name))
            return true
        }
    #endif
}

/// The window scene's delegate, for what SwiftUI has no modifier for: quick actions. SwiftUI
/// still owns the window and forwards only what this class implements, so links
/// (`onOpenURL`, `onContinueUserActivity`) still reach the views.
final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
    ) {
        var item = connectionOptions.shortcutItem
        #if DEBUG
            item = item ?? QuickActions.qaLaunchItem()
        #endif
        if let item {
            QuickActions.handle(item)
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(QuickActions.handle(shortcutItem))
    }
}

/// Keeps a sheet with unsaved changes open when a quick action or link arrives, the way its
/// swipe to close is blocked while it has them. The destination is dropped, not saved for later.
private struct DestinationHold: ViewModifier {
    let isHolding: Bool
    @Environment(AppIntentRouter.self) private var router: AppIntentRouter?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: isHolding, initial: true) { _, holding in
                router?.setHold(id, holding)
            }
            .onDisappear { router?.setHold(id, false) }
    }
}

extension View {
    /// While `isHolding`, a quick action or link leaves this sheet open and goes nowhere.
    func holdsDestinations(_ isHolding: Bool) -> some View {
        modifier(DestinationHold(isHolding: isHolding))
    }
}
