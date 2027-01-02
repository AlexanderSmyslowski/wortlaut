import AppKit
import SwiftUI
import WortlautCore

struct IntegrationView: View {
    @Bindable var state: AppState
    @State private var copiedEndpoint = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Integration")
                .font(.title2.weight(.semibold))

            // 1. Lokale API für andere Mac-Apps (T3 Code, Raycast, Skripte)
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Lokale Transkriptions-API aktivieren (nur dieser Mac)", isOn: Binding(
                    get: { state.apiEnabled },
                    set: { state.setAPIEnabled($0) }
                ))
                .font(.headline)

                HStack(spacing: 12) {
                    Text(state.apiEndpointURLString)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)

                    Button(copiedEndpoint ? "Kopiert" : "Adresse kopieren") {
                        state.copyToPasteboard(state.apiEndpointURLString)
                        copiedEndpoint = true
                        Task {
                            try? await Task.sleep(nanoseconds: 1_800_000_000)
                            copiedEndpoint = false
                        }
                    }
                    .buttonStyle(.bordered)
                }

                if let err = state.apiStatusError {
                    Text(err)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }

            Divider()

            // 2. Eingangsordner (iCloud Drive / lokal für iPhone-Sprachmemos)
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Eingangsordner automatisch transkribieren", isOn: Binding(
                    get: { state.watchEnabled },
                    set: { state.setWatchEnabled($0) }
                ))
                .font(.headline)

                HStack(spacing: 12) {
                    Text(state.watchFolderPath.isEmpty ? "Kein Ordner gewählt" : state.watchFolderPath)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer()

                    if state.isICloudDriveAvailable {
                        Button("iCloud-Eingang verwenden") {
                            state.useICloudInboxFolder()
                        }
                        .buttonStyle(.bordered)
                    }

                    Button("Ordner wählen…") {
                        chooseWatchFolder()
                    }
                    .buttonStyle(.bordered)
                }

                if let err = state.watchStatusError {
                    Text(err)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }

            Divider()

            // 3. Lokaler Offline-Motor
            VStack(alignment: .leading, spacing: 10) {
                Text("Offline-Motor")
                    .font(.headline)

                Picker("Engine", selection: Binding(
                    get: { state.engineBackend },
                    set: { state.setEngineBackend($0) }
                )) {
                    ForEach(AppState.EngineBackend.allCases) { backend in
                        Text(backend.label).tag(backend)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 380, alignment: .leading)
                .disabled(state.isAnyRecordingBusy || state.isTranscribing)

                if state.engineBackend == .appleOnDevice {
                    Text("Status: \(state.appleSpeechStatusLabel)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("Nutzt Apples lokale On-Device-Spracherkennung ohne Zusatzprogramme. Optional können Sie oben auf whisper.blood oder transcribe.blood wechseln.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    if state.engineBackend == .transcribeBlood {
                        Picker("Modell", selection: Binding(
                            get: { state.transcribeModelPreset },
                            set: { state.setTranscribeModelPreset($0) }
                        )) {
                            ForEach(TranscribeBloodModelPreset.allCases) { preset in
                                Text(preset.label).tag(preset)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: 380, alignment: .leading)
                        .disabled(state.isAnyRecordingBusy || state.isTranscribing)

                        Text("Installation: brew install chocochu/tap/transcribe-blood && transcribe models pull \(state.transcribeModelPreset.rawValue)")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                    }

                    if let binaryURL = state.activeBinaryURL {
                        Text("Programm: \(binaryURL.path)")
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if let modelURL = state.activeModelURL {
                        Text("Modell: \(modelURL.path)")
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Wörterbuch: \(state.vocabularyURL.path)")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: 920, maxHeight: .infinity, alignment: .topLeading)
    }

    private func chooseWatchFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            state.setWatchFolder(url)
        }
    }
}
