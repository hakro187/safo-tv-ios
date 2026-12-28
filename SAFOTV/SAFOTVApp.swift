import SwiftUI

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
