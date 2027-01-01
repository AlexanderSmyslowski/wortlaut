import SwiftUI

@main
struct WortlautIOSApp: App {
    @State private var appState = IOSAppState.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TabView(selection: $appState.selectedTab) {
                IOSTranscribeView(appState: appState)
                    .tag(0)
                    .tabItem {
                        Label("Transkribieren", systemImage: "waveform")
                    }

                IOSVocabularyView(appState: appState)
                    .tag(1)
                    .tabItem {
                        Label("Wörterbuch", systemImage: "text.book.closed")
                    }

                IOSSettingsView(appState: appState)
                    .tag(2)
                    .tabItem {
                        Label("Einstellungen", systemImage: "gearshape")
                    }
            }
            .onOpenURL { url in
                appState.handleIncomingURL(url)
            }
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .active:
                    appState.handleAppBecameActive()
                case .inactive:
                    appState.flushPendingHistorySave()
                case .background:
                    appState.handleAppMovedToBackground()
                default:
                    break
                }
            }
        }
    }
}
