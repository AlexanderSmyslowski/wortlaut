import SwiftUI

@main
struct WortlautIOSApp: App {
    @State private var appState = IOSAppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TabView {
                IOSTranscribeView(appState: appState)
                    .tabItem {
                        Label("Transkribieren", systemImage: "waveform")
                    }

                IOSVocabularyView(appState: appState)
                    .tabItem {
                        Label("Wörterbuch", systemImage: "text.book.closed")
                    }

                IOSSettingsView(appState: appState)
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
                    appState.processSharedInbox()
                case .background:
                    appState.handleAppMovedToBackground()
                default:
                    break
                }
            }
        }
    }
}
