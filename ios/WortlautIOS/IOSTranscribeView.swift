import SwiftUI
import UniformTypeIdentifiers
import WortlautCore

struct IOSTranscribeView: View {
    @Bindable var appState: IOSAppState
    @State private var showFileImporter = false
    @State private var showClearHistoryConfirm = false
    @State private var focusedResultID: UUID?
    @FocusState private var isTranscriptFocused: Bool

    private static let importTypes: [UTType] = [
        .audio,
        .mpeg4Movie,
        .movie,
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                controlsBar
                Divider()

                if let error = appState.errorMessage {
                    messageBanner(text: error, isError: true) {
                        appState.errorMessage = nil
                    }
                } else if let status = appState.statusMessage {
                    messageBanner(text: status, isError: false) {
                        appState.statusMessage = nil
                    }
                }

                contentArea
            }
            .navigationTitle("Transkribieren")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showFileImporter = true
                    } label: {
                        Text("Importieren")
                            .frame(minHeight: 44)
                    }
                    .disabled(appState.isRecordingBusy)
                    .accessibilityLabel("Audiodatei importieren")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Fertig") {
                        let editingID = focusedResultID ?? appState.selectedResult?.id
                        focusedResultID = nil
                        isTranscriptFocused = false
                        if let editingID {
                            appState.finishEditingTranscript(for: editingID, allowAutoCopy: true)
                        }
                    }
                    .fontWeight(.semibold)
                }
            }
            .onChange(of: appState.selectedResult?.id) { oldID, newID in
                guard oldID != newID else { return }
                if let editingID = focusedResultID ?? (isTranscriptFocused ? oldID : nil) {
                    focusedResultID = nil
                    isTranscriptFocused = false
                    // Automatischer Wechsel (z. B. Import oder iCloud-Sync) speichert, überschreibt aber nie die Zwischenablage.
                    appState.finishEditingTranscript(for: editingID, allowAutoCopy: false)
                } else {
                    isTranscriptFocused = false
                }
            }
            .onChange(of: isTranscriptFocused) { oldValue, newValue in
                if newValue {
                    focusedResultID = appState.selectedResult?.id
                } else if oldValue, let editingID = focusedResultID {
                    focusedResultID = nil
                    appState.finishEditingTranscript(for: editingID, allowAutoCopy: true)
                }
            }
            .safeAreaInset(edge: .bottom) {
                bottomActionBar
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: Self.importTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    appState.importAudioFiles(urls: urls)
                case .failure(let error):
                    appState.errorMessage = error.localizedDescription
                }
            }
            .confirmationDialog(
                "Gesamten Verlauf löschen?",
                isPresented: $showClearHistoryConfirm,
                titleVisibility: .visible
            ) {
                Button("Verlauf löschen", role: .destructive) {
                    focusedResultID = nil
                    isTranscriptFocused = false
                    appState.clearHistory()
                }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("Alle lokal gespeicherten Transkripte auf diesem iPhone werden entfernt.")
            }
        }
    }

    private var controlsBar: some View {
        HStack(spacing: 12) {
            Picker("Sprache", selection: $appState.selectedLanguage) {
                ForEach(TranscriptionLanguage.pickerCases) { lang in
                    Text(lang.label).tag(lang)
                }
            }
            .pickerStyle(.menu)
            .frame(minHeight: 44)

            Spacer()

            Picker("Format", selection: $appState.selectedFormat) {
                ForEach(OutputFormat.allCases) { fmt in
                    Text(fmt.label).tag(fmt)
                }
            }
            .pickerStyle(.menu)
            .frame(minHeight: 44)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func messageBanner(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(isError ? Color.red : Color.accentColor)
                .padding(.top, 2)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Meldung schließen")
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .background(isError ? Color.red.opacity(0.08) : Color.accentColor.opacity(0.08))
    }

    @ViewBuilder
    private var contentArea: some View {
        List {
            if let historyErr = appState.historyLoadError {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Verlauf nicht lesbar")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                        Text(historyErr)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            Button("Erneut laden") {
                                appState.loadHistory()
                            }
                            .frame(minHeight: 44)
                            .buttonStyle(.bordered)

                            Button("Sichern & neu starten", role: .destructive) {
                                appState.backupAndResetCorruptHistory()
                            }
                            .frame(minHeight: 44)
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            if appState.isTranscribing {
                Section {
                    transcribingCard
                }
            }

            if !appState.failedRecordingJobs.isEmpty {
                Section {
                    ForEach(appState.failedRecordingJobs) { savedJob in
                        savedRecordingRetryCard(savedJob)
                    }
                }
            }

            Section {
                if let current = appState.selectedResult {
                    resultCard(current)
                } else if !appState.isTranscribing {
                    emptyStateCard
                }
            }

            if !appState.results.isEmpty {
                historySection
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
    }

    private var transcribingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text(appState.currentJobName ?? "Aufnahme")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(appState.queuedCount > 0
                         ? "Transkribiert offline … noch \(appState.queuedCount) in Warteschlange"
                         : "Transkribiert offline auf diesem iPhone …")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            Button(role: .destructive) {
                appState.cancelActiveTranscriptions()
            } label: {
                Text("Abbrechen")
                    .frame(minHeight: 44)
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
    }

    private func savedRecordingRetryCard(_ job: IOSAppState.PendingJob) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Gesicherte Aufnahme bereit")
                .font(.subheadline.weight(.semibold))
            Text("„\(job.url.lastPathComponent)“ wurde behalten, damit Ihr Diktat nicht verloren geht.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button {
                    appState.retryFailedRecording(id: job.id)
                } label: {
                    Text("Erneut versuchen")
                        .frame(minHeight: 44)
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)

                Button(role: .destructive) {
                    appState.discardFailedRecording(id: job.id)
                } label: {
                    Text("Verwerfen")
                        .frame(minHeight: 44)
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 4)
    }

    private func resultCard(_ result: TranscriptionResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.sourceName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text("\(result.detectedLanguage.uppercased()) · \(result.durationMs) ms")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isTranscriptFocused {
                    Button {
                        let editingID = focusedResultID ?? result.id
                        focusedResultID = nil
                        isTranscriptFocused = false
                        appState.finishEditingTranscript(for: editingID, allowAutoCopy: true)
                    } label: {
                        Text("Fertig")
                            .font(.footnote.weight(.semibold))
                            .frame(minHeight: 44)
                            .padding(.horizontal, 10)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Text("Tippen zum Bearbeiten")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            TextEditor(text: Binding(
                get: { result.text },
                set: { appState.updateTranscriptText(for: result.id, newText: $0) }
            ))
            .focused($isTranscriptFocused)
            .font(.body)
            .frame(minHeight: 130)
            .scrollContentBackground(.hidden)
            .padding(8)
            .background(
                Color(.tertiarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        isTranscriptFocused ? Color.accentColor.opacity(0.6) : Color.clear,
                        lineWidth: 1.5
                    )
            )
            .accessibilityLabel("Erkannter Text, direkt bearbeitbar")

            if let suggestion = appState.pendingLearnedSuggestions.first {
                learnedSuggestionChip(suggestion, resultID: result.id)
            }

            HStack(spacing: 10) {
                let isCopied = appState.copiedResultID == result.id
                Button {
                    appState.copyResult(result, showToast: false)
                } label: {
                    Label(isCopied ? "Kopiert" : "Kopieren",
                          systemImage: isCopied ? "checkmark" : "doc.on.doc")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(isCopied ? "Text kopiert" : "Text kopieren")

                ShareLink(item: result.text) {
                    Label("Teilen", systemImage: "square.and.arrow.up")
                        .lineLimit(1)
                        .frame(minWidth: 100, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Text teilen")
            }
        }
        .padding(.vertical, 6)
    }

    private func learnedSuggestionChip(_ suggestion: LearnedRuleSuggestion, resultID: UUID) -> some View {
        HStack(spacing: 8) {
            Text("„\(suggestion.alias)“ → „\(suggestion.canonical)“ als Regel merken?")
                .font(.footnote)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                appState.acceptLearnedSuggestion(suggestion, for: resultID)
            } label: {
                Text("Merken")
                    .font(.footnote.weight(.semibold))
                    .frame(minHeight: 44)
                    .padding(.horizontal, 10)
            }
            .buttonStyle(.borderedProminent)

            Button {
                appState.dismissLearnedSuggestion(suggestion, for: resultID)
            } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Vorschlag verwerfen")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var emptyStateCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text("Bereit für Ihr Diktat")
                .font(.headline)

            Text("Starten Sie unten eine Aufnahme, tippen Sie oben rechts auf „Importieren“ oder teilen Sie Sprachnachrichten direkt an Wortlaut.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 12)
    }

    private var historySection: some View {
        Section {
            ForEach(appState.results) { item in
                Button {
                    if let editingID = focusedResultID ?? (isTranscriptFocused ? appState.selectedResult?.id : nil),
                       editingID != item.id {
                        focusedResultID = nil
                        isTranscriptFocused = false
                        appState.finishEditingTranscript(for: editingID, allowAutoCopy: true)
                    } else {
                        focusedResultID = nil
                        isTranscriptFocused = false
                    }
                    appState.selectResult(id: item.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.sourceName)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(item.text)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if appState.selectedResult?.id == item.id {
                            Image(systemName: "checkmark")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        focusedResultID = nil
                        isTranscriptFocused = false
                        appState.deleteResult(id: item.id)
                    } label: {
                        Label("Löschen", systemImage: "trash")
                    }
                }
            }
        } header: {
            HStack {
                Text("Verlauf (\(appState.results.count))")
                Spacer()
                Button("Verlauf leeren") {
                    showClearHistoryConfirm = true
                }
                .font(.footnote)
                .textCase(nil)
                .frame(minHeight: 44)
            }
        } footer: {
            Text(
                appState.isHistoryICloudSyncEnabled
                    ? "Ihr Verlauf wird über Ihr privates Apple-iCloud-Konto mit Ihren Geräten abgeglichen (in Einstellungen abschaltbar). Zum Löschen nach links wischen."
                    : "Ihr Verlauf bleibt ausschließlich lokal auf diesem iPhone. Zum Löschen nach links wischen."
            )
        }
    }

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            if let toast = appState.autoCopiedToastMessage {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.accentColor, in: Capsule())
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .accessibilityLabel("In die Zwischenablage kopiert")
            }
            Divider()
            if appState.isRecordingBusy {
                HStack(spacing: 12) {
                    Button {
                        appState.cancelRecording()
                    } label: {
                        Text("Abbrechen")
                            .frame(minWidth: 88, minHeight: 48)
                    }
                    .buttonStyle(.bordered)

                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 9, height: 9)
                        Text(formatDuration(appState.recordingElapsedSeconds))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                    }
                    .frame(minWidth: 64)
                    .accessibilityLabel("Aufnahmedauer \(formatDuration(appState.recordingElapsedSeconds))")

                    Button {
                        appState.stopRecordingAndTranscribe()
                    } label: {
                        Label("Beenden", systemImage: "stop.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(!appState.isRecording)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            } else {
                Button {
                    appState.startRecording()
                } label: {
                    Label("Aufnahme starten", systemImage: "mic.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .background(.bar)
        .animation(.easeInOut(duration: 0.2), value: appState.autoCopiedToastMessage)
    }

    private func formatDuration(_ seconds: Int) -> String {
        let mins = seconds / 60
        let secs = seconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
