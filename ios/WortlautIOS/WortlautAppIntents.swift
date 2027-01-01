import AppIntents
import Foundation

/// AppIntent für iPhone-Aktionstaste, Kontrollzentrum, Kurzbefehle und Siri:
/// öffnet Wortlaut im Vordergrund und startet sofort eine lokale Offline-Aufnahme.
struct StartDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Diktat starten"
    static let description = IntentDescription(
        "Öffnet Wortlaut und startet sofort eine lokale Offline-Aufnahme. Auf Wunsch wird das fertige Transkript direkt in die Zwischenablage kopiert."
    )

    static let openAppWhenRun: Bool = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        IOSAppState.shared.startDictationFromIntent()
        return .result()
    }
}

struct WortlautAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartDictationIntent(),
            phrases: [
                "Diktat mit \(.applicationName) starten",
                "In \(.applicationName) diktieren",
            ],
            shortTitle: "Diktat starten",
            systemImageName: "mic.fill"
        )
    }
}
