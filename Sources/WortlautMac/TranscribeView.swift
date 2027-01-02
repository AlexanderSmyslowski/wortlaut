import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WortlautCore

private struct MacLabelRenameRow: View {
    let prefix: String
    let currentValue: String
    let placeholder: String
    let onCommit: (String) -> Void

    @State private var draft: String
    @FocusState private var isFocused: Bool

    init(prefix: String, currentValue: String, placeholder: String, onCommit: @escaping (String) -> Void) {
        self.prefix = prefix
        self.currentValue = currentValue
        self.placeholder = placeholder
        self.onCommit = onCommit
        self._draft = State(initialValue: currentValue)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(prefix)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
                .lineLimit(1)
            TextField(placeholder, text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit { commit() }
                .onChange(of: isFocused) { oldVal, newVal in
                    if oldVal && !newVal { commit() }
                }
                .onChange(of: currentValue) { _, newVal in
                    if !isFocused && draft != newVal { draft = newVal }
                }
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) != currentValue {
                Button("Übernehmen") {
                    isFocused = false
                    commit()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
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

struct TranscribeView: View {
    @Bindable var state: AppState
    @State private var isDropTargeted = false
    @State private var copiedID: UUID?
    @State private var pendingClearMode: RecordingMode?
    @State private var showCancelMeetingConfirm = false
    @State private var showRenameSections = false
    @State private var showRenameSpeakers = false
    @State private var transcriptDraft: String
    @State private var draftResultID: UUID?
    @State private var lastSyncedText: String
    @State private var draftDirty: Bool = false
    @FocusState private var isTranscriptFocused: Bool

    init(state: AppState) {
        self.state = state
        let initial = state.selectedResult
        let initialText = initial?.text ?? ""
        self._transcriptDraft = State(initialValue: initialText)
        self._draftResultID = State(initialValue: initial?.id)
        self._lastSyncedText = State(initialValue: initialText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            headerBar

            if !state.missingRequirements.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Voraussetzungen unvollständig")
                        .font(.headline)
                    ForEach(state.missingRequirements, id: \.self) { line in
                        Text(line)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            if let error = state.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            } else if let notice = state.meetingStatusMessage {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            if let historyErr = state.historyLoadError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(historyErr)
                        .font(.callout)
                        .foregroundStyle(.red)
                    HStack(spacing: 12) {
                        Button("Erneut laden") {
                            state.loadHistory()
                        }
                        .buttonStyle(.bordered)

                        Button("Sichern und neu anlegen", role: .destructive) {
                            state.backupAndResetCorruptHistory()
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            if state.historyAccountChangePending {
                HStack(spacing: 12) {
                    Text("Apple-iCloud-Konto gewechselt – Verlaufsabgleich zum Schutz Ihrer Transkripte pausiert.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Verlauf lokal behalten") {
                        state.keepHistoryLocalOnly()
                    }
                    .buttonStyle(.bordered)
                    Button("Verlauf abgleichen") {
                        state.adoptCurrentICloudAccountForHistory()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            recordingBar

            if state.recordingMode == .quickDictation && !state.failedQuickRecordings.isEmpty {
                ForEach(state.failedQuickRecordings) { rec in
                    HStack(spacing: 12) {
                        Text("Gesicherte Aufnahme (\(TranscriptionResult.recordingDisplayTitle(for: rec.createdAt))) bereit.")
                            .font(.callout)
                        Spacer()
                        Button("Erneut versuchen") {
                            state.retryFailedQuickRecording(id: rec.id)
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Verwerfen", role: .destructive) {
                            state.discardFailedQuickRecording(id: rec.id)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(12)
                    .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            if state.recordingMode == .meeting && !state.failedMeetingSessions.isEmpty {
                ForEach(state.failedMeetingSessions) { session in
                    HStack(spacing: 12) {
                        Text("Gesicherte Besprechung (\(MeetingProtocol.formatTimestamp(session.totalDurationSeconds))) bereit.")
                            .font(.callout)
                        Spacer()
                        Button("Erneut versuchen") {
                            state.retryFailedMeetingSession(id: session.id)
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Verwerfen", role: .destructive) {
                            state.discardFailedMeetingSession(id: session.id)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(12)
                    .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            dropZone

            if !state.visibleHistory.isEmpty {
                Divider()
                resultArea
            }

            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: 920, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            syncDraftFromSelectedResult(force: true)
        }
        .onChange(of: state.selectedResult?.id) { oldID, newID in
            guard oldID != newID else { return }
            if let oldID, draftDirty, draftResultID == oldID {
                lastSyncedText = transcriptDraft
                state.updateTranscriptText(for: oldID, newText: transcriptDraft)
            }
            draftDirty = false
            isTranscriptFocused = false
            syncDraftFromSelectedResult(force: true)
        }
        .onChange(of: state.selectedResult?.text) { _, _ in
            syncDraftFromSelectedResult(force: false)
        }
        .onChange(of: transcriptDraft) { _, newValue in
            guard let activeID = draftResultID,
                  activeID == state.selectedResult?.id else { return }
            guard newValue != lastSyncedText else { return }
            draftDirty = true
            lastSyncedText = newValue
            state.updateTranscriptText(for: activeID, newText: newValue)
        }
        .onChange(of: isTranscriptFocused) { oldValue, newValue in
            if oldValue && !newValue {
                if draftDirty, let activeID = draftResultID, activeID == state.selectedResult?.id {
                    lastSyncedText = transcriptDraft
                    state.updateTranscriptText(for: activeID, newText: transcriptDraft)
                }
                draftDirty = false
                syncDraftFromSelectedResult(force: false)
            }
        }
    }

    private var headerBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text("Transkribieren")
                .font(.title2.weight(.semibold))

            Picker("Modus", selection: $state.recordingMode) {
                ForEach(RecordingMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 220)
            .disabled(state.isAnyRecordingBusy)

            Spacer()

            Picker("Sprache", selection: $state.language) {
                ForEach(TranscriptionLanguage.pickerCases) { lang in
                    Text(lang.label).tag(lang)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 170)
            .disabled(state.isAnyRecordingBusy)

            if state.recordingMode == .quickDictation {
                Picker("Format", selection: $state.outputFormat) {
                    ForEach(OutputFormat.allCases) { fmt in
                        Text(fmt.label).tag(fmt)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 190)
                .disabled(state.isAnyRecordingBusy)
            } else {
                Label("Markdown-Protokoll", systemImage: "doc.richtext")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var recordingBar: some View {
        if state.recordingMode == .meeting || state.meetingPhase != .idle {
            meetingRecordingBar
        } else {
            quickRecordingBar
        }
    }

    private var meetingRecordingBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch state.meetingPhase {
            case .idle:
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Toggle(
                            "Sprechertrennung (Beta, lokal, ohne Stimmprofile)",
                            isOn: Binding(
                                get: { state.isSpeakerDiarizationEnabled && state.isSpeakerDiarizationSupportedForCurrentEngine },
                                set: { state.setSpeakerDiarizationEnabled($0) }
                            )
                        )
                        .font(.callout)
                        .disabled(!state.isSpeakerDiarizationSupportedForCurrentEngine)

                        if !state.engineBackend.supportsTimestampsAndDiarization {
                            Text("Erfordert Zeitstempel (verfügbar mit Apple On-Device oder whisper.blood unter Integration).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }

                    HStack(spacing: 12) {
                        let diarizationActive = state.isSpeakerDiarizationEnabled && state.isSpeakerDiarizationSupportedForCurrentEngine
                        Toggle(
                            diarizationActive
                                ? "Alle Anwesenden sind mit der lokalen Aufnahme und der rein lokalen Sprecherzuordnung (ohne Stimmprofile) einverstanden"
                                : "Alle Anwesenden sind mit der lokalen Aufnahme einverstanden",
                            isOn: $state.meetingConsentConfirmed
                        )
                        .font(.callout)

                        Spacer()

                        Button {
                            state.startMeetingRecording()
                        } label: {
                            Label("Besprechung starten", systemImage: "record.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(!state.meetingConsentConfirmed || state.isTranscribing)
                    }
                }

            case .starting:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Besprechungsaufnahme wird gestartet…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

            case .resuming:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Besprechungsaufnahme wird fortgesetzt…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

            case .recording:
                HStack(spacing: 12) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 10, height: 10)
                    Text("AUFNAHME LÄUFT · LOKAL")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.red)
                    Text(MeetingProtocol.formatLongDuration(TimeInterval(state.meetingElapsedSeconds)))
                        .font(.body.monospacedDigit().weight(.semibold))

                    Button {
                        state.addMeetingMarker()
                    } label: {
                        Label("Abschnitt markieren (\(state.meetingMarkers.count))", systemImage: "bookmark.fill")
                    }
                    .keyboardShortcut("m", modifiers: .command)
                    .buttonStyle(.borderedProminent)

                    Spacer()

                    Button {
                        state.finishMeetingRecordingAndTranscribe()
                    } label: {
                        Label("Beenden", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)

                    Button("Verwerfen") {
                        if state.meetingElapsedSeconds >= 5 {
                            showCancelMeetingConfirm = true
                        } else {
                            state.cancelMeetingRecording()
                        }
                    }
                    .buttonStyle(.bordered)
                }

            case .paused(let reason):
                HStack(spacing: 12) {
                    Label("Pausiert (\(MeetingProtocol.formatLongDuration(TimeInterval(state.meetingElapsedSeconds))))", systemImage: "pause.circle.fill")
                        .foregroundStyle(.orange)
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Fortsetzen") {
                        state.resumeMeetingRecording()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Beenden") {
                        state.finishMeetingRecordingAndTranscribe()
                    }
                    .buttonStyle(.bordered)
                    Button("Verwerfen", role: .destructive) {
                        showCancelMeetingConfirm = true
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
        .confirmationDialog(
            "Laufende Besprechung verwerfen?",
            isPresented: $showCancelMeetingConfirm,
            titleVisibility: .visible
        ) {
            Button("Besprechung verwerfen", role: .destructive) {
                state.cancelMeetingRecording()
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Alle bisher aufgenommenen Abschnitte werden gelöscht.")
        }
    }

    private var quickRecordingBar: some View {
        HStack(spacing: 12) {
            if state.isRecording {
                Button {
                    state.stopAndTranscribeRecording()
                } label: {
                    Label("Aufnahme beenden", systemImage: "stop.fill")
                }
                .keyboardShortcut("r", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .tint(.red)

                Text(state.formattedRecordingDuration)
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Aufnahmedauer \(state.formattedRecordingDuration)")

                Button("Abbrechen") {
                    state.cancelRecording()
                }
                .keyboardShortcut(.escape, modifiers: [])
                .buttonStyle(.bordered)
            } else {
                Button {
                    state.startRecording()
                } label: {
                    Label(state.isStartingRecording ? "Startet Aufnahme…" : "Aufnahme starten", systemImage: "mic")
                }
                .keyboardShortcut("r", modifiers: .command)
                .buttonStyle(.bordered)
                .disabled(state.isTranscribing || state.isStartingRecording)
            }

            Spacer()

            Toggle("Verlauf über iCloud (iPhone ↔ Mac)", isOn: Binding(
                get: { state.isHistoryICloudSyncEnabled },
                set: { state.setHistoryICloudSyncEnabled($0) }
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
            .disabled(!state.hasICloudKVSEntitlement)
            .help(state.historyICloudStatusLabel)

            Toggle("Nach Aufnahme automatisch kopieren", isOn: Binding(
                get: { state.autoCopyRecording },
                set: { state.setAutoCopyRecording($0) }
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
    }

    private var dropZone: some View {
        VStack(spacing: 12) {
            if state.isTranscribing {
                ProgressView()
                    .controlSize(.regular)
                Text(state.isDiarizingMeeting
                     ? "Ordnet Sprecher lokal zu…"
                     : (state.meetingProgressTotal > 1
                        ? "Transkribiert Abschnitt \(state.meetingProgressCurrent) von \(state.meetingProgressTotal)…"
                        : "Transkribiert \(state.activeFileName ?? "Aufnahme")…"))
                    .font(.body)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "arrow.down.doc")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Audiodatei hier ablegen (M4A, MP3, WAV, MP4)")
                    .font(.body)
                Button("Audiodatei wählen…") {
                    chooseAudioFile()
                }
                .keyboardShortcut("o", modifiers: .command)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(state.isRecording)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 120)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isDropTargeted ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.3),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                )
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ablagebereich für Audiodateien")
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    @ViewBuilder
    private var resultArea: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(
                        state.recordingMode == .meeting
                            ? "Besprechungen (\(state.visibleHistory.count))"
                            : "Verlauf (\(state.visibleHistory.count))"
                    )
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Leeren") {
                        pendingClearMode = state.recordingMode
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                List(state.visibleHistory, selection: $state.selectedResultID) { item in
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.sourceName)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Text(item.text)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Button {
                            state.deleteResult(id: item.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("\(item.sourceName) löschen")
                    }
                    .padding(.vertical, 2)
                    .tag(item.id)
                }
                .listStyle(.plain)
                .accessibilityLabel("Gespeicherte Transkripte")
            }
            .frame(width: 230)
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
                    state.clearHistory(for: targetMode)
                }
                Button("Abbrechen", role: .cancel) {
                    pendingClearMode = nil
                }
            } message: {
                Text(
                    pendingClearMode == .meeting
                        ? "Alle gespeicherten Besprechungsprotokolle werden entfernt. Kurzdiktate bleiben erhalten."
                        : "Alle gespeicherten Kurzdiktate werden entfernt. Besprechungsprotokolle bleiben erhalten."
                )
            }

            if let result = state.selectedResult {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(result.sourceName)
                            .font(.headline)
                            .lineLimit(1)
                        Spacer()
                        Text("\(result.detectedLanguage.uppercased()) · \(result.durationMs) ms")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    if let proto = result.meetingProtocol, !proto.speakers.isEmpty {
                        DisclosureGroup("Sprecher umbenennen (\(proto.speakers.count))", isExpanded: $showRenameSpeakers) {
                            VStack(spacing: 6) {
                                ForEach(Array(proto.speakers.enumerated()), id: \.element.id) { idx, speaker in
                                    MacLabelRenameRow(
                                        prefix: "Sprecher \(idx + 1)",
                                        currentValue: speaker.displayName,
                                        placeholder: "Name (z. B. Alexander)",
                                        onCommit: { newName in
                                            state.renameMeetingSpeaker(
                                                resultID: result.id,
                                                speakerID: speaker.id,
                                                newName: newName
                                            )
                                        }
                                    )
                                }
                            }
                            .padding(.top, 4)
                        }
                        .font(.callout)
                    }

                    if let proto = result.meetingProtocol, !proto.sections.isEmpty {
                        DisclosureGroup("Abschnitte umbenennen (\(proto.sections.count))", isExpanded: $showRenameSections) {
                            VStack(spacing: 6) {
                                ForEach(proto.sections) { section in
                                    MacLabelRenameRow(
                                        prefix: MeetingProtocol.formatTimestamp(section.startOffsetSeconds),
                                        currentValue: section.title,
                                        placeholder: "Abschnittstitel",
                                        onCommit: { newTitle in
                                            state.renameMeetingSection(
                                                resultID: result.id,
                                                sectionID: section.id,
                                                newTitle: newTitle
                                            )
                                        }
                                    )
                                }
                            }
                            .padding(.top, 4)
                        }
                        .font(.callout)
                    }

                    TextEditor(text: $transcriptDraft)
                    .focused($isTranscriptFocused)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(maxWidth: .infinity, minHeight: 140)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Erkannter Text, direkt bearbeitbar")

                    if let suggestion = state.pendingLearnedSuggestions.first {
                        HStack(spacing: 10) {
                            Text("„\(suggestion.alias)“ → „\(suggestion.canonical)“ als Regel merken?")
                                .font(.callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Merken") {
                                state.acceptLearnedSuggestion(suggestion, for: result.id)
                            }
                            .buttonStyle(.borderedProminent)
                            Button {
                                state.dismissLearnedSuggestion(suggestion, for: result.id)
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Vorschlag verwerfen")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    } else if let feedback = state.learnedRuleFeedback {
                        Text(feedback)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 12) {
                        let isCopied = copiedID == result.id || state.lastAutoCopiedID == result.id
                        let isMeeting = result.isMeetingProtocol
                        let copyLabel = isCopied ? "Kopiert" : (isMeeting ? "Markdown kopieren" : "Text kopieren")
                        if state.isAnyRecordingBusy {
                            Button(copyLabel) {
                                state.copyToPasteboard(result.text)
                                copiedID = result.id
                                let currentID = result.id
                                Task {
                                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                                    if copiedID == currentID { copiedID = nil }
                                }
                            }
                            .keyboardShortcut("c", modifiers: [.command, .shift])
                            .buttonStyle(.bordered)
                        } else {
                            Button(copyLabel) {
                                state.copyToPasteboard(result.text)
                                copiedID = result.id
                                let currentID = result.id
                                Task {
                                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                                    if copiedID == currentID { copiedID = nil }
                                }
                            }
                            .keyboardShortcut("c", modifiers: [.command, .shift])
                            .buttonStyle(.borderedProminent)
                        }

                        Button(isMeeting ? "Als Markdown sichern…" : "Als Datei sichern…") {
                            saveResult(result)
                        }
                        .keyboardShortcut("s", modifiers: .command)
                        .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func syncDraftFromSelectedResult(force: Bool) {
        guard let selected = state.selectedResult else {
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

    private func chooseAudioFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio, .mpeg4Movie, .quickTimeMovie]
        if panel.runModal() == .OK, let url = panel.url {
            state.transcribeFile(at: url)
        }
    }

    private func saveResult(_ result: TranscriptionResult) {
        let panel = NSSavePanel()
        let baseName = URL(fileURLWithPath: result.sourceName).deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = "\(baseName).\(result.preferredFileExtension)"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try result.text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                state.errorMessage = "Datei konnte nicht gesichert werden: \(error.localizedDescription)"
            }
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !state.isRecording, !state.isStartingRecording else { return false }
        let urlProviders = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !urlProviders.isEmpty else { return false }
        for provider in urlProviders {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    state.transcribeFile(at: url)
                }
            }
        }
        return true
    }
}
