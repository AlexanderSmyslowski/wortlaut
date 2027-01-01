import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WortlautCore

private struct VocabularyJSONExport: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { item in
            item.data
        }
        .suggestedFileName("vocabulary.json")
    }
}

struct IOSSettingsView: View {
    @Bindable var appState: IOSAppState
    @State private var showJSONImporter = false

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
                    Toggle(
                        "Nach Diktat automatisch kopieren",
                        isOn: $appState.isAutoCopyAfterDictationEnabled
                    )
                    .frame(minHeight: 44)

                    Toggle(
                        "Nach Textbearbeitung automatisch kopieren",
                        isOn: $appState.isAutoCopyAfterEditEnabled
                    )
                    .frame(minHeight: 44)

                    Text("Legen Sie „Wortlaut – Diktat starten“ auf die iPhone-Aktionstaste, ins Kontrollzentrum oder in Kurzbefehle. Nach dem Beenden liegt Ihr Text direkt zum Einfügen mit Apples Tastatur bereit.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Schnellstart & Zwischenablage")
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

                Section {
                    Toggle(
                        "Wörterbuch über iCloud synchronisieren",
                        isOn: Binding(
                            get: { appState.isICloudSyncEnabled },
                            set: { appState.setICloudSyncEnabled($0) }
                        )
                    )
                    .frame(minHeight: 44)

                    LabeledContent("Wörterbuch-Status", value: appState.iCloudSyncStatusLabel)
                        .frame(minHeight: 44)

                    Toggle(
                        "Verlauf über iCloud synchronisieren",
                        isOn: Binding(
                            get: { appState.isHistoryICloudSyncEnabled },
                            set: { appState.setHistoryICloudSyncEnabled($0) }
                        )
                    )
                    .frame(minHeight: 44)

                    LabeledContent("Verlaufs-Status", value: appState.historyICloudSyncStatusLabel)
                        .frame(minHeight: 44)

                    if appState.iCloudHistoryAccountChangePending {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Das Apple-iCloud-Konto wurde gewechselt. Der Verlaufsabgleich ist pausiert, damit Ihre Transkripte nicht ungefragt übertragen werden.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 10) {
                                Button("Verlauf lokal behalten") {
                                    appState.keepHistoryLocalOnly()
                                }
                                .frame(minHeight: 44)
                                .buttonStyle(.bordered)

                                Button("Verlauf abgleichen") {
                                    appState.adoptCurrentICloudAccountForHistory()
                                }
                                .frame(minHeight: 44)
                                .buttonStyle(.borderedProminent)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if let status = appState.settingsStatusMessage {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let err = appState.settingsErrorMessage {
                        Text(err)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }

                    Button {
                        showJSONImporter = true
                    } label: {
                        Label("Wörterbuch importieren (JSON)", systemImage: "square.and.arrow.down")
                            .frame(minHeight: 44)
                    }
                    .disabled(appState.vocabularyLoadError != nil)

                    if let jsonData = appState.exportedVocabularyJSONData(), !appState.vocabulary.rules.isEmpty {
                        ShareLink(
                            item: VocabularyJSONExport(data: jsonData),
                            preview: SharePreview("vocabulary.json", image: Image(systemName: "doc.text"))
                        ) {
                            Label("Wörterbuch sichern (JSON)", systemImage: "square.and.arrow.up")
                                .frame(minHeight: 44)
                        }
                    }
                } header: {
                    Text("iCloud-Abgleich & Sicherung")
                } footer: {
                    Text("Standardmäßig bleibt alles zu 100 % lokal auf diesem iPhone. Erst bei aktivem Opt-in verschlüsselt Wortlaut die Daten Ende-zu-Ende (AES-256-GCM) mit einem Schlüssel in Ihrem Apple-iCloud-Schlüsselbund – weder CommCats noch Apple können Inhalte lesen. Ist der iCloud-Schlüsselbund auf einem Gerät aus, werden weiter niemals Klartextdaten geschrieben und andere Geräte entschlüsseln erst nach Aktivierung des iCloud-Schlüsselbunds. Audiodateien verlassen Ihr Gerät niemals.")
                }

                Section("Datenschutz & Lizenzen") {
                    if let privacyURL = URL(string: "https://github.com/AlexanderSmyslowski/wortlaut/blob/main/docs/privacy.md") {
                        Link(destination: privacyURL) {
                            Label("Datenschutzerklärung öffnen", systemImage: "hand.raised")
                                .frame(minHeight: 44)
                        }
                    }
                    if let licenseURL = URL(string: "https://github.com/AlexanderSmyslowski/wortlaut/blob/main/LICENSE") {
                        Link(destination: licenseURL) {
                            Label("Lizenz & Modell-Hinweise (MIT / CC-BY-4.0)", systemImage: "doc.text")
                                .frame(minHeight: 44)
                        }
                    }
                    if let ccURL = URL(string: "https://creativecommons.org/licenses/by/4.0/") {
                        Link(destination: ccURL) {
                            Label("CC-BY-4.0 Lizenztext öffnen", systemImage: "link")
                                .frame(minHeight: 44)
                        }
                    }
                    Text("Optionale lokale Sprechertrennung (Beta) nutzt modifizierte Core-ML-Konvertierungen von Fluid Inference auf Basis von pyannote/segmentation-3.0 (MIT, © 2023 CNRS) und WeSpeaker VoxCeleb ResNet34-LM / pyannote (CC-BY-4.0). Alle Modelle laufen vollständig lokal ohne Netzwerk.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .fileImporter(
                isPresented: $showJSONImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let first = urls.first {
                        appState.importVocabularyFile(from: first)
                    }
                case .failure(let error):
                    appState.settingsErrorMessage = error.localizedDescription
                }
            }
        }
    }
}
