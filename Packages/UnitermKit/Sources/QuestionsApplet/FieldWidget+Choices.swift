import AppKit
import QuestionForm
import Theme

// MARK: What both choice widgets share

/// The free-text field of a question with `other`. It holds no more than the reply carries.
@MainActor
final class OtherEntry: NSObject, NSTextFieldDelegate {
  let field = NSTextField()

  var onChange: () -> Void = {}
  var onReturn: () -> Void = {}
  var onEscape: () -> Void = {}

  init(question: FormQuestion) {
    super.init()

    field.placeholderString = "Type your own answer"
    field.delegate = self
    field.usesSingleLineMode = true
    field.setAccessibilityIdentifier("question-\(question.id)-other")
    field.setAccessibilityLabel("\(question.text), other")
  }

  var text: String {
    get { field.stringValue }
    set { field.stringValue = newValue }
  }

  func controlTextDidChange(_ notification: Notification) {
    if text.utf8.count > FormLimits.maxOtherBytes {
      let cut = clipped(text, toBytes: FormLimits.maxOtherBytes)

      if let editor = notification.userInfo?["NSFieldEditor"] as? NSTextView { editor.string = cut }

      text = cut
    }

    onChange()
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.insertNewline(_:)):
      onReturn()
      return true

    case #selector(NSResponder.cancelOperation(_:)):
      onEscape()
      return true

    default:
      return false
    }
  }
}

/// Adds one choice's button to a column, with its detail under the button when it has one.
///
/// The button's accessibility title holds the label and the detail, as a pop-up item with a
/// subtitle does. The form sets and clears accessibility help for errors, so a detail cannot ride
/// on it.
@MainActor
private func addChoice(
  _ button: NSButton, for choice: FormChoice, to column: NSStackView, styler: FormStyler
) {
  column.addArrangedSubview(button)

  guard let detail = choice.detail else { return }

  button.setAccessibilityTitle("\(choice.label), \(detail)")
  column.setCustomSpacing(1, after: button)

  let label = styler.wrappingLabel(detail, style: .callout, color: .subtext1)
  let indented = NSView()

  label.translatesAutoresizingMaskIntoConstraints = false
  indented.translatesAutoresizingMaskIntoConstraints = false
  indented.addSubview(label)
  column.addArrangedSubview(indented)

  NSLayoutConstraint.activate([
    label.topAnchor.constraint(equalTo: indented.topAnchor),
    label.bottomAnchor.constraint(equalTo: indented.bottomAnchor),
    label.leadingAnchor.constraint(equalTo: indented.leadingAnchor, constant: 20),
    label.trailingAnchor.constraint(equalTo: indented.trailingAnchor),
    indented.widthAnchor.constraint(equalTo: column.widthAnchor),
  ])
}

@MainActor
private func choiceColumn() -> NSStackView {
  let column = NSStackView()

  column.orientation = .vertical
  column.alignment = .leading
  column.spacing = 4

  return column
}

// MARK: One of several

/// A `choice`. A few choices show as radio buttons, and more show in a pop-up. `other` adds a
/// free-text entry either way.
@MainActor
final class ChoiceField: FieldWidget {
  /// The most choices that show as radio buttons, `other` included. The thresholds are not part of
  /// the contract. Only the answer's shape is.
  static let radioLimit = 5

  private enum Selection: Equatable {
    case none
    case choice(Int)
    case other
  }

  private let choices: [FormChoice]
  private let allowsOther: Bool
  private let usesRadios: Bool
  private var selection = Selection.none

  private var radios: [NSButton] = []
  private let otherRadio = NSButton(radioButtonWithTitle: "Other", target: nil, action: nil)
  private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
  private let otherEntry: OtherEntry
  private let clearButton = NSButton(title: "Clear", target: nil, action: nil)
  private let hasPlaceholderItem: Bool

  /// The selected choice's detail, under the closed pop-up.
  private var detailLine: NSTextField?

