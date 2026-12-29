import SwiftUI
import UIKit

/// Orientation lock used ONLY while the VLC player is on screen (v9).
/// libVLC's vout does not survive a drawable bounds change on device:
/// v7 restarted the media (user rejected), v8 swapped the drawable
/// (picture disappeared, audio continued). So the interface stays
/// portrait during VLC playback and the player surface itself rotates
/// via transform from the physical device orientation — the drawable
/// bounds never change, playback never restarts, picture stays.
/// Browsing and the AVPlayer path rotate normally: the lock is set on
/// VLC player appear and cleared on disappear.
final class OrientationLock {
    static let shared = OrientationLock()
    private(set) var portraitLocked = false

    func setPortraitLocked(_ locked: Bool) {
        guard portraitLocked != locked else { return }
        portraitLocked = locked
        // Ask the system to re-evaluate supported orientations now.
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if #available(iOS 16.0, *) {
                windowScene.requestGeometryUpdate(
                    .iOS(interfaceOrientations: locked ? .portrait : .allButUpsideDown))
            }
            for window in windowScene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?)
        -> UIInterfaceOrientationMask {
        if OrientationLock.shared.portraitLocked {
            return .portrait
        }
        return UIDevice.current.userInterfaceIdiom == .pad
            ? .all : .allButUpsideDown
    }
}

@main
struct SAFOTVApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var api = API.shared
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(api)
                .environment(\.layoutDirection, .rightToLeft)
                .preferredColorScheme(.dark)
        }
    }
}
