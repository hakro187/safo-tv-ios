import SwiftUI

// No AppDelegate orientation override: Info.plist
// UISupportedInterfaceOrientations alone governs rotation. A custom
// supportedInterfaceOrientationsFor + rotation-lock state was one of
// several interferences removed in the v6 rotation audit.

@main
struct SAFOTVApp: App {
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