  override init(question: FormQuestion, styler: FormStyler) {
    guard case .choice(let choices, let allowsOther, let defaultValue) = question.type else {
      preconditionFailure("a choice field is built for a choice question")
    }

    self.choices = choices
    self.allowsOther = allowsOther
    usesRadios = choices.count + (allowsOther ? 1 : 0) <= Self.radioLimit
    hasPlaceholderItem = defaultValue == nil || !question.isRequired
    otherEntry = OtherEntry(question: question)

    super.init(question: question, styler: styler)

    switch defaultValue {
    case .value(let value):
      if let index = choices.firstIndex(where: { $0.value == value }) { selection = .choice(index) }

    case .other(let text):
      selection = .other
      otherEntry.text = text

    case nil:
      break
    }

    otherEntry.onChange = { [weak self] in
      guard let self else { return }

      onChange(answer)
    }

    otherEntry.onReturn = { [weak self] in self?.onReturn() }
    otherEntry.onEscape = { [weak self] in self?.onEscape() }

    clearButton.isBordered = false
    clearButton.controlSize = .small
    clearButton.target = self
    clearButton.action = #selector(cleared(_:))
    clearButton.setAccessibilityIdentifier("question-\(question.id)-clear")
    clearButton.setAccessibilityLabel("Clear \(question.text)")

    styler.add { [clearButton] palette in
      clearButton.attributedTitle = NSAttributedString(
        string: "Clear",
        attributes: [
          .foregroundColor: palette[.blue].nsColor,
          .font: NSFont.preferredFont(forTextStyle: .caption1),
        ])
    }

    if usesRadios { buildRadios() } else { buildPopup() }

    root.addArrangedSubview(otherRow)
    root.addArrangedSubview(clearButton)

    render()
  }

  private lazy var otherRow: NSStackView = {
    let row: NSStackView

    if usesRadios {
      row = NSStackView(views: [otherRadio, otherEntry.field])
    } else {
      row = NSStackView(views: [otherEntry.field])
    }

    row.orientation = .horizontal
    row.spacing = 8
    row.isHidden = !allowsOther

    return row
  }()

