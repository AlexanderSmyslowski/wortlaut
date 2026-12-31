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
            VStack(alignment: .leading, spacing: 6) {
                Text("Offline-Motor")
                    .font(.headline)
                Text("Programm: \(state.engine.binaryURL.path)")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                Text("Modell: \(state.engine.modelURL.path)")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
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
