import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Player rotation lock writes here; default allows auto-rotate.
    static var orientationLock: UIInterfaceOrientationMask = .allButUpsideDown
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientationLock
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