  private func buildRadios() {
    let column = choiceColumn()

    root.addArrangedSubview(column)
    column.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

    for (index, choice) in choices.enumerated() {
      let radio = NSButton(
        radioButtonWithTitle: choice.label, target: self, action: #selector(picked(_:)))
      radio.tag = index
      radio.setAccessibilityIdentifier("question-\(question.id)-choice-\(index)")

      radios.append(radio)
      addChoice(radio, for: choice, to: column, styler: styler)
    }

    otherRadio.target = self
    otherRadio.action = #selector(pickedOther(_:))
    otherRadio.tag = choices.count
    otherRadio.setAccessibilityIdentifier("question-\(question.id)-choice-other")
  }

  /// The items are added through the menu, since adding by title merges equal titles, and a label
  /// may equal the placeholder's or the Other item's.
  private func buildPopup() {
    guard let menu = popup.menu else { return }

    if hasPlaceholderItem {
      menu.addItem(NSMenuItem(title: "Choose\u{2026}", action: nil, keyEquivalent: ""))
    }

    for choice in choices {
      let item = NSMenuItem(title: choice.label, action: nil, keyEquivalent: "")

      item.subtitle = choice.detail
      menu.addItem(item)
    }

    if allowsOther {
      menu.addItem(.separator())
      menu.addItem(NSMenuItem(title: "Other\u{2026}", action: nil, keyEquivalent: ""))
    }

    popup.target = self
    popup.action = #selector(popupChanged(_:))
    popup.setAccessibilityIdentifier("question-\(question.id)")
    popup.setAccessibilityLabel(question.text)

    root.addArrangedSubview(popup)

    guard choices.contains(where: { $0.detail != nil }) else { return }

    let line = styler.wrappingLabel("", style: .callout, color: .subtext1)

    line.setAccessibilityIdentifier("question-\(question.id)-choice-detail")
    root.addArrangedSubview(line)
    line.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    detailLine = line
  }

  override var focusTarget: NSView? {
    usesRadios ? (radios.first { $0.state == .on } ?? radios.first ?? otherRadio) : popup
  }

  /// The radio group is one stop, as in any Mac form: the selected radio, or the first when none
  /// is.
  override var keyViews: [NSView] {
    let group = radios + (allowsOther ? [otherRadio] : [])
    let lead: NSView =
      usesRadios ? (group.first { $0.state == .on } ?? group.first ?? popup) : popup

    return [lead] + (allowsOther ? [otherEntry.field] : []) + [clearButton]
  }

  override func lock() {
    for radio in radios { radio.isEnabled = false }

    otherRadio.isEnabled = false
    popup.isEnabled = false
    otherEntry.field.isEnabled = false
    clearButton.isEnabled = false
  }

  private var answer: FormAnswer {
    switch selection {
    case .none:
      return .unanswered

    case .choice(let index):
      return .choice(.value(choices[index].value))

    case .other:
      return otherEntry.text.isEmpty ? .unanswered : .choice(.other(otherEntry.text))
    }
  }

  private func render() {
    if usesRadios {
      for (index, radio) in radios.enumerated() {
        radio.state = selection == .choice(index) ? .on : .off
      }

      otherRadio.state = selection == .other ? .on : .off
    } else {
      switch selection {
      case .none:
        popup.selectItem(at: 0)

      case .choice(let index):
        popup.selectItem(at: index + (hasPlaceholderItem ? 1 : 0))

      case .other:
        popup.selectItem(at: popup.numberOfItems - 1)
      }
    }

    if let detailLine {
      var detail = ""

      if case .choice(let index) = selection { detail = choices[index].detail ?? "" }

      // The line stays when it is empty, so the fields below hold still as the selection moves.
      detailLine.stringValue = detail
    }

    otherEntry.field.isEnabled = selection == .other
    otherRow.isHidden = !allowsOther || (!usesRadios && selection != .other)
    clearButton.isHidden = question.isRequired || selection == .none
  }

  private func select(_ new: Selection) {
    selection = new

    render()
    onChange(answer)

    if usesRadios { onKeyViewsChange() }

    if new == .other { otherEntry.field.window?.makeFirstResponder(otherEntry.field) }
  }

  @objc private func picked(_ sender: NSButton) {
    select(.choice(sender.tag))
  }

  @objc private func pickedOther(_ sender: Any?) {
    select(.other)
  }

  @objc private func cleared(_ sender: Any?) {
    otherEntry.text = ""

    select(.none)
  }

  @objc private func popupChanged(_ sender: Any?) {
    let index = popup.indexOfSelectedItem
    let offset = hasPlaceholderItem ? 1 : 0

    if hasPlaceholderItem && index == 0 {
      select(.none)
    } else if allowsOther && index == popup.numberOfItems - 1 {
      select(.other)
    } else {
      select(.choice(index - offset))
    }
  }
}

// MARK: Several of several

/// A `multi`: one checkbox for each choice, and one more for `other` with its free-text field. A
/// long list scrolls inside its own box. Once the answer holds as many entries as the question
/// takes, the boxes left unchecked stop taking input.
@MainActor
final class MultiField: FieldWidget {
  /// The most choices shown without a scroll box.
  static let inlineLimit = 8

  private let choices: [FormChoice]
  private let allowsOther: Bool
  private var boxes: [NSButton] = []
  private let otherBox = NSButton(checkboxWithTitle: "Other", target: nil, action: nil)
  private let otherEntry: OtherEntry
  private let limit: Int

