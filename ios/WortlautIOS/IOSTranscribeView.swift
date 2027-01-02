import SwiftUI
import UniformTypeIdentifiers
import WortlautCore
import WortlautDiarization

private struct MarkdownDocumentExport: Transferable {
    let filename: String
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: UTType(filenameExtension: "md") ?? .plainText) { item in
            item.data
        }
        .suggestedFileName { item in
            item.filename
        }
    }
}

private struct IOSLabelRenameRow: View {
    let prefix: String
    let currentValue: String
    let placeholder: String
    let accessibilityTitle: String
    let onCommit: (String) -> Void

    @State private var draft: String
    @FocusState private var isFocused: Bool

    init(
        prefix: String,
        currentValue: String,
        placeholder: String,
        accessibilityTitle: String,
        onCommit: @escaping (String) -> Void
    ) {
        self.prefix = prefix
        self.currentValue = currentValue
        self.placeholder = placeholder
        self.accessibilityTitle = accessibilityTitle
        self.onCommit = onCommit
        self._draft = State(initialValue: currentValue)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(prefix)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .leading)
                .lineLimit(1)
            TextField(placeholder, text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .submitLabel(.done)
                .frame(minHeight: 44)
                .accessibilityLabel(accessibilityTitle)
                .onSubmit { commit() }
                .onChange(of: isFocused) { oldVal, newVal in
                    if oldVal && !newVal { commit() }
                }
                .onChange(of: currentValue) { _, newVal in
                    if !isFocused && draft != newVal {
                        draft = newVal
                    }
                }
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) != currentValue {
                Button {
                    isFocused = false
                    commit()
                } label: {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("Umbenennung übernehmen")
            }
        }
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            draft = currentValue
            return
        }
        guard trimmed != currentValue else { return }
        onCommit(trimmed)
    }
}

struct IOSTranscribeView: View {
    @Bindable var appState: IOSAppState
    @State private var showFileImporter = false
    @State private var pendingClearMode: RecordingMode?
    @State private var showCancelMeetingConfirm = false
    @State private var showRenameSections = false
    @State private var showRenameSpeakers = false
    @State private var focusedResultID: UUID?
    @State private var transcriptDraft: String
    @State private var draftResultID: UUID?
    @State private var lastSyncedText: String
    @State private var draftDirty: Bool = false
    @FocusState private var isTranscriptFocused: Bool

    init(appState: IOSAppState) {
        self.appState = appState
        let initial = appState.selectedResult
        let initialText = initial?.text ?? ""
        self._transcriptDraft = State(initialValue: initialText)
        self._draftResultID = State(initialValue: initial?.id)
        self._lastSyncedText = State(initialValue: initialText)
    }

    private static let importTypes: [UTType] = [
        .audio,
        .mpeg4Movie,
        .movie,
    ]

