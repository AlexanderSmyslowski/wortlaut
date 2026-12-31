import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WortlautCore

@MainActor
@Observable
final class ShareExtensionModel {
    enum Phase {
        case importing
        case ready(count: Int, failedCount: Int, firstError: String?)
        case failed(String)
    }

    var phase: Phase = .importing
}

private struct ShareSheetView: View {
    let model: ShareExtensionModel
    let onFinish: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Spacer(minLength: 12)

                switch model.phase {
                case .importing:
                    ProgressView()
                        .controlSize(.large)
                    Text("Aufnahme wird an Wortlaut übergeben …")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text("Die Datei bleibt vollständig offline auf Ihrem iPhone.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                case .ready(let count, let failedCount, let firstError):
                    Image(systemName: failedCount > 0 ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(failedCount > 0 ? Color.orange : Color.accentColor)
                        .accessibilityHidden(true)
                    Text(count == 1
                         ? "1 Aufnahme übernommen"
                         : "\(count) Aufnahmen übernommen")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    if failedCount > 0 {
                        Text(failedCount == 1
                             ? "1 weitere Datei konnte nicht übernommen werden\(firstError.map { ": \($0)" } ?? ".")"
                             : "\(failedCount) weitere Dateien konnten nicht übernommen werden\(firstError.map { ": \($0)" } ?? ".")")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                    Text("Öffnen Sie Wortlaut, um die Offline-Transkription sofort zu starten.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                case .failed(let message):
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                    Text("Übernahme nicht möglich")
                        .font(.headline)
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Spacer(minLength: 12)

                Button(action: onFinish) {
                    Text(isImporting ? "Abbrechen" : "Fertig")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(20)
            .navigationTitle("Wortlaut")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var isImporting: Bool {
        if case .importing = model.phase { return true }
        return false
    }
}

private final class ShareImportSession: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var progresses: [Progress] = []
    private var stagedItems: [(stagingURL: URL, finalName: String)] = []
    private var failedCount = 0
    private var firstError: String?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func register(progress: Progress) {
        lock.lock()
        if cancelled {
            lock.unlock()
            progress.cancel()
            return
        }
        progresses.append(progress)
        lock.unlock()
    }

    /// Speichert eine versteckte Staging-Datei. Falls bereits abgebrochen, wird sie sofort entfernt.
    func recordStaged(stagingURL: URL, finalName: String, inbox: SharedInbox) {
        lock.lock()
        let alreadyCancelled = cancelled
        if !alreadyCancelled {
            stagedItems.append((stagingURL, finalName))
        }
        lock.unlock()
        if alreadyCancelled {
            inbox.removeItem(at: stagingURL)
        }
    }

    func recordError(_ message: String) {
        lock.lock()
        if !cancelled {
            failedCount += 1
            if firstError == nil { firstError = message }
        }
        lock.unlock()
    }

    /// Bricht alle laufenden Ladevorgänge ab und entfernt alle versteckten Staging-Dateien.
    func cancelAndCleanup(inbox: SharedInbox) {
        lock.lock()
        cancelled = true
        let activeProgresses = progresses
        let itemsToDelete = stagedItems
        progresses.removeAll()
        stagedItems.removeAll()
        lock.unlock()

        for progress in activeProgresses {
            progress.cancel()
        }
        for item in itemsToDelete {
            inbox.removeItem(at: item.stagingURL)
        }
    }

    /// Gibt alle erfolgreich gestageten Dateien erst nach Abschluss atomar frei, sofern kein Abbruch erfolgte.
    func commitIfNotCancelled(inbox: SharedInbox) -> (committed: Int, failed: Int, firstError: String?)? {
        lock.lock()
        guard !cancelled else {
            let leftover = stagedItems
            stagedItems.removeAll()
            lock.unlock()
            for item in leftover {
                inbox.removeItem(at: item.stagingURL)
            }
            return nil
        }
        let items = stagedItems
        stagedItems.removeAll()
        var failures = failedCount
        var err = firstError
        lock.unlock()

        var committed = 0
        for item in items {
            do {
                _ = try inbox.commitStagedFile(stagingURL: item.stagingURL, finalName: item.finalName)
                committed += 1
            } catch {
                inbox.removeItem(at: item.stagingURL)
                failures += 1
                if err == nil { err = error.localizedDescription }
            }
        }
        return (committed, failures, err)
    }
}

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let model = ShareExtensionModel()
    private var hasStartedImport = false
    private var activeSession: ShareImportSession?
    private var activeInbox: SharedInbox?

    private static let candidateTypeIdentifiers: [String] = [
        UTType.audio.identifier,
        UTType.mpeg4Movie.identifier,
        UTType.movie.identifier,
        UTType.fileURL.identifier,
    ]

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let rootView = ShareSheetView(model: model) { [weak self] in
            self?.handleFinishAction()
        }
        let host = UIHostingController(rootView: rootView)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasStartedImport else { return }
        hasStartedImport = true
        importAttachments()
    }

    private func handleFinishAction() {
        if case .importing = model.phase {
            if let session = activeSession, let inbox = activeInbox {
                session.cancelAndCleanup(inbox: inbox)
            }
            activeSession = nil
            extensionContext?.cancelRequest(withError: NSError(
                domain: NSCocoaErrorDomain,
                code: NSUserCancelledError
            ))
            return
        }
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    private func importAttachments() {
        let inbox: SharedInbox
        do {
            inbox = try SharedInbox.appGroup()
        } catch {
            model.phase = .failed(error.localizedDescription)
            return
        }
        activeInbox = inbox

        let inputItems = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        var providers: [(NSItemProvider, String)] = []
        for item in inputItems {
            for provider in item.attachments ?? [] {
                if let matchedType = Self.candidateTypeIdentifiers.first(where: {
                    provider.hasItemConformingToTypeIdentifier($0)
                }) {
                    providers.append((provider, matchedType))
                }
            }
        }

        guard !providers.isEmpty else {
            model.phase = .failed("Es wurde keine unterstützte Audiodatei gefunden.")
            return
        }

        let session = ShareImportSession()
        activeSession = session
        let group = DispatchGroup()

        for (provider, typeID) in providers {
            group.enter()
            let preferredName = provider.suggestedName

            if typeID == UTType.fileURL.identifier {
                provider.loadItem(forTypeIdentifier: typeID, options: nil) { item, error in
                    defer { group.leave() }
                    guard !session.isCancelled else { return }
                    if let error {
                        session.recordError(error.localizedDescription)
                        return
                    }
                    let fileURL: URL?
                    if let url = item as? URL {
                        fileURL = url
                    } else if let data = item as? Data {
                        fileURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        fileURL = nil
                    }
                    guard let fileURL, fileURL.isFileURL else {
                        session.recordError("Ungültige Dateireferenz.")
                        return
                    }
                    let didAccess = fileURL.startAccessingSecurityScopedResource()
                    defer {
                        if didAccess { fileURL.stopAccessingSecurityScopedResource() }
                    }
                    do {
                        let staged = try inbox.stageHiddenCopy(from: fileURL, preferredName: preferredName)
                        session.recordStaged(stagingURL: staged.stagingURL, finalName: staged.finalName, inbox: inbox)
                    } catch {
                        session.recordError(error.localizedDescription)
                    }
                }
            } else {
                // loadFileRepresentation streamt direkt über das Dateisystem (schont das Share-Extension-RAM-Limit).
                // Versteckte Staging-Kopie erfolgt synchron im Callback; Freigabe erst nach Abschluss aller Dateien.
                let progress = provider.loadFileRepresentation(forTypeIdentifier: typeID) { url, error in
                    defer { group.leave() }
                    guard !session.isCancelled else { return }
                    if let error {
                        session.recordError(error.localizedDescription)
                        return
                    }
                    guard let url else {
                        session.recordError("Audiodatei konnte nicht bereitgestellt werden.")
                        return
                    }
                    do {
                        let staged = try inbox.stageHiddenCopy(from: url, preferredName: preferredName)
                        session.recordStaged(stagingURL: staged.stagingURL, finalName: staged.finalName, inbox: inbox)
                    } catch {
                        session.recordError(error.localizedDescription)
                    }
                }
                session.register(progress: progress)
            }
        }

        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            self.activeSession = nil
            guard let summary = session.commitIfNotCancelled(inbox: inbox) else {
                return
            }
            if summary.committed > 0 {
                self.model.phase = .ready(
                    count: summary.committed,
                    failedCount: summary.failed,
                    firstError: summary.firstError
                )
            } else {
                self.model.phase = .failed(summary.firstError ?? "Audiodatei konnte nicht übernommen werden.")
            }
        }
    }
}
