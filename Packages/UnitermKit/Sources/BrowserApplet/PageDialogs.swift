import AppKit
import BrowserModel
import Theme

/// One JavaScript alert, confirmation, or text prompt that waits for the user. WebKit gives the
/// page's script no answer until the completion handler runs, and it must run exactly once, so the
/// dialog owns the handler and answers it through `answer`, whichever path gets there first.
@MainActor
final class PageDialog {
  enum Kind: Equatable {
    case alert
    case confirm
    case prompt(defaultText: String)

    /// The name a script sees for the kind.
    var eventName: String {
      switch self {
      case .alert: return "alert"
      case .confirm: return "confirm"
      case .prompt: return "prompt"
      }
    }
  }

  enum Answer: Equatable {
    /// The user closed it, or the browser did: a close, a bound, a hidden pane that went away.
    case dismissed
    case accepted
    case text(String)
  }

  let kind: Kind

  /// The page's message, already cut and cleaned.
  let message: String

  /// Who asks: the host of the frame that called, cleaned.
  let source: String

  /// Whether the dialog offers to stop the page's later dialogs. The page's first dialog in a load
  /// offers nothing. Every later one does.
  let offersToStop: Bool

  weak var tab: BrowserTab?

  /// The ID the dialog's event carries, set when the page raises it.
  var eventID: String?

  private var completion: (@MainActor (Answer) -> Void)?

  init(
    kind: Kind, message: String, source: String, tab: BrowserTab, offersToStop: Bool = false,
    completion: @escaping @MainActor (Answer) -> Void
  ) {
    self.kind = kind
    self.message = DialogText.bounded(message)
    self.source = AddressDisplay.bounded(source)
    self.tab = tab
    self.offersToStop = offersToStop
    self.completion = completion
  }

  var isAnswered: Bool { completion == nil }

  /// Answers WebKit, once. A second call does nothing.
  func answer(_ answer: Answer) {
    guard let completion else { return }

    self.completion = nil
    completion(answer)
  }
}

/// The dialogs a pane's pages have raised and the user has not answered, oldest first.
///
/// Each list joins `PageWaits` when it is made. Every change that starts or ends a dialog announces
/// itself there, after the change and after any answer it gives, so every browser pane hears it,
/// whichever path made the change.
///
/// A dialog waits while its tab is not the selected one. The list is bounded, so a page that
/// raises dialogs in many frames cannot grow it without end. A dialog over the bound is dismissed
/// at once. The bound guards memory only. A page that keeps
/// asking is stopped by the user, through the offer on its second and later dialogs.
@MainActor
final class PageDialogs {
  /// The most dialogs held at once, across every tab. A policy value.
  static let heldLimit = 16

  private(set) var pending: [PageDialog] = []

  var isEmpty: Bool { pending.isEmpty }

  init() {
    PageWaits.add(self)
  }

  /// Holds `dialog`. False when the bound is full, and the dialog is already dismissed.
  @discardableResult
  func hold(_ dialog: PageDialog) -> Bool {
    guard pending.count < Self.heldLimit else {
      dialog.answer(.dismissed)
      return false
    }

    pending.append(dialog)
    PageWaits.changed()

    return true
  }

  func first(for tab: BrowserTab) -> PageDialog? {
    pending.first { $0.tab === tab }
  }

  func settle(_ dialog: PageDialog, _ answer: PageDialog.Answer) {
    pending.removeAll { $0 === dialog }
    dialog.answer(answer)
    PageWaits.changed()
  }

  /// Dismisses every dialog of `tab`, as a close of the tab does.
  func dismissAll(for tab: BrowserTab) {
    let mine = pending.filter { $0.tab === tab }

    pending.removeAll { $0.tab === tab }

    for dialog in mine { dialog.answer(.dismissed) }

    if !mine.isEmpty { PageWaits.changed() }
  }

  /// Dismisses every dialog, as a close of the pane does.
  func dismissAll() {
    let all = pending

    pending = []

    for dialog in all { dialog.answer(.dismissed) }

    if !all.isEmpty { PageWaits.changed() }
  }
}

