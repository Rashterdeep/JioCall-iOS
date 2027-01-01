import SwiftUI

@main
struct JioCallApp: App {
    @StateObject private var sipManager = SipManager.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(sipManager)
        }
    }
}
