import UIKit
import UserNotifications

/// Receives what only an app delegate can: the APNs device token, and the push a member
/// tapped (including the one that launched the app). It owns `AppDependencies` so both are
/// wired before `didFinishLaunching` returns — a tap that launches the app is delivered
/// right after it.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    var dependencies: AppDependencies { .shared }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        NumberPadDoneBar.install()
        return true
    }

    /// The app's window gets `QuickActionSceneDelegate`, which receives Home Screen quick actions.
    /// Other scene roles keep what the system chose.
    func application(
        _ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        if connectingSceneSession.role == .windowApplication {
            configuration.delegateClass = QuickActionSceneDelegate.self
        }
        return configuration
    }

    /// Upright on a phone except on the recipe card (`PhoneOrientation`); every way on an iPad.
    func application(
        _ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        PhoneOrientation.supported(isPad: UIDevice.current.userInterfaceIdiom == .pad)
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let push = dependencies.push
        Task { await push.didRegister(deviceToken: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        dependencies.push.didFailToRegister(error)
    }

    // The completion-handler forms, not the async ones: UIKit's generated wrapper for the
    // async form calls the completion off the main thread, which crashes (a SIGABRT in
    // _performBlockAfterCATransactionCommitSynchronizes, TestFlight build 27).

    /// A push while the app is open still shows as a banner, and the bell's count follows.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        Task { @MainActor in
            await dependencies.push.notificationReceived()
            completionHandler([.banner, .list, .sound])
        }
    }

    /// Tapping a push opens what its row on the bell opens.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let isDefaultAction = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        let route = PushRoute(userInfo: response.notification.request.content.userInfo)
        Task { @MainActor in
            if isDefaultAction, let route {
                dependencies.push.open(route)
            }
            completionHandler()
        }
    }
}