  override init(question: FormQuestion, styler: FormStyler) {
    guard case .multi(let choices, let allowsOther, _) = question.type else {
      preconditionFailure("a multi field is built for a multi question")
    }

    self.choices = choices
    self.allowsOther = allowsOther
    otherEntry = OtherEntry(question: question)
    limit = question.answerEntryLimit

    super.init(question: question, styler: styler)

    var chosen: Set<String> = []

    if case .choices(let picks) = FormSession.initialAnswer(question) {
      for pick in picks {
        switch pick {
        case .value(let value): chosen.insert(value)
        case .other(let text):
          otherBox.state = .on
          otherEntry.text = text
        }
      }
    }

    let column = choiceColumn()

    for (index, choice) in choices.enumerated() {
      let box = NSButton(
        checkboxWithTitle: choice.label, target: self, action: #selector(toggled(_:)))
      box.tag = index
      box.state = chosen.contains(choice.value) ? .on : .off
      box.setAccessibilityIdentifier("question-\(question.id)-choice-\(index)")

      boxes.append(box)
      addChoice(box, for: choice, to: column, styler: styler)
    }

    if choices.count > Self.inlineLimit {
      let scroll = NSScrollView()
      let document = FlippedView()

      column.translatesAutoresizingMaskIntoConstraints = false
      document.addSubview(column)

      NSLayoutConstraint.activate([
        column.topAnchor.constraint(equalTo: document.topAnchor, constant: 6),
        column.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 8),
        column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -6),
        column.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -8),
      ])

      scroll.documentView = document
      scroll.hasVerticalScroller = true
      scroll.borderType = .bezelBorder
      scroll.translatesAutoresizingMaskIntoConstraints = false
      scroll.heightAnchor.constraint(equalToConstant: 150).isActive = true
      document.translatesAutoresizingMaskIntoConstraints = false
      document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true

      root.addArrangedSubview(scroll)
      stretch(scroll)
    } else {
      root.addArrangedSubview(column)
      column.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    }

    if allowsOther { addOtherRow() }

    refreshOther()
  }

  private func addOtherRow() {
    otherBox.target = self
    otherBox.action = #selector(toggledOther(_:))
    otherBox.setAccessibilityIdentifier("question-\(question.id)-choice-other")

    otherEntry.onChange = { [weak self] in
      guard let self else { return }

      refreshOther()
      onChange(answer)
    }

    otherEntry.onReturn = { [weak self] in self?.onReturn() }
    otherEntry.onEscape = { [weak self] in self?.onEscape() }

    let row = NSStackView(views: [otherBox, otherEntry.field])

    row.orientation = .horizontal
    row.spacing = 8

    root.addArrangedSubview(row)
  }

  private var allBoxes: [NSButton] { boxes + (allowsOther ? [otherBox] : []) }

  override var focusTarget: NSView? { boxes.first }

  override var keyViews: [NSView] { allBoxes + (allowsOther ? [otherEntry.field] : []) }

  override func lock() {
    for box in allBoxes { box.isEnabled = false }

    otherEntry.field.isEnabled = false
  }

  /// The values in the order of the choices, then the free text. A checked Other with no text adds
  /// nothing.
  private var answer: FormAnswer {
    var picks = zip(choices, boxes).filter { $0.1.state == .on }.map { FormPick.value($0.0.value) }

    if otherBox.state == .on, !otherEntry.text.isEmpty { picks.append(.other(otherEntry.text)) }

    return picks.isEmpty ? .unanswered : .choices(picks)
  }

  /// A checked Other counts against the limit once it holds text, as the answer does. While the
  /// choices fill the limit and it holds none, its field takes no input, so typing can never pass
  /// the limit.
  private func refreshOther() {
    let typed = otherBox.state == .on && !otherEntry.text.isEmpty
    let full = boxes.filter { $0.state == .on }.count + (typed ? 1 : 0) >= limit

    for box in allBoxes { box.isEnabled = box.state == .on || !full }

    otherEntry.field.isEnabled = otherBox.state == .on && (typed || !full)
  }

  @objc private func toggled(_ sender: Any?) {
    refreshOther()

    // A field disabled while it is being edited keeps its field editor, and would take more keys.
    if !otherEntry.field.isEnabled, otherEntry.field.currentEditor() != nil,
      let box = sender as? NSButton
    {
      box.window?.makeFirstResponder(box)
    }

    onChange(answer)
  }

  @objc private func toggledOther(_ sender: Any?) {
    toggled(sender)

    if otherBox.state == .on, otherEntry.field.isEnabled {
      otherEntry.field.window?.makeFirstResponder(otherEntry.field)
    }
  }
}
