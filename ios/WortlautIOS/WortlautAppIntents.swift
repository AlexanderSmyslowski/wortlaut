import AppIntents
import Foundation

/// AppIntent für iPhone-Aktionstaste, Kurzbefehle und Siri:
/// öffnet Wortlaut im Vordergrund und startet sofort eine Offline-Aufnahme für die Wortlaut-Tastatur.
struct StartKeyboardDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Diktat für Tastatur starten"
    static let description = IntentDescription(
        "Öffnet Wortlaut und startet eine Offline-Aufnahme, deren Text direkt in der Wortlaut-Tastatur bereitsteht."
    )

    static let openAppWhenRun: Bool = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        IOSAppState.shared.startKeyboardDictationFromIntent()
        return .result()
    }
}

struct WortlautAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartKeyboardDictationIntent(),
            phrases: [
                "Diktat mit \(.applicationName) starten",
                "In \(.applicationName) diktieren",
            ],
            shortTitle: "Diktat starten",
            systemImageName: "mic.fill"
        )
    }
}