    var body: some View {
        NavigationStack {
            contentArea
                .navigationTitle("Transkribieren")
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .top, spacing: 0) {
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
                    }
                    .background(.bar)
                }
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
                        commitAndFinishEditing(
                            editingID: focusedResultID ?? appState.selectedResult?.id,
                            allowAutoCopy: true
                        )
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                syncDraftFromSelectedResult(force: true)
            }
            .onChange(of: appState.selectedResult?.id) { oldID, newID in
                guard oldID != newID else { return }
                if let editingID = focusedResultID ?? (isTranscriptFocused ? oldID : nil) {
                    // Automatischer Wechsel (z. B. Import oder iCloud-Sync) speichert, überschreibt aber nie die Zwischenablage.
                    commitAndFinishEditing(editingID: editingID, allowAutoCopy: false)
                } else {
                    isTranscriptFocused = false
                }
                syncDraftFromSelectedResult(force: true)
            }
            .onChange(of: appState.selectedResult?.text) { _, _ in
                syncDraftFromSelectedResult(force: false)
            }
            .onChange(of: transcriptDraft) { _, newValue in
                guard let activeID = draftResultID,
                      activeID == appState.selectedResult?.id else { return }
                guard newValue != lastSyncedText else { return }
                draftDirty = true
                lastSyncedText = newValue
                appState.updateTranscriptText(for: activeID, newText: newValue)
            }
            .onChange(of: isTranscriptFocused) { oldValue, newValue in
                if newValue {
                    focusedResultID = appState.selectedResult?.id
                    if draftResultID != appState.selectedResult?.id {
                        syncDraftFromSelectedResult(force: true)
                    }
                } else if oldValue, let editingID = focusedResultID {
                    commitAndFinishEditing(editingID: editingID, allowAutoCopy: true)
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
                pendingClearMode == .meeting ? "Alle Besprechungen löschen?" : "Diktatverlauf löschen?",
                isPresented: Binding(
                    get: { pendingClearMode != nil },
                    set: { if !$0 { pendingClearMode = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button(pendingClearMode == .meeting ? "Besprechungen löschen" : "Diktatverlauf löschen", role: .destructive) {
                    guard let targetMode = pendingClearMode else { return }
                    pendingClearMode = nil
                    draftDirty = false
                    focusedResultID = nil
                    isTranscriptFocused = false
                    appState.clearHistory(for: targetMode)
                }
                Button("Abbrechen", role: .cancel) {
                    pendingClearMode = nil
                }
            } message: {
                Text(
                    pendingClearMode == .meeting
                        ? "Alle gespeicherten Besprechungsprotokolle auf diesem iPhone werden entfernt. Kurzdiktate bleiben erhalten."
                        : "Alle gespeicherten Kurzdiktate auf diesem iPhone werden entfernt. Besprechungsprotokolle bleiben erhalten."
                )
            }
            .confirmationDialog(
                "Laufende Besprechung verwerfen?",
                isPresented: $showCancelMeetingConfirm,
                titleVisibility: .visible
            ) {
                Button("Besprechung verwerfen", role: .destructive) {
                    appState.cancelMeetingRecording()
                }
                Button("Weiter aufnehmen", role: .cancel) {}
            } message: {
                Text("Alle bisher aufgenommenen Abschnitte dieser Besprechung werden unwiderruflich gelöscht.")
            }
        }
    }

    private var controlsBar: some View {
        VStack(spacing: 6) {
            Picker("Modus", selection: $appState.recordingMode) {
                ForEach(RecordingMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(appState.isRecordingBusy)
            .padding(.top, 6)

            HStack(spacing: 12) {
                Picker("Sprache", selection: $appState.selectedLanguage) {
                    ForEach(TranscriptionLanguage.pickerCases) { lang in
                        Text(lang.label).tag(lang)
                    }
                }
                .pickerStyle(.menu)
                .frame(minHeight: 44)
                .disabled(appState.isRecordingBusy)

                Spacer()

                if appState.recordingMode == .quickDictation {
                    Picker("Format", selection: $appState.selectedFormat) {
                        ForEach(OutputFormat.allCases) { fmt in
                            Text(fmt.label).tag(fmt)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(minHeight: 44)
                    .disabled(appState.isRecordingBusy)
                } else {
                    Label("Markdown-Protokoll", systemImage: "doc.richtext")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 44)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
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

            if appState.recordingMode == .meeting || appState.meetingPhase != .idle {
                Section {
                    meetingControlCard
                }
            }

            if appState.isTranscribing {
                Section {
                    transcribingCard
                }
            }

            if appState.recordingMode == .meeting && !appState.failedMeetingSessions.isEmpty {
                Section {
                    ForEach(appState.failedMeetingSessions) { savedSession in
                        savedMeetingRetryCard(savedSession)
                    }
                }
            }

            if appState.recordingMode == .quickDictation && !appState.failedRecordingJobs.isEmpty {
                Section {
                    ForEach(appState.failedRecordingJobs) { savedJob in
                        savedRecordingRetryCard(savedJob)
                    }
                }
            }

            if let current = appState.selectedResult {
                Section {
                    resultCard(current)
                }
            } else if appState.recordingMode == .quickDictation && !appState.isTranscribing {
                Section {
                    emptyStateCard
                }
            }

            if !appState.visibleResults.isEmpty {
                historySection
            }
        }
        .id(appState.recordingMode)
        .listStyle(.insetGrouped)
        .contentMargins(.top, 12, for: .scrollContent)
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
                    Text(appState.isDiarizingMeeting
                         ? "Ordnet Sprecher lokal auf diesem iPhone zu …"
                         : (appState.meetingProgressTotal > 1
                            ? "Transkribiert offline Abschnitt \(appState.meetingProgressCurrent) von \(appState.meetingProgressTotal) …"
                            : (appState.queuedCount > 0
                               ? "Transkribiert offline … noch \(appState.queuedCount) in Warteschlange"
                               : "Transkribiert offline auf diesem iPhone …")))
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

    @ViewBuilder
    private var meetingControlCard: some View {
        switch appState.meetingPhase {
        case .idle:
            VStack(alignment: .leading, spacing: 12) {
                Label("Sichtbare lokale Aufnahme", systemImage: "record.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                Text("Für Besprechungen und Begehungen: Abschnitte per Tipp markieren, Pausen trennen Absätze, Ausgabe als fertiges Markdown-Protokoll.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Toggle(isOn: $appState.isSpeakerDiarizationEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sprechertrennung (Beta, lokal)")
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Ordnet Beiträge lokal anonymen Sprechern zu – ohne Stimmprofile, ohne Netzwerk.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(!SpeakerDiarizer.areBundledModelsAvailable())
                .frame(minHeight: 44)

                Toggle(isOn: $appState.meetingConsentConfirmed) {
                    Text(
                        appState.isSpeakerDiarizationEnabled
                            ? "Alle Anwesenden sind mit der lokalen Aufnahme und der rein lokalen Sprecherzuordnung (ohne Stimmprofile) einverstanden."
                            : "Alle Anwesenden sind mit der lokalen Aufnahme einverstanden."
                    )
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(minHeight: 44)

                Toggle(isOn: $appState.keepScreenAwakeDuringMeeting) {
                    Text("Bildschirm während der Aufnahme aktiv halten")
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(minHeight: 44)
            }
            .padding(.vertical, 4)

        case .starting:
            HStack(spacing: 12) {
                ProgressView()
                Text("Besprechungsaufnahme wird gestartet …")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)

        case .resuming:
            HStack(spacing: 12) {
                ProgressView()
                Text("Besprechungsaufnahme wird fortgesetzt …")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)

        case .recording:
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 12, height: 12)
                    Text("AUFNAHME LÄUFT · LOKAL")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.red)
                    Spacer()
                    Text(MeetingProtocol.formatLongDuration(TimeInterval(appState.meetingElapsedSeconds)))
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .accessibilityLabel("Aufnahmedauer \(MeetingProtocol.formatLongDuration(TimeInterval(appState.meetingElapsedSeconds)))")
                }

                Button {
                    appState.addMeetingMarker()
                } label: {
                    Label("Abschnitt markieren", systemImage: "bookmark.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)

                if !appState.meetingMarkers.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Gesetzte Abschnitte (\(appState.meetingMarkers.count))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(appState.meetingMarkers.suffix(4)) { marker in
                            HStack(spacing: 8) {
                                Text(MeetingProtocol.formatTimestamp(marker.offsetSeconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(marker.title)
                                    .font(.footnote)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 6)

        case .paused(let reason):
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Aufnahme gesichert (pausiert)", systemImage: "pause.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    Spacer()
                    Text(MeetingProtocol.formatLongDuration(TimeInterval(appState.meetingElapsedSeconds)))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                }

                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button {
                        appState.resumeMeetingRecording()
                    } label: {
                        Label("Fortsetzen", systemImage: "mic.fill")
                            .frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        appState.finishMeetingRecordingAndTranscribe()
                    } label: {
                        Text("Beenden")
                            .frame(minWidth: 96, minHeight: 46)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func savedMeetingRetryCard(_ session: CompletedMeetingSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Gesicherte Besprechung bereit")
                .font(.subheadline.weight(.semibold))
            Text("\(MeetingProtocol.defaultDisplayTitle(for: session.startedAt)) (\(MeetingProtocol.formatTimestamp(session.totalDurationSeconds)), \(session.chunks.count) Abschnitte) wurde lokal behalten.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button {
                    appState.retryFailedMeetingSession(id: session.id)
                } label: {
                    Text("Erneut versuchen")
                        .frame(minHeight: 44)
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)

                Button(role: .destructive) {
                    appState.discardFailedMeetingSession(id: session.id)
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
                        commitAndFinishEditing(
                            editingID: focusedResultID ?? result.id,
                            allowAutoCopy: true
                        )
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

            if let proto = result.meetingProtocol, !proto.speakers.isEmpty {
                DisclosureGroup("Sprecher umbenennen (\(proto.speakers.count))", isExpanded: $showRenameSpeakers) {
                    VStack(spacing: 8) {
                        ForEach(Array(proto.speakers.enumerated()), id: \.element.id) { idx, speaker in
                            IOSLabelRenameRow(
                                prefix: "Sprecher \(idx + 1)",
                                currentValue: speaker.displayName,
                                placeholder: "Name (z. B. Alexander)",
                                accessibilityTitle: "Name für Sprecher \(idx + 1)",
                                onCommit: { newName in
                                    appState.renameMeetingSpeaker(
                                        resultID: result.id,
                                        speakerID: speaker.id,
                                        newName: newName
                                    )
                                }
                            )
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.footnote.weight(.medium))
            }

            if let proto = result.meetingProtocol, !proto.sections.isEmpty {
                DisclosureGroup("Abschnitte umbenennen (\(proto.sections.count))", isExpanded: $showRenameSections) {
                    VStack(spacing: 8) {
                        ForEach(proto.sections) { section in
                            IOSLabelRenameRow(
                                prefix: MeetingProtocol.formatTimestamp(section.startOffsetSeconds),
                                currentValue: section.title,
                                placeholder: "Abschnittstitel",
                                accessibilityTitle: "Titel für Abschnitt ab \(MeetingProtocol.formatTimestamp(section.startOffsetSeconds))",
                                onCommit: { newTitle in
                                    appState.renameMeetingSection(
                                        resultID: result.id,
                                        sectionID: section.id,
                                        newTitle: newTitle
                                    )
                                }
                            )
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.footnote.weight(.medium))
            }

            TextEditor(text: $transcriptDraft)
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

            if result.isMeetingProtocol,
               appState.isHistoryICloudSyncEnabled,
               result.text.utf8.count > TranscriptHistoryKVSSync.maxSingleEntryTextBytes {
                Text("Dieses Protokoll ist über 32 KB groß und bleibt vollständig lokal gespeichert. Nutzen Sie „Teilen“ oder „Markdown kopieren“ für den Export.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                let isCopied = appState.copiedResultID == result.id
                let isMeeting = result.isMeetingProtocol
                Button {
                    appState.copyResult(result, showToast: false)
                } label: {
                    Label(isCopied ? "Kopiert" : (isMeeting ? "Markdown kopieren" : "Kopieren"),
                          systemImage: isCopied ? "checkmark" : "doc.on.doc")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(isCopied ? "Text kopiert" : (isMeeting ? "Markdown kopieren" : "Text kopieren"))

                if isMeeting {
                    let mdFile = MarkdownDocumentExport(
                        filename: safeMarkdownFilename(for: result),
                        data: Data(result.text.utf8)
                    )
                    ShareLink(
                        item: mdFile,
                        preview: SharePreview(mdFile.filename, image: Image(systemName: "doc.richtext"))
                    ) {
                        Label("Teilen", systemImage: "square.and.arrow.up")
                            .lineLimit(1)
                            .frame(minWidth: 100, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Markdown-Protokoll teilen")
                } else {
                    ShareLink(item: result.text) {
                        Label("Teilen", systemImage: "square.and.arrow.up")
                            .lineLimit(1)
                            .frame(minWidth: 100, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Text teilen")
                }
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
            ForEach(appState.visibleResults) { item in
                Button {
                    if let editingID = focusedResultID ?? (isTranscriptFocused ? appState.selectedResult?.id : nil),
                       editingID != item.id {
                        commitAndFinishEditing(editingID: editingID, allowAutoCopy: true)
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
                        draftDirty = false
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
                Text(
                    appState.recordingMode == .meeting
                        ? "Besprechungen (\(appState.visibleResults.count))"
                        : "Verlauf (\(appState.visibleResults.count))"
                )
                Spacer()
                Button(appState.recordingMode == .meeting ? "Leeren" : "Verlauf leeren") {
                    pendingClearMode = appState.recordingMode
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
            if appState.meetingPhase != .idle {
                HStack(spacing: 12) {
                    Button {
                        if appState.meetingElapsedSeconds >= 5 {
                            showCancelMeetingConfirm = true
                        } else {
                            appState.cancelMeetingRecording()
                        }
                    } label: {
                        Text("Verwerfen")
                            .frame(minWidth: 92, minHeight: 48)
                    }
                    .buttonStyle(.bordered)

                    HStack(spacing: 6) {
                        Circle()
                            .fill(appState.meetingPhase == .recording ? Color.red : Color.orange)
                            .frame(width: 9, height: 9)
                        Text(MeetingProtocol.formatLongDuration(TimeInterval(appState.meetingElapsedSeconds)))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                    }
                    .frame(minWidth: 74)
                    .accessibilityLabel("Aufnahmedauer \(MeetingProtocol.formatLongDuration(TimeInterval(appState.meetingElapsedSeconds)))")

                    Button {
                        appState.finishMeetingRecordingAndTranscribe()
                    } label: {
                        Label("Beenden", systemImage: "stop.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(appState.meetingPhase.isTransitioning)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            } else if appState.isRecordingBusy {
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
            } else if appState.recordingMode == .meeting {
                Button {
                    appState.startMeetingRecording()
                } label: {
                    Label("Besprechung starten", systemImage: "record.circle")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!appState.meetingConsentConfirmed)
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

    private func commitAndFinishEditing(editingID: UUID?, allowAutoCopy: Bool) {
        if let editingID, draftDirty, draftResultID == editingID {
            lastSyncedText = transcriptDraft
            appState.updateTranscriptText(for: editingID, newText: transcriptDraft)
        }
        draftDirty = false
        focusedResultID = nil
        isTranscriptFocused = false
        if let editingID {
            appState.finishEditingTranscript(for: editingID, allowAutoCopy: allowAutoCopy)
        }
        // Nach Fokusverlust eventuelle externe Änderungen (z. B. iCloud-Sync ohne eigene Eingabe) sauber übernehmen.
        syncDraftFromSelectedResult(force: false)
    }

    private func syncDraftFromSelectedResult(force: Bool) {
        guard let selected = appState.selectedResult else {
            draftResultID = nil
            lastSyncedText = ""
            transcriptDraft = ""
            draftDirty = false
            return
        }
        if force || draftResultID != selected.id {
            draftResultID = selected.id
            lastSyncedText = selected.text
            transcriptDraft = selected.text
            draftDirty = false
        } else if !isTranscriptFocused && transcriptDraft != selected.text {
            lastSyncedText = selected.text
            transcriptDraft = selected.text
            draftDirty = false
        }
    }

    private func safeMarkdownFilename(for result: TranscriptionResult) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd_HH-mm"
        return "\(df.string(from: result.createdAt))_Besprechung.md"
    }

    private func formatDuration(_ seconds: Int) -> String {
        let mins = seconds / 60
        let secs = seconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
