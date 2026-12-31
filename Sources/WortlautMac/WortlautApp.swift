import AppKit
import SwiftUI

@MainActor
final class WortlautAppDelegate: NSObject, NSApplicationDelegate {
    weak var state: AppState?
    private var pendingOpenURLs: [URL] = []
    private var consumedLaunchArgs = false
    private var replied = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Auch bei Start über `swift run WortlautMac` ohne .app-Bundle regulär im Vordergrund öffnen.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter { $0.isFileURL }
        guard !files.isEmpty else { return }
        if let state {
            state.selectedSection = .transcribe
            state.enqueueFiles(files)
            NSApp.activate()
        } else {
            pendingOpenURLs.append(contentsOf: files)
        }
    }

    func handleInitialLaunch(into state: AppState) {
        if !pendingOpenURLs.isEmpty {
            let queued = pendingOpenURLs
            pendingOpenURLs.removeAll()
            state.selectedSection = .transcribe
            state.enqueueFiles(queued)
        }

        guard !consumedLaunchArgs else { return }
        consumedLaunchArgs = true
        let argFiles = CommandLine.arguments
            .dropFirst()
            .filter { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
        if !argFiles.isEmpty {
            state.selectedSection = .transcribe
            state.enqueueFiles(argFiles)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let state else { return .terminateNow }
        replied = false

        let replyOnce: @MainActor () -> Void = { [weak self, weak sender] in
            guard let self, !self.replied else { return }
            self.replied = true
            sender?.reply(toApplicationShouldTerminate: true)
        }

        Task { @MainActor in
            await state.shutdownAndWait()
            replyOnce()
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            replyOnce()
        }
        return .terminateLater
    }
}

@main
struct WortlautApp: App {
    @NSApplicationDelegateAdaptor(WortlautAppDelegate.self) private var appDelegate
    @State private var state = AppState()

    var body: some Scene {
        Window("Wortlaut", id: "main") {
            RootView(state: state)
                .frame(minWidth: 760, minHeight: 540)
                .onAppear {
                    appDelegate.state = state
                    appDelegate.handleInitialLaunch(into: state)
                }
        }
        .defaultSize(width: 880, height: 620)

        MenuBarExtra("Wortlaut", systemImage: state.isRecording ? "record.circle" : "waveform") {
            MenuBarContent(state: state)
        }
    }
}

struct MenuBarContent: View {
    @Bindable var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(state.isRecording ? "Aufnahme beenden (\(state.formattedRecordingDuration))" : "Aufnahme starten") {
            state.toggleRecording()
        }
        .disabled(state.isTranscribing || state.isStartingRecording)

        if state.isRecording || state.isStartingRecording {
            Button("Aufnahme abbrechen") {
                state.cancelRecording()
            }
        }

        Button("Wortlaut öffnen") {
            openWindow(id: "main")
            NSApp.activate()
        }

        Divider()

        Toggle("Lokale API (127.0.0.1)", isOn: Binding(
            get: { state.apiEnabled },
            set: { state.setAPIEnabled($0) }
        ))

        Toggle("Eingangsordner überwachen", isOn: Binding(
            get: { state.watchEnabled },
            set: { state.setWatchEnabled($0) }
        ))
        .disabled(state.watchFolderPath.isEmpty && !state.watchEnabled)

        Divider()

        Button("Wortlaut beenden") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

struct RootView: View {
    @Bindable var state: AppState

    var body: some View {
        NavigationSplitView {
            List(AppState.Section.allCases, selection: $state.selectedSection) { section in
                Label(section.rawValue, systemImage: section.symbol)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 220)
        } detail: {
            Group {
                switch state.selectedSection {
                case .transcribe:
                    TranscribeView(state: state)
                case .vocabulary:
                    VocabularyView(state: state)
                case .integration:
                    IntegrationView(state: state)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