/// A button of the dialog card. It tells the card when a press begins, so the card can tell a press
/// that began on one dialog from a click that lands on the next one.
@MainActor
final class DialogButton: NSButton {
  /// Called when a mouse press or a key press begins on the button.
  var onPressBegan: () -> Void = {}

  /// Called when the press is over, whether or not it fired the button's action. A press dragged off
  /// the button and released fires nothing, and the card must not keep its mark for the next dialog.
  var onPressEnded: () -> Void = {}

  override func mouseDown(with event: NSEvent) {
    onPressBegan()
    super.mouseDown(with: event)
    onPressEnded()
  }

  /// A key held down repeats. A repeat that began on an earlier dialog must not answer a later one,
  /// so repeats are swallowed, and only a fresh press counts.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, event.charactersIgnoringModifiers == keyEquivalent else {
      return super.performKeyEquivalent(with: event)
    }

    if event.isARepeat { return true }

    onPressBegan()

    defer { onPressEnded() }

    return super.performKeyEquivalent(with: event)
  }
}

/// Shows one dialog over the page, inside the pane. It is not a window sheet, so no other pane
/// waits on it, and the pane's own tab bar and toolbar stay usable.
@MainActor
final class BrowserDialogView: NSView {
  let sourceLabel = NSTextField(wrappingLabelWithString: "")
  let messageLabel = NSTextField(wrappingLabelWithString: "")
  let field = NSTextField()
  let okButton = DialogButton(title: "OK", target: nil, action: nil)
  let cancelButton = DialogButton(title: "Cancel", target: nil, action: nil)

  /// Says that a controller drives the tab, so the user knows a program may answer first.
  let controllerLabel = NSTextField(wrappingLabelWithString: "")
  let stopButton = DialogButton(
    title: "Don\u{2019}t show more from this page", target: nil, action: nil)

  private(set) var shown: PageDialog?

  /// Counts the dialogs shown. A press that began under one count never answers another.
  private var shownSerial = 0
  private var pressBegan: Int?

  static let controllerNote =
    "A controller drives this tab. It can answer this dialog for you."

  /// The user answered the dialog on show.
  var onAnswer: (PageDialog, PageDialog.Answer) -> Void = { _, _ in }

  /// The user chose to stop the page's later dialogs. The dialog on show is answered as Cancel
  /// would answer it.
  var onStop: (PageDialog) -> Void = { _ in }

  private let card = NSView()
  private var palette = ThemePalette.latte

  override init(frame: NSRect) {
    super.init(frame: frame)

    wantsLayer = true
    isHidden = true

    sourceLabel.font = .systemFont(ofSize: 13, weight: .semibold)
    sourceLabel.setAccessibilityIdentifier("browser-dialog-source")

    controllerLabel.font = .systemFont(ofSize: 12)
    controllerLabel.setAccessibilityIdentifier("browser-dialog-controller")
    controllerLabel.stringValue = Self.controllerNote
    controllerLabel.isHidden = true

    okButton.onPressBegan = { [weak self] in self?.noteBegan() }
    cancelButton.onPressBegan = { [weak self] in self?.noteBegan() }
    stopButton.onPressBegan = { [weak self] in self?.noteBegan() }

    for button in [okButton, cancelButton, stopButton] {
      button.onPressEnded = { [weak self] in self?.pressBegan = nil }
    }

    messageLabel.font = .systemFont(ofSize: 13)
    messageLabel.isSelectable = true
    messageLabel.setAccessibilityIdentifier("browser-dialog-message")

    field.setAccessibilityIdentifier("browser-dialog-field")
    field.setAccessibilityLabel("Answer")

    okButton.bezelStyle = .rounded
    okButton.keyEquivalent = "\r"
    okButton.target = self
    okButton.action = #selector(accept)
    okButton.setAccessibilityIdentifier("browser-dialog-ok")

    cancelButton.bezelStyle = .rounded
    cancelButton.keyEquivalent = "\u{1b}"
    cancelButton.target = self
    cancelButton.action = #selector(cancel)
    cancelButton.setAccessibilityIdentifier("browser-dialog-cancel")

    stopButton.bezelStyle = .inline
    stopButton.target = self
    stopButton.action = #selector(stop)
    stopButton.setAccessibilityIdentifier("browser-dialog-stop")
    stopButton.setAccessibilityLabel("Don\u{2019}t show more dialogs from this page")
    stopButton.setAccessibilityHelp(
      "Dismisses this dialog and every later one from this page until it loads again.")
    stopButton.isHidden = true

    let buttons = NSStackView(views: [cancelButton, okButton])
    buttons.orientation = .horizontal
    buttons.spacing = 8

    let stack = NSStackView(views: [
      sourceLabel, controllerLabel, messageLabel, field, buttons, stopButton,
    ])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false

    card.wantsLayer = true
    card.layer?.cornerRadius = 10
    card.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)

