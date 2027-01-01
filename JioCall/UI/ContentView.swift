import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var sip: SipManager
    @State private var selectedTab: Int = 1

    var body: some View {
        TabView(selection: $selectedTab) {
            RecentsView()
                .tabItem {
                    Label("Recents", systemImage: "clock.fill")
                }
                .tag(0)

            DialerView()
                .tabItem {
                    Label("Keypad", systemImage: "circle.grid.3x3.fill")
                }
                .tag(1)

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
                .tag(2)
        }
        .sheet(isPresented: $sip.showConnectSheet) {
            ConnectView()
                .environmentObject(sip)
        }
        .fullScreenCover(item: Binding(
            get: { sip.activeCall },
            set: { _ in }
        )) { call in
            CallView(call: call)
                .environmentObject(sip)
        }
        .alert("JioCall", isPresented: Binding(
            get: { sip.errorMessage != nil },
            set: { if !$0 { sip.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { sip.errorMessage = nil }
        } message: {
            Text(sip.errorMessage ?? "")
        }
    }
}
