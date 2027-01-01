import SwiftUI
import WortlautCore

struct VocabularyView: View {
    @Bindable var state: AppState
    @State private var canonical: String = ""
    @State private var aliasesRaw: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text("Wörterbuch")
                    .font(.title2.weight(.semibold))

                Spacer()

                Picker("Speicherort", selection: Binding(
                    get: { state.vocabularyLocation },
                    set: { state.setVocabularyLocation($0) }
                )) {
                    ForEach(VocabularyLocation.allCases) { loc in
                        Text(loc.label).tag(loc)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 260)
                .disabled(state.isVocabularyICloudSyncEnabled)
            }

            if let err = state.vocabularyErrorMessage {
                Text(err)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            if let status = state.vocabularyStatusMessage {
                Text(status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            if let loadErr = state.vocabularyLoadError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(loadErr)
                        .font(.callout)
                        .foregroundStyle(.red)
                    HStack(spacing: 12) {
                        Button("Erneut laden") {
                            state.reloadVocabulary()
                        }
                        .buttonStyle(.bordered)

                        Button("Sichern und neu anlegen", role: .destructive) {
                            state.resetCorruptVocabulary()
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(alignment: .center, spacing: 12) {
                Toggle("Wörterbuch über iCloud (Mac ↔ iPhone)", isOn: Binding(
                    get: { state.isVocabularyICloudSyncEnabled },
                    set: { state.setVocabularyICloudSyncEnabled($0) }
                ))
                .disabled(!state.hasICloudKVSEntitlement)

                Spacer()

                Text(state.vocabularyICloudStatusLabel)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))

            if state.vocabAccountChangePending {
                HStack(spacing: 12) {
                    Text("Apple-iCloud-Konto gewechselt – Wörterbuch-Abgleich zum Schutz Ihrer Begriffe pausiert.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Wörterbuch lokal behalten") {
                        state.keepVocabularyLocalOnly()
                    }
                    .buttonStyle(.bordered)
                    Button("Wörterbuch abgleichen") {
                        state.adoptCurrentICloudAccountForVocabulary()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Optionales Starterset „\(VocabularyStarterPack.techAndOffice.title)“")
                        .font(.callout.weight(.medium))
                    Text(VocabularyStarterPack.techAndOffice.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Starterset laden") {
                    state.installStarterPack(.techAndOffice)
                }
                .buttonStyle(.bordered)
                .disabled(state.vocabularyLoadError != nil)
            }
            .padding(12)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))

            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Korrekte Schreibweise")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField("z. B. AgenturOS", text: $canonical)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Typische Hörfehler (optional, durch Komma getrennt)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField("z. B. Agenturos, Agentur OS", text: $aliasesRaw)
                        .textFieldStyle(.roundedBorder)
                }

                Button("Begriff hinzufügen") {
                    state.addRule(canonical: canonical, aliasesRaw: aliasesRaw)
                    canonical = ""
                    aliasesRaw = ""
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    state.vocabularyLoadError != nil
                        || canonical.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }

            if let removed = state.lastRemovedRule {
                HStack(spacing: 12) {
                    Text("„\(removed.canonical)“ entfernt.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Rückgängig") {
                        state.undoLastRemove()
                    }
                    .buttonStyle(.bordered)
                }
            }

            Divider()

            if state.vocabulary.rules.isEmpty {
                Text("Noch keine eigenen Begriffe hinterlegt.")
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
            } else {
                List {
                    ForEach(state.vocabulary.rules) { rule in
                        HStack(alignment: .firstTextBaseline) {
                            Text(rule.canonical)
                                .font(.body.weight(.medium))
                            if !rule.aliases.isEmpty {
                                Text(rule.aliases.joined(separator: ", "))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Entfernen", role: .destructive) {
                                state.removeRule(id: rule.id)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("\(rule.canonical) entfernen")
                            .disabled(state.vocabularyLoadError != nil)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.plain)
            }

            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: 920, maxHeight: .infinity, alignment: .topLeading)
    }
}
