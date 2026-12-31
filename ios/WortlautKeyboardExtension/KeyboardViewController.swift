import SwiftUI
import UIKit
import WortlautCore

@MainActor
@Observable
final class KeyboardModel {
    var hasFullAccess: Bool = false
    var needsGlobeKey: Bool = true
    var latestResult: KeyboardDictationResult?
    var justInsertedID: UUID?
    var statusHint: String?

    private var insertFeedbackTask: Task<Void, Never>?

    func refresh(hasFullAccess: Bool, needsGlobeKey: Bool) {
        self.hasFullAccess = hasFullAccess
        self.needsGlobeKey = needsGlobeKey

        guard hasFullAccess else {
            self.latestResult = nil
            self.statusHint = nil
            return
        }

        do {
            let bridge = try KeyboardBridge.appGroup()
            self.latestResult = try bridge.loadLatestResult()
            self.statusHint = nil
        } catch {
            self.latestResult = nil
            self.statusHint = error.localizedDescription
        }
    }

    func markInserted(_ result: KeyboardDictationResult) {
        if hasFullAccess, let bridge = try? KeyboardBridge.appGroup() {
            try? bridge.markInserted(id: result.id)
            latestResult = try? bridge.loadLatestResult()
        }
        justInsertedID = result.id
        insertFeedbackTask?.cancel()
        insertFeedbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.justInsertedID == result.id {
                self.justInsertedID = nil
            }
        }
    }

    func clearLatest() {
        guard hasFullAccess, let current = latestResult else { return }
        do {
            let bridge = try KeyboardBridge.appGroup()
            let removed = try bridge.clearLatestResult(ifMatching: current.id)
            if removed {
                latestResult = nil
                justInsertedID = nil
            } else {
                // Zwischenzeitlich liegt ein neueres Diktat vor – sofort aktualisieren statt verwerfen.
                latestResult = try bridge.loadLatestResult()
            }
        } catch {
            statusHint = error.localizedDescription
        }
    }
}

/// Offizieller UIKit-Globus-Button mit `handleInputModeList(from:with:)`,
/// damit kurzes Tippen wechselt und langes Drücken die iOS-Tastaturliste öffnet.
private struct InputModeSwitchButton: UIViewRepresentable {
    weak var controller: UIInputViewController?

    func makeUIView(context: Context) -> UIButton {
        var config = UIButton.Configuration.gray()
        config.image = UIImage(systemName: "globe")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        config.cornerStyle = .medium
        let button = UIButton(configuration: config)
        button.accessibilityLabel = "Nächste Tastatur"
        if let controller {
            button.addTarget(
                controller,
                action: #selector(UIInputViewController.handleInputModeList(from:with:)),
                for: .allTouchEvents
            )
        }
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {
        uiView.removeTarget(nil, action: nil, for: .allTouchEvents)
        if let controller {
            uiView.addTarget(
                controller,
                action: #selector(UIInputViewController.handleInputModeList(from:with:)),
                for: .allTouchEvents
            )
        }
    }
}

private struct KeyboardBarView: View {
    let model: KeyboardModel
    weak var controller: UIInputViewController?
    let onInsertText: (String) -> Void
    let onDeleteBackward: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            dictationBannerRow
            editingControlsRow
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.secondarySystemBackground))
    }

    /// Obere Zeile: zeigt das bereitgestellte Offline-Diktat aus Wortlaut (bei Vollzugriff)
    /// oder einen ruhigen Hinweis ohne die Tastatur zu blockieren.
    @ViewBuilder
    private var dictationBannerRow: some View {
        if !model.hasFullAccess {
            Text("Für Offline-Diktate aus Wortlaut erlauben Sie bitte „Vollen Zugriff“ unter Einstellungen → Tastatur → Tastaturen → Wortlaut.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        } else if let latest = model.latestResult {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(latest.isUninserted ? "Bereit aus Wortlaut" : "Zuletzt eingefügt")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(latest.isUninserted ? Color.accentColor : .secondary)
                    Text(latest.text)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                let isInserted = model.justInsertedID == latest.id
                Button {
                    onInsertText(latest.text)
                    model.markInserted(latest)
                } label: {
                    Label(
                        isInserted ? "Eingefügt" : "Einfügen",
                        systemImage: isInserted ? "checkmark" : "text.insert"
                    )
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(minWidth: 96, minHeight: 48)
                    .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel(isInserted ? "Text eingefügt" : "Wortlaut-Diktat einfügen")

                Button {
                    model.clearLatest()
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .frame(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Bereitgestelltes Diktat entfernen")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        } else {
            Text(model.statusHint ?? "Kein Diktat bereit. Nehmen Sie in der Wortlaut-App auf und tippen Sie dort auf „Für Tastatur“.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    /// Untere Zeile: jederzeit nutzbare Grundtasten (auch ohne Vollzugriff nach Apple-Richtlinie 4.4.1),
    /// alle Trefferflächen >= 48 pt für einhändige Bedienung und Dynamic Type.
    private var editingControlsRow: some View {
        HStack(spacing: 8) {
            if model.needsGlobeKey {
                InputModeSwitchButton(controller: controller)
                    .frame(width: 52, height: 52)
            }

            Button {
                onInsertText(" ")
            } label: {
                Text("Leerzeichen")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 52)
            }
            .buttonStyle(.bordered)

            Button {
                onInsertText("\n")
            } label: {
                Image(systemName: "return")
                    .font(.body.weight(.medium))
                    .frame(minWidth: 52, minHeight: 52)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Zeilenumbruch")

            Button(action: onDeleteBackward) {
                Image(systemName: "delete.left")
                    .font(.body.weight(.medium))
                    .frame(minWidth: 52, minHeight: 52)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Zeichen löschen")
        }
    }
}

@objc(KeyboardViewController)
final class KeyboardViewController: UIInputViewController {
    private let model = KeyboardModel()
    private var heightConstraint: NSLayoutConstraint?
    nonisolated(unsafe) private var hostActiveObserver: NSObjectProtocol?

    override func viewDidLoad() {
        super.viewDidLoad()

        let rootView = KeyboardBarView(
            model: model,
            controller: self,
            onInsertText: { [weak self] text in
                self?.textDocumentProxy.insertText(text)
            },
            onDeleteBackward: { [weak self] in
                self?.textDocumentProxy.deleteBackward()
            }
        )

        let host = UIHostingController(rootView: rootView)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)

        let preferredHeight = view.heightAnchor.constraint(greaterThanOrEqualToConstant: 152)
        preferredHeight.priority = .defaultHigh
        self.heightConstraint = preferredHeight

        NSLayoutConstraint.activate([
            preferredHeight,
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)

        // Aktualisiert bereitgestellte Diktate sofort nach Rückkehr aus der Wortlaut-App.
        hostActiveObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NSExtensionHostDidBecomeActive,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.model.refresh(
                    hasFullAccess: self.hasFullAccess,
                    needsGlobeKey: self.needsInputModeSwitchKey
                )
            }
        }
    }

    deinit {
        if let observer = hostActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.refresh(hasFullAccess: hasFullAccess, needsGlobeKey: needsInputModeSwitchKey)
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        model.needsGlobeKey = needsInputModeSwitchKey
    }
}
