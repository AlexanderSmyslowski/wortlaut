import SwiftUI
import UIKit
import WortlautCore

struct IOSSettingsView: View {
    @Bindable var appState: IOSAppState

    var body: some View {
        NavigationStack {
            List {
                Section("Offline-Erkennung") {
                    LabeledContent("Aktive Engine", value: "Apple On-Device")
                    LabeledContent("Netzwerkzugriff", value: "Deaktiviert (lokal)")
                    LabeledContent(
                        "Offline-Deutsch",
                        value: AppleSpeechEngine.supportsOnDevice(for: .german) ? "Verfügbar" : "Nicht geladen"
                    )
                    LabeledContent("TinyASR (Stufe 2b)", value: "Skript vorbereitet")
                }

                Section {
                    LabeledContent("Mikrofon", value: appState.microphonePermissionLabel)
                    LabeledContent("Spracherkennung", value: appState.speechPermissionLabel)
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("iOS-Einstellungen öffnen", systemImage: "gear")
                            .frame(minHeight: 44)
                    }
                } header: {
                    Text("Berechtigungen")
                } footer: {
                    Text("Wortlaut nutzt ausschließlich lokale Spracherkennung auf diesem iPhone. Fehlt eine Sprache, laden Sie diese bitte unter Einstellungen → Allgemein → Tastatur → Diktierfunktion.")
                }

                Section {
                    Text("Aktivieren Sie die Wortlaut-Tastatur unter Einstellungen → Allgemein → Tastatur → Tastaturen → Tastatur hinzufügen → Wortlaut. Mit „Vollem Zugriff“ können Sie Diktate aus dieser App per Tipp auf „Für Tastatur“ direkt in T3 Code, WhatsApp oder E-Mail einfügen – vollständig offline.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Wortlaut-Tastatur")
                }

                Section {
                    Text("Tippen Sie in WhatsApp oder Apple Sprachmemos auf „Teilen“ und wählen Sie „Wortlaut“. Die Aufnahme wird offline übernommen und beim Öffnen direkt transkribiert.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Button {
                        appState.processSharedInbox(reportEmpty: true)
                    } label: {
                        Label("Geteilte Aufnahmen prüfen", systemImage: "tray.and.arrow.down")
                            .frame(minHeight: 44)
                    }
                } header: {
                    Text("Teilen aus anderen Apps")
                }
            }
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
