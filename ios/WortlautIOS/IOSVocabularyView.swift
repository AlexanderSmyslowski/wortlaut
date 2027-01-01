import SwiftUI
import WortlautCore

struct IOSVocabularyView: View {
    @Bindable var appState: IOSAppState
    @State private var canonicalInput = ""
    @State private var aliasesInput = ""

    var body: some View {
        NavigationStack {
            Form {
                syncStatusSection

                if let loadError = appState.vocabularyLoadError {
                    Section {
                        Text(loadError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                        Button("Sichern & neu starten") {
                            appState.backupAndResetCorruptVocabulary()
                        }
                        .frame(minHeight: 44)
                    } header: {
                        Text("Ladefehler")
                    }
                }

                if let err = appState.vocabularyErrorMessage {
                    Section {
                        HStack {
                            Text(err)
                                .font(.footnote)
                                .foregroundStyle(.red)
                            Spacer()
                            Button("OK") {
                                appState.vocabularyErrorMessage = nil
                            }
                            .frame(minWidth: 44, minHeight: 44)
                        }
                    }
                }

                if let status = appState.vocabularyStatusMessage {
                    Section {
                        HStack {
                            Text(status)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("OK") {
                                appState.vocabularyStatusMessage = nil
                            }
                            .frame(minWidth: 44, minHeight: 44)
                        }
                    }
                }

                if let undoRule = appState.deletedRuleForUndo {
                    Section {
                        HStack {
                            Text("„\(undoRule.canonical)“ entfernt")
                                .font(.subheadline)
                            Spacer()
                            Button("Rückgängig") {
                                appState.undoLastRuleDeletion()
                            }
                            .frame(minHeight: 44)
                        }
                    }
                }

                addRuleSection
                starterPackSection
                rulesListSection
            }
            .navigationTitle("Wörterbuch")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var syncStatusSection: some View {
        Section {
            Toggle(
                "iCloud-Abgleich",
                isOn: Binding(
                    get: { appState.isICloudSyncEnabled },
                    set: { appState.setICloudSyncEnabled($0) }
                )
            )
            .frame(minHeight: 44)

            LabeledContent("Status", value: appState.iCloudSyncStatusLabel)
                .frame(minHeight: 44)

            if appState.iCloudVocabAccountChangePending {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Das Apple-iCloud-Konto auf diesem Gerät wurde gewechselt. Der Wörterbuch-Abgleich ist pausiert, damit Ihre Begriffe nicht ungefragt übertragen werden.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button("Wörterbuch lokal behalten") {
                            appState.keepVocabularyLocalOnly()
                        }
                        .frame(minHeight: 44)
                        .buttonStyle(.bordered)

                        Button("Wörterbuch abgleichen") {
                            appState.adoptCurrentICloudAccountForVocabulary()
                        }
                        .frame(minHeight: 44)
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.vertical, 4)
            }
        } footer: {
            Text("Standardmäßig bleibt Ihr Wörterbuch 100 % lokal. Erst wenn Sie den Abgleich aktivieren, nutzt Wortlaut Ihren privaten Apple-iCloud-Speicher (Standard-iCloud-Schutz, noch keine Ende-zu-Ende-Verschlüsselung). Den optionalen Verlaufsabgleich steuern Sie separat in den Einstellungen.")
        }
    }

    private var addRuleSection: some View {
        Section {
            TextField("Korrekte Schreibweise (z. B. Wortlaut)", text: $canonicalInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .frame(minHeight: 44)

            TextField("Varianten, kommagetrennt (z. B. Wort laut, Wortlauf)", text: $aliasesInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .frame(minHeight: 44)

            Button {
                if appState.addVocabularyRule(canonical: canonicalInput, aliasesRaw: aliasesInput) {
                    canonicalInput = ""
                    aliasesInput = ""
                }
            } label: {
                Text("Eintrag hinzufügen")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(
                appState.vocabularyLoadError != nil ||
                canonicalInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
        } header: {
            Text("Neuer Begriff")
        }
    }

    private var starterPackSection: some View {
        let pack = VocabularyStarterPack.techAndOffice
        return Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Starterset „\(pack.title)“")
                    .font(.subheadline.weight(.semibold))
                Text(pack.subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            Button {
                appState.installStarterPack(pack)
            } label: {
                Label("Starterset „\(pack.title)“ laden", systemImage: "tray.and.arrow.down")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(appState.vocabularyLoadError != nil)
        } header: {
            Text("Schnellstart (optional)")
        }
    }

    private var rulesListSection: some View {
        Section {
            if appState.vocabulary.rules.isEmpty {
                Text("Noch keine eigenen Begriffe hinterlegt. Nutzen Sie oben das Starterset oder korrigieren Sie ein Wort direkt im Transkript.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44)
            } else {
                ForEach(appState.vocabulary.rules) { rule in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(rule.canonical)
                            .font(.body.weight(.medium))
                        if !rule.aliases.isEmpty {
                            Text(rule.aliases.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            appState.removeVocabularyRule(id: rule.id)
                        } label: {
                            Label("Entfernen", systemImage: "trash")
                        }
                    }
                }
            }
        } header: {
            Text("Einträge (\(appState.vocabulary.rules.count))")
        }
    }
}