    addSubview(card)

    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
      stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
      stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
      field.widthAnchor.constraint(equalTo: stack.widthAnchor),
      messageLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
      card.centerXAnchor.constraint(equalTo: centerXAnchor),
      card.centerYAnchor.constraint(equalTo: centerYAnchor),
      card.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
      card.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
      card.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
    ])

    setAccessibilityIdentifier("browser-dialog")
    setAccessibilityElement(true)
    setAccessibilityRole(.group)

    apply(palette)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not used")
  }

  /// Shows or hides the line that says a controller drives the tab.
  func show(controllerDrives: Bool) {
    controllerLabel.isHidden = !controllerDrives

    guard let shown else { return }

    setAccessibilityLabel(
      sourceLabel.stringValue + " " + (controllerDrives ? Self.controllerNote + " " : "")
        + shown.message)
  }

  func show(_ dialog: PageDialog, controllerDrives: Bool = false) {
    shown = dialog
    shownSerial += 1
    controllerLabel.isHidden = !controllerDrives

    sourceLabel.stringValue = dialog.source.isEmpty ? "A page says" : "\(dialog.source) says"
    messageLabel.stringValue = dialog.message
    cancelButton.isHidden = dialog.kind == .alert
    stopButton.isHidden = !dialog.offersToStop

    if case .prompt(let defaultText) = dialog.kind {
      field.stringValue = DialogText.bounded(defaultText)
      field.isHidden = false
    } else {
      field.isHidden = true
    }

    setAccessibilityLabel(
      sourceLabel.stringValue + " " + (controllerDrives ? Self.controllerNote + " " : "")
        + dialog.message)
    isHidden = false
  }

  private func noteBegan() {
    pressBegan = shownSerial
  }

  /// Whether the answer in hand belongs to a press that began on the dialog on show. A click that
  /// began on an earlier dialog, and lands after a later one replaced it, answers nothing.
  private func consumePress() -> Bool {
    defer { pressBegan = nil }

    guard let began = pressBegan else { return true }

    return began == shownSerial
  }

  func hide() {
    shown = nil
    isHidden = true
  }

  /// What takes keyboard focus when the pane has it.
  var preferredResponder: NSView {
    shown.map { if case .prompt = $0.kind { return field } else { return okButton } } ?? okButton
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette

    layer?.backgroundColor = palette[.base].nsColor.withAlphaComponent(0.7).cgColor
    card.layer?.backgroundColor = palette[.mantle].cgColor
    sourceLabel.textColor = palette[.text].nsColor
    controllerLabel.textColor = palette[.peach].nsColor
    messageLabel.textColor = palette[.subtext1].nsColor
  }

  @objc func accept() {
    guard let shown, consumePress() else { return }

    if case .prompt = shown.kind {
      onAnswer(shown, .text(field.stringValue))
    } else {
      onAnswer(shown, .accepted)
    }
  }

  @objc func stop() {
    guard let shown, shown.offersToStop, consumePress() else { return }

    onStop(shown)
  }

  @objc func cancel() {
    guard let shown, consumePress() else { return }

    onAnswer(shown, .dismissed)
  }
}
