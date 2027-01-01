import UIKit
import WortlautCore

private final class AudioClickInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

/// Vollwertige deutsche UIKit-QWERTZ-Tastatur mit oberer Wortlaut-Leiste (bis zu 3 freigegebene Offline-Diktate).
/// Funktioniert vollständig OHNE „Vollen Zugriff“ (`RequestsOpenAccess = false`):
/// liest die App Group rein lesend, startet keine fremden Apps (Apple-Richtlinie 4.4.1) und bleibt speicherschonend in reinem UIKit.
@objc(KeyboardViewController)
final class KeyboardViewController: UIInputViewController {

    private enum KeyboardPage: Equatable {
        case letters
        case numbers
        case symbols
    }

    private enum ShiftState: Equatable {
        case lowercase
        case uppercase
        case capsLock
    }

    private enum KeyKind {
        case character(String)
        case shift
        case backspace
        case modeSwitch(title: String, target: KeyboardPage)
        case globe
        case space
        case returnKey
    }

    // MARK: - Tastatur-Layout (Deutsch QWERTZ inkl. Ä/Ö/Ü & ß)

    private static let letterRow1 = ["q", "w", "e", "r", "t", "z", "u", "i", "o", "p", "ü"]
    private static let letterRow2 = ["a", "s", "d", "f", "g", "h", "j", "k", "l", "ö", "ä"]
    private static let letterRow3 = ["y", "x", "c", "v", "b", "n", "m"]

    private static let numberRow1 = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
    private static let numberRow2 = ["-", "/", ":", ";", "(", ")", "€", "&", "@", "\""]
    private static let numberRow3 = [".", ",", "?", "!", "'", "ß"]

    private static let symbolRow1 = ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="]
    private static let symbolRow2 = ["_", "\\", "|", "~", "<", ">", "$", "£", "¥", "•"]
    private static let symbolRow3 = [".", ",", "?", "!", "'", "\""]

    // MARK: - Zustand

    private var page: KeyboardPage = .letters
    private var shiftState: ShiftState = .uppercase
    private var recentDictations: [KeyboardDictationResult] = []
    private var justInsertedID: UUID?
    private var insertFeedbackTask: Task<Void, Never>?

    private var lastShiftTapTime: TimeInterval = 0
    private var lastSpaceTapTime: TimeInterval = 0
    private var didTriggerLongPressS = false

    private var backspaceGeneration: UInt64 = 0
    private var backspaceDelayTimer: Timer?
    private var backspaceRepeatTimer: Timer?

    // MARK: - UIKit-Views

    private let rootStack = UIStackView()
    private let dictationBarContainer = UIView()
    private let dictationStack = UIStackView()
    private let rowsStack = UIStackView()
    private let keyPopupLabel = UILabel()

    private var characterButtons: [(button: UIButton, baseChar: String)] = []
    private var shiftButton: UIButton?
    private var returnButton: UIButton?
    private var currentNeedsGlobeKey: Bool = true

    nonisolated(unsafe) private var hostActiveObserver: NSObjectProtocol?

    // MARK: - Lifecycle

    override func loadView() {
        self.inputView = AudioClickInputView(frame: .zero, inputViewStyle: .keyboard)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        currentNeedsGlobeKey = needsInputModeSwitchKey
        setupContainerViews()
        rebuildKeyboardGrid()
        refreshDictations()
        updateAutoCapitalization()

        hostActiveObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NSExtensionHostDidBecomeActive,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshDictations()
                self?.updateAutoCapitalization()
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
        if currentNeedsGlobeKey != needsInputModeSwitchKey {
            currentNeedsGlobeKey = needsInputModeSwitchKey
            rebuildKeyboardGrid()
        }
        refreshDictations()
        updateReturnKeyLabel()
        updateAutoCapitalization()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopBackspaceRepeat()
        hideKeyPopup()
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        if currentNeedsGlobeKey != needsInputModeSwitchKey {
            currentNeedsGlobeKey = needsInputModeSwitchKey
            rebuildKeyboardGrid()
        }
        updateReturnKeyLabel()
        if page == .letters && shiftState != .capsLock {
            updateAutoCapitalization()
        }
    }

