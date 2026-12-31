import AppKit
import SwiftUI

@MainActor
final class WortlautAppDelegate: NSObject, NSApplicationDelegate {
    weak var state: AppState?
    private var replied = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Auch bei Start über `swift run WortlautMac` ohne .app-Bundle regulär im Vordergrund öffnen.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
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
                .frame(minWidth: 760, minHeight: 520)
                .onAppear {
                    appDelegate.state = state
                    if let argPath = CommandLine.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }),
                       FileManager.default.fileExists(atPath: argPath) {
                        state.transcribeFile(at: URL(fileURLWithPath: argPath))
                    }
                }
        }
        .defaultSize(width: 880, height: 600)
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
