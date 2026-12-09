import UIKit

/// Which ways a phone may turn. The app is upright on a phone everywhere but the recipe card,
/// which turns on its side for more columns of steps (build 142). An iPad turns every way, as
/// its Info.plist says, and nothing here changes that.
@MainActor
enum PhoneOrientation {
    /// The ways the app may turn on a phone right now: upright, unless the recipe card shows.
    private(set) static var mask: UIInterfaceOrientationMask = .portrait

    /// The ways the app may turn, for `AppDelegate`: an iPad's are its own.
    static func supported(isPad: Bool) -> UIInterfaceOrientationMask {
        isPad ? .all : mask
    }

    /// The mask for a phone that shows the recipe card or not.
    nonisolated static func mask(allowsLandscape: Bool) -> UIInterfaceOrientationMask {
        allowsLandscape ? .allButUpsideDown : .portrait
    }

    /// Lets a phone turn on its side while the recipe card shows, and turns it upright again as
    /// soon as it doesn't. Does nothing on an iPad.
    static func allowLandscape(_ allows: Bool) {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let new = mask(allowsLandscape: allows)
        guard new != mask else { return }
        mask = new
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            // Upright again at once, even with the phone still held on its side. On the card, a
            // phone already held on its side turns now, not at its next move; one held upright
            // stays upright.
            if let turn = turn(allows: allows, device: UIDevice.current.orientation) {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: turn)) { error in
                    print("PhoneOrientation: couldn't turn: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Where to turn the screen now: upright when leaving the card; on the card, the way the
    /// phone is held if that's on its side (the screen's left is the phone's right), else nowhere.
    nonisolated static func turn(allows: Bool, device: UIDeviceOrientation) -> UIInterfaceOrientationMask? {
        guard allows else { return .portrait }
        switch device {
        case .landscapeLeft: return .landscapeRight
        case .landscapeRight: return .landscapeLeft
        default: return nil
        }
    }
}