    // MARK: - Aufbau

    private func setupContainerViews() {
        view.backgroundColor = Self.keyboardBackgroundColor

        rootStack.axis = .vertical
        rootStack.spacing = 6
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootStack)

        // Obere Wortlaut-Leiste (46 pt) für bis zu 3 freigegebene Offline-Diktate
        dictationBarContainer.translatesAutoresizingMaskIntoConstraints = false
        dictationBarContainer.heightAnchor.constraint(equalToConstant: 46).isActive = true

        dictationStack.axis = .horizontal
        dictationStack.spacing = 6
        dictationStack.distribution = .fillEqually
        dictationStack.translatesAutoresizingMaskIntoConstraints = false
        dictationBarContainer.addSubview(dictationStack)

        NSLayoutConstraint.activate([
            dictationStack.topAnchor.constraint(equalTo: dictationBarContainer.topAnchor, constant: 4),
            dictationStack.bottomAnchor.constraint(equalTo: dictationBarContainer.bottomAnchor, constant: -2),
            dictationStack.leadingAnchor.constraint(equalTo: dictationBarContainer.leadingAnchor, constant: 4),
            dictationStack.trailingAnchor.constraint(equalTo: dictationBarContainer.trailingAnchor, constant: -4),
        ])

        rowsStack.axis = .vertical
        rowsStack.spacing = 9
        rowsStack.distribution = .fillEqually
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        rootStack.addArrangedSubview(dictationBarContainer)
        rootStack.addArrangedSubview(rowsStack)

