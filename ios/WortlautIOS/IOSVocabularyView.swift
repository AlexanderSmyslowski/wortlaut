import SwiftUI
import UniformTypeIdentifiers
import WortlautCore

struct IOSVocabularyView: View {
    @Bindable var appState: IOSAppState
    @State private var canonicalInput = ""
    @State private var aliasesInput = ""
    @State private var showJSONImporter = false

    var body: some View {
        NavigationStack {
            Form {
                locationSection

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
                rulesListSection
            }
            .navigationTitle("Wörterbuch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showJSONImporter = true
                    } label: {
                        Label("JSON importieren", systemImage: "square.and.arrow.down")
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(appState.vocabularyLoadError != nil)
                }
            }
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
                    appState.vocabularyErrorMessage = error.localizedDescription
                }
            }
        }
    }

    private var locationSection: some View {
        Section {
            if appState.isICloudDriveAvailable {
                Picker("Speicherort", selection: Binding(
                    get: { appState.vocabularyLocation },
                    set: { appState.switchVocabularyLocation(to: $0) }
                )) {
                    ForEach(VocabularyLocation.allCases) { loc in
                        Text(loc.label).tag(loc)
                    }
                }
                .frame(minHeight: 44)
            } else {
                LabeledContent("Speicherort", value: VocabularyLocation.local.label)
                    .frame(minHeight: 44)
                Text("Das Wörterbuch wird lokal auf diesem iPhone gespeichert. Über den Import oben rechts können Sie eine vocabulary.json direkt aus iCloud Drive oder Dateien übernehmen.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let json = appState.exportedVocabularyJSONString(), !appState.vocabulary.rules.isEmpty {
                ShareLink(item: json, subject: Text("Wortlaut Wörterbuch")) {
                    Label("Wörterbuch als JSON teilen", systemImage: "square.and.arrow.up")
                        .frame(minHeight: 44)
                }
            }
        } header: {
            Text("Speicherort")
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

    private var rulesListSection: some View {
        Section {
            if appState.vocabulary.rules.isEmpty {
                Text("Noch keine eigenen Begriffe hinterlegt.")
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