        let heightConstraint = view.heightAnchor.constraint(equalToConstant: 266)
        heightConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            heightConstraint,
            rootStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 2),
            rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 3),
            rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -3),
            rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
        ])

        // Wiederverwendbares Key-Popup innerhalb der Tastaturfläche
        keyPopupLabel.isHidden = true
        keyPopupLabel.textAlignment = .center
        keyPopupLabel.font = .systemFont(ofSize: 28, weight: .regular)
        keyPopupLabel.textColor = .label
        keyPopupLabel.backgroundColor = Self.keyBackgroundColor
        keyPopupLabel.layer.cornerRadius = 8
        keyPopupLabel.layer.masksToBounds = false
        keyPopupLabel.layer.shadowColor = UIColor.black.cgColor
        keyPopupLabel.layer.shadowOpacity = 0.24
        keyPopupLabel.layer.shadowRadius = 4
        keyPopupLabel.layer.shadowOffset = CGSize(width: 0, height: 2)
        keyPopupLabel.isUserInteractionEnabled = false
        view.addSubview(keyPopupLabel)
    }

    // MARK: - Obere Wortlaut-Diktat-Leiste (rein lesend aus App Group)

    private func refreshDictations() {
        do {
            let bridge = try KeyboardBridge.appGroup(createIfMissing: false)
            recentDictations = try bridge.loadRecentResults()
        } catch {
            recentDictations = []
        }
        renderDictationBar()
    }

    private func renderDictationBar() {
        for sub in dictationStack.arrangedSubviews {
            dictationStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        guard !recentDictations.isEmpty else {
            let hint = UILabel()
            hint.text = "Diktat über Aktionstaste oder Wortlaut starten"
            hint.font = .preferredFont(forTextStyle: .footnote)
            hint.adjustsFontForContentSizeCategory = true
            hint.textColor = .secondaryLabel
            hint.textAlignment = .center
            hint.numberOfLines = 1
            hint.lineBreakMode = .byTruncatingTail
            hint.backgroundColor = Self.specialKeyBackgroundColor.withAlphaComponent(0.55)
            hint.layer.cornerRadius = 8
            hint.layer.masksToBounds = true
            dictationStack.addArrangedSubview(hint)
            return
        }

        for (index, item) in recentDictations.prefix(KeyboardBridge.maxStoredResults).enumerated() {
            let button = UIButton(type: .system)
            var config = UIButton.Configuration.filled()
            let isJustInserted = (justInsertedID == item.id)
            config.baseBackgroundColor = isJustInserted
                ? UIColor.systemGreen.withAlphaComponent(0.22)
                : (index == 0 ? UIColor.tintColor.withAlphaComponent(0.16) : Self.keyBackgroundColor)
            config.baseForegroundColor = isJustInserted ? .systemGreen : .label
            config.cornerStyle = .medium
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)

            let preview = isJustInserted ? "✓ Eingefügt" : item.text.replacingOccurrences(of: "\n", with: " ")
            var titleAttr = AttributedString(preview)
            titleAttr.font = .systemFont(ofSize: 13, weight: index == 0 ? .semibold : .regular)
            config.attributedTitle = titleAttr

            button.configuration = config
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.titleLabel?.numberOfLines = 1
            button.accessibilityLabel = "Wortlaut-Diktat einfügen: \(item.text)"
            button.addAction(UIAction { [weak self] _ in
                self?.insertDictation(item)
            }, for: .touchUpInside)
            dictationStack.addArrangedSubview(button)
        }
    }

    private func insertDictation(_ item: KeyboardDictationResult) {
        // Vor jedem Einfügen erneut aus der App Group prüfen, damit gelöschte oder veraltete Diktate niemals eingefügt werden.
        do {
            let bridge = try KeyboardBridge.appGroup(createIfMissing: false)
            recentDictations = try bridge.loadRecentResults()
        } catch {
            recentDictations = []
            renderDictationBar()
            return
        }
        guard let verified = recentDictations.first(where: { $0.id == item.id }) else {
            renderDictationBar()
            return
        }

        UIDevice.current.playInputClick()
        textDocumentProxy.insertText(verified.text)
        justInsertedID = verified.id
        renderDictationBar()
        updateAutoCapitalization()

        insertFeedbackTask?.cancel()
        insertFeedbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.justInsertedID == verified.id {
                self.justInsertedID = nil
                self.renderDictationBar()
            }
        }
    }

    // MARK: - Tastatur-Raster aufbauen

    private func rebuildKeyboardGrid() {
        stopBackspaceRepeat()
        hideKeyPopup()
        characterButtons.removeAll()
        shiftButton = nil
        returnButton = nil

        for sub in rowsStack.arrangedSubviews {
            rowsStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        let row1Chars: [String]
        let row2Chars: [String]
        let row3Chars: [String]
        switch page {
        case .letters:
            row1Chars = Self.letterRow1
            row2Chars = Self.letterRow2
            row3Chars = Self.letterRow3
        case .numbers:
            row1Chars = Self.numberRow1
            row2Chars = Self.numberRow2
            row3Chars = Self.numberRow3
        case .symbols:
            row1Chars = Self.symbolRow1
            row2Chars = Self.symbolRow2
            row3Chars = Self.symbolRow3
        }

        rowsStack.addArrangedSubview(makeEqualCharacterRow(row1Chars))
        rowsStack.addArrangedSubview(makeEqualCharacterRow(row2Chars))
        rowsStack.addArrangedSubview(makeRow3(middleChars: row3Chars))
        rowsStack.addArrangedSubview(makeBottomRow())

        refreshShiftAppearance()
        updateReturnKeyLabel()
    }

    private func makeEqualCharacterRow(_ chars: [String]) -> UIStackView {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 4
        stack.distribution = .fillEqually
        for ch in chars {
            stack.addArrangedSubview(makeKeyButton(kind: .character(ch)))
        }
        return stack
    }

    private func makeRow3(middleChars: [String]) -> UIView {
        let container = UIStackView()
        container.axis = .horizontal
        container.spacing = 6
        container.distribution = .fill

        let leftKey: UIButton
        switch page {
        case .letters:
            leftKey = makeKeyButton(kind: .shift)
            shiftButton = leftKey
        case .numbers:
            leftKey = makeKeyButton(kind: .modeSwitch(title: "#+=", target: .symbols))
        case .symbols:
            leftKey = makeKeyButton(kind: .modeSwitch(title: "123", target: .numbers))
        }

        let middleStack = UIStackView()
        middleStack.axis = .horizontal
        middleStack.spacing = 4
        middleStack.distribution = .fillEqually
        for ch in middleChars {
            middleStack.addArrangedSubview(makeKeyButton(kind: .character(ch)))
        }

        let backspaceKey = makeKeyButton(kind: .backspace)

        leftKey.widthAnchor.constraint(equalToConstant: 44).isActive = true
        backspaceKey.widthAnchor.constraint(equalToConstant: 44).isActive = true

        container.addArrangedSubview(leftKey)
        container.addArrangedSubview(middleStack)
        container.addArrangedSubview(backspaceKey)
        return container
    }

    private func makeBottomRow() -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 6
        row.distribution = .fill

        let modeButton: UIButton
        if page == .letters {
            modeButton = makeKeyButton(kind: .modeSwitch(title: "123", target: .numbers))
        } else {
            modeButton = makeKeyButton(kind: .modeSwitch(title: "ABC", target: .letters))
        }
        modeButton.widthAnchor.constraint(equalToConstant: 48).isActive = true
        row.addArrangedSubview(modeButton)

        if needsInputModeSwitchKey {
            let globe = makeKeyButton(kind: .globe)
            globe.widthAnchor.constraint(equalToConstant: 44).isActive = true
            row.addArrangedSubview(globe)
        }

        let space = makeKeyButton(kind: .space)
        space.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(space)

        let ret = makeKeyButton(kind: .returnKey)
        ret.widthAnchor.constraint(equalToConstant: 86).isActive = true
        returnButton = ret
        row.addArrangedSubview(ret)

        return row
    }

    private func makeKeyButton(kind: KeyKind) -> UIButton {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.layer.cornerRadius = 6
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.22
        button.layer.shadowRadius = 0.5
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        button.accessibilityTraits = .keyboardKey

        switch kind {
        case .character(let base):
            button.backgroundColor = Self.keyBackgroundColor
            button.setTitleColor(.label, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: page == .letters ? 21 : 19, weight: .regular)
            button.setTitle(displayTitle(for: base), for: .normal)
            button.accessibilityLabel = base
            characterButtons.append((button, base))

            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, let button else { return }
                if base == "s" {
                    self.didTriggerLongPressS = false
                }
                self.showKeyPopup(for: button, text: self.displayTitle(for: base))
            }, for: .touchDown)

            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.hideKeyPopup()
                if base == "s" && self.didTriggerLongPressS {
                    self.didTriggerLongPressS = false
                    return
                }
                self.handleCharacterTap(base)
            }, for: .touchUpInside)

            button.addAction(UIAction { [weak self] _ in
                self?.hideKeyPopup()
            }, for: [.touchUpOutside, .touchCancel, .touchDragExit])

            // Gedrückthalten auf „s“ fügt „ß“ ein (zusätzlich zur direkten „ß“-Taste in der 123-Ebene).
            if base == "s" {
                let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPressS(_:)))
                lp.minimumPressDuration = 0.35
                button.addGestureRecognizer(lp)
            }

        case .shift:
            button.backgroundColor = Self.specialKeyBackgroundColor
            button.tintColor = .label
            button.accessibilityLabel = "Umschalttaste"
            button.addAction(UIAction { [weak self] _ in
                self?.handleShiftTap()
            }, for: .touchUpInside)

        case .backspace:
            button.backgroundColor = Self.specialKeyBackgroundColor
            button.tintColor = .label
            button.setImage(UIImage(systemName: "delete.left"), for: .normal)
            button.accessibilityLabel = "Zeichen löschen"
            button.addAction(UIAction { [weak self] _ in
                self?.startBackspaceRepeat()
            }, for: .touchDown)
            button.addAction(UIAction { [weak self] _ in
                self?.stopBackspaceRepeat()
            }, for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])

        case .modeSwitch(let title, let target):
            button.backgroundColor = Self.specialKeyBackgroundColor
            button.setTitleColor(.label, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
            button.setTitle(title, for: .normal)
            button.accessibilityLabel = title == "ABC" ? "Buchstaben" : "Zahlen und Zeichen"
            button.addAction(UIAction { [weak self] _ in
                UIDevice.current.playInputClick()
                self?.page = target
                self?.rebuildKeyboardGrid()
            }, for: .touchUpInside)

        case .globe:
            button.backgroundColor = Self.specialKeyBackgroundColor
            button.tintColor = .label
            button.setImage(UIImage(systemName: "globe"), for: .normal)
            button.accessibilityLabel = "Nächste Tastatur"
            button.addTarget(
                self,
                action: #selector(UIInputViewController.handleInputModeList(from:with:)),
                for: .allTouchEvents
            )

        case .space:
            button.backgroundColor = Self.keyBackgroundColor
            button.setTitleColor(.label, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 15, weight: .regular)
            button.setTitle("Leerzeichen", for: .normal)
            button.accessibilityLabel = "Leerzeichen"
            button.addAction(UIAction { [weak self] _ in
                self?.handleSpaceTap()
            }, for: .touchUpInside)

        case .returnKey:
            button.backgroundColor = Self.specialKeyBackgroundColor
            button.setTitleColor(.label, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
            button.accessibilityLabel = "Eingabe"
            button.addAction(UIAction { [weak self] _ in
                UIDevice.current.playInputClick()
                self?.textDocumentProxy.insertText("\n")
                self?.updateAutoCapitalization()
            }, for: .touchUpInside)
        }

        return button
    }

    // MARK: - Tasten-Aktionen

    private func displayTitle(for base: String) -> String {
        guard page == .letters else { return base }
        switch shiftState {
        case .lowercase: return base.lowercased()
        case .uppercase, .capsLock: return base.uppercased()
        }
    }

    private func handleCharacterTap(_ base: String) {
        UIDevice.current.playInputClick()
        let output = displayTitle(for: base)
        textDocumentProxy.insertText(output)

        if page == .letters && shiftState == .uppercase {
            shiftState = .lowercase
            refreshShiftAppearance()
        }
    }

    @objc private func handleLongPressS(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, let button = recognizer.view as? UIButton else { return }
        didTriggerLongPressS = true
        showKeyPopup(for: button, text: "ß")
        UIDevice.current.playInputClick()
        textDocumentProxy.insertText("ß")
        if shiftState == .uppercase {
            shiftState = .lowercase
            refreshShiftAppearance()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            self?.hideKeyPopup()
        }
    }

    private func handleShiftTap() {
        UIDevice.current.playInputClick()
        let now = Date().timeIntervalSinceReferenceDate
        let isDoubleTap = (now - lastShiftTapTime) < 0.35
        lastShiftTapTime = now

        switch shiftState {
        case .lowercase:
            shiftState = .uppercase
        case .uppercase:
            shiftState = isDoubleTap ? .capsLock : .lowercase
        case .capsLock:
            shiftState = .lowercase
        }
        refreshShiftAppearance()
    }

    private func handleSpaceTap() {
        UIDevice.current.playInputClick()
        let now = Date().timeIntervalSinceReferenceDate
        let isDoubleTap = (now - lastSpaceTapTime) < 0.35
        lastSpaceTapTime = now

        if isDoubleTap,
           let before = textDocumentProxy.documentContextBeforeInput,
           before.hasSuffix(" "),
           let prevChar = before.dropLast().last,
           prevChar.isLetter || prevChar.isNumber {
            textDocumentProxy.deleteBackward()
            textDocumentProxy.insertText(". ")
            updateAutoCapitalization()
            return
        }

        textDocumentProxy.insertText(" ")
        if page != .letters {
            page = .letters
            rebuildKeyboardGrid()
        }
        updateAutoCapitalization()
    }

    private func startBackspaceRepeat() {
        stopBackspaceRepeat()
        backspaceGeneration &+= 1
        let gen = backspaceGeneration
        UIDevice.current.playInputClick()
        textDocumentProxy.deleteBackward()
        updateAutoCapitalization()

        backspaceDelayTimer = Timer.scheduledTimer(withTimeInterval: 0.38, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.backspaceGeneration == gen else { return }
                self.backspaceRepeatTimer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.backspaceGeneration == gen else { return }
                        self.textDocumentProxy.deleteBackward()
                    }
                }
            }
        }
    }

    private func stopBackspaceRepeat() {
        backspaceGeneration &+= 1
        backspaceDelayTimer?.invalidate()
        backspaceDelayTimer = nil
        backspaceRepeatTimer?.invalidate()
        backspaceRepeatTimer = nil
    }

    // MARK: - Auto-Großschreibung, Return-Taste & Key-Popup

    private func updateAutoCapitalization() {
        guard page == .letters, shiftState != .capsLock else { return }
        let capType = textDocumentProxy.autocapitalizationType ?? .sentences
        switch capType {
        case .none:
            shiftState = .lowercase
        case .allCharacters:
            shiftState = .uppercase
        case .words:
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            shiftState = (before.isEmpty || before.last?.isWhitespace == true) ? .uppercase : .lowercase
        case .sentences:
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || before.hasSuffix("\n") {
                shiftState = .uppercase
            } else if before.hasSuffix(" "), let lastPunct = trimmed.last, ".!?".contains(lastPunct) {
                shiftState = .uppercase
            } else {
                shiftState = .lowercase
            }
        @unknown default:
            shiftState = .lowercase
        }
        refreshShiftAppearance()
    }

    private func refreshShiftAppearance() {
        guard page == .letters else { return }
        for (button, base) in characterButtons {
            button.setTitle(displayTitle(for: base), for: .normal)
        }
        guard let shiftButton else { return }
        switch shiftState {
        case .lowercase:
            shiftButton.setImage(UIImage(systemName: "shift"), for: .normal)
            shiftButton.backgroundColor = Self.specialKeyBackgroundColor
            shiftButton.tintColor = .label
        case .uppercase:
            shiftButton.setImage(UIImage(systemName: "shift.fill"), for: .normal)
            shiftButton.backgroundColor = Self.keyBackgroundColor
            shiftButton.tintColor = .label
        case .capsLock:
            shiftButton.setImage(UIImage(systemName: "capslock.fill"), for: .normal)
            shiftButton.backgroundColor = Self.keyBackgroundColor
            shiftButton.tintColor = .tintColor
        }
    }

    private func updateReturnKeyLabel() {
        guard let returnButton else { return }
        let type = textDocumentProxy.returnKeyType ?? .default
        let title: String
        let isProminent: Bool
        switch type {
        case .done:
            title = "Fertig"
            isProminent = true
        case .go:
            title = "Öffnen"
            isProminent = true
        case .search, .google, .yahoo:
            title = "Suchen"
            isProminent = true
        case .send:
            title = "Senden"
            isProminent = true
        case .next:
            title = "Weiter"
            isProminent = false
        case .continue:
            title = "Weiter"
            isProminent = true
        default:
            title = "↵"
            isProminent = false
        }
        returnButton.setTitle(title, for: .normal)
        if isProminent {
            returnButton.backgroundColor = .tintColor
            returnButton.setTitleColor(.white, for: .normal)
        } else {
            returnButton.backgroundColor = Self.specialKeyBackgroundColor
            returnButton.setTitleColor(.label, for: .normal)
        }
    }

    private func showKeyPopup(for button: UIButton, text: String) {
        let frameInView = button.convert(button.bounds, to: view)
        let popupWidth: CGFloat = max(44, frameInView.width + 12)
        let popupHeight: CGFloat = 46
        var popupX = frameInView.midX - popupWidth / 2
        popupX = max(4, min(view.bounds.width - popupWidth - 4, popupX))
        // Strikt innerhalb der Tastaturfläche bleiben (nicht oben abgeschnitten)
        let popupY = max(4, frameInView.minY - popupHeight - 4)

        keyPopupLabel.text = text
        keyPopupLabel.frame = CGRect(x: popupX, y: popupY, width: popupWidth, height: popupHeight)
        keyPopupLabel.isHidden = false
        view.bringSubviewToFront(keyPopupLabel)
    }

    private func hideKeyPopup() {
        keyPopupLabel.isHidden = true
    }

    // MARK: - Semantische Hell-/Dunkel-Farben (Apple-HIG)

    private static var keyboardBackgroundColor: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 0.14, alpha: 1)
                : UIColor(red: 0.82, green: 0.84, blue: 0.86, alpha: 1)
        }
    }

    private static var keyBackgroundColor: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 0.34, alpha: 1)
                : .white
        }
    }

    private static var specialKeyBackgroundColor: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 0.22, alpha: 1)
                : UIColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 1)
        }
    }
}
