import AppKit
import QuestionForm
import Theme

/// The control or controls that collect one question's answer.
///
/// A widget reports each change as a `FormAnswer` and never checks it. The form's session checks.
/// Each widget enforces the caps the spec reader computed for its question, so the user cannot
/// enter an answer the script's reply could not carry. A `url` field is the exception. It holds up
/// to `FormLimits.maxURLFieldBytes`, and an answer past its cap is refused rather than cut.
@MainActor
class FieldWidget: NSObject {
  let question: FormQuestion
  let styler: FormStyler

  /// The widget's controls, in a stack that names the question.
  let root = FieldRootView()

  var onChange: (FormAnswer) -> Void = { _ in }

  /// The user pressed Return in a one-line field.
  var onReturn: () -> Void = {}

  /// The user pressed Escape in a field.
  var onEscape: () -> Void = {}

  /// The widget's Tab stops changed, such as a radio group's stop moving to a new selection.
  var onKeyViewsChange: () -> Void = {}

  init(question: FormQuestion, styler: FormStyler) {
    self.question = question
    self.styler = styler

    super.init()

    root.orientation = .vertical
    root.alignment = .leading
    root.spacing = 6
    root.questionID = question.id
    root.translatesAutoresizingMaskIntoConstraints = false
  }

  /// The control that takes the keyboard first.
  var focusTarget: NSView? { nil }

  /// The widget's Tab stops, in reading order. The form chains them with the other questions'.
  ///
  /// A stop the user cannot reach now, such as a hidden Clear button, stays in the list. AppKit
  /// skips a view that cannot become the key view.
  var keyViews: [NSView] { focusTarget.map { [$0] } ?? [] }

  /// The form was answered, so the controls stop taking input.
  func lock() {}

  /// Releases anything outside the view tree, such as an event monitor.
  func tearDown() {}

  /// Takes what a control still holds uncommitted, before a button reads the answers.
  func commitPendingEdit() {}

  /// The small "Clear" link beside a control whose answer can be taken back.
  func configureClear(_ button: NSButton, action: Selector) {
    button.isBordered = false
    button.controlSize = .small
    button.target = self
    button.action = action
    button.setAccessibilityIdentifier("question-\(question.id)-clear")
    button.setAccessibilityLabel("Clear \(question.text)")

    styler.add { [button] palette in
      button.attributedTitle = NSAttributedString(
        string: "Clear",
        attributes: [
          .foregroundColor: palette[.blue].nsColor,
          .font: NSFont.preferredFont(forTextStyle: .caption1),
        ])
    }
  }

  /// Makes `view` as wide as the widget, so a field stretches to the form's width.
  func stretch(_ view: NSView) {
    view.translatesAutoresizingMaskIntoConstraints = false
    view.trailingAnchor.constraint(equalTo: root.trailingAnchor).isActive = true
  }

  static func make(_ question: FormQuestion, styler: FormStyler, clock: FormClock) -> FieldWidget {
    switch question.type {
    case .boolean:
      return BooleanField(question: question, styler: styler)

    case .choice:
      return ChoiceField(question: question, styler: styler)

    case .multi:
      return MultiField(question: question, styler: styler)

    case .string, .email, .url, .integer, .number:
      return TextLineField(question: question, styler: styler)

    case .text(let multiline, _):
      return multiline
        ? TextAreaField(question: question, styler: styler)
        : TextLineField(question: question, styler: styler)

    case .date, .dateTime:
      return DateField(question: question, styler: styler, clock: clock)

    case .color:
      return ColorField(question: question, styler: styler)

    case .file:
      return FileField(question: question, styler: styler)
    }
  }
}

// MARK: One line of text

/// A one-line field for `string`, a single-line `text`, `email`, `url`, `integer`, and
/// `number`. A number stays the text the user typed, so the check compares it as a decimal.
///
/// Text past a field's byte limit is cut to it. A `url` field instead refuses the whole edit and
/// says so, since a cut URL can read as another one. It holds more than an answer may, so the check
/// refuses an over-long URL where the user can see all of it. An `email` or `url` field also keeps
/// its text as typed, through `AsTypedTextField`.
@MainActor
final class TextLineField: FieldWidget, NSTextFieldDelegate {
  /// The longest number the field takes, in bytes. A literal has at most 20 digits and an exponent.
  private static let numberBytes = 48

  /// What the field says when it refuses an edit.
  static let editRefused =
    "This field holds at most \(FormLimits.maxURLFieldBytes) bytes. The last edit was not made."

  /// Asks VoiceOver to read a refusal. A test reads what would be said.
  var postAnnouncement: (String) -> Void = { text in
    NSAccessibility.post(
      element: NSApp as Any, notification: .announcementRequested,
      userInfo: [
        .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
  }

  private let field: NSTextField
  private let byteLimit: Int
  private let isNumber: Bool

  /// The line under a field that refuses edits. It takes no room until the first refusal. After
  /// that it keeps its place when it has nothing to say, so typing never moves the fields below.
  private var notice: NSTextField?

  override init(question: FormQuestion, styler: FormStyler) {
    switch question.type {
    case .integer, .number:
      isNumber = true
      byteLimit = Self.numberBytes

    case .url:
      isNumber = false
      byteLimit = FormLimits.maxURLFieldBytes

    default:
      isNumber = false
      byteLimit = question.answerByteLimit
    }

    switch question.type {
    case .email, .url: field = AsTypedTextField()
    default: field = NSTextField()
    }

    super.init(question: question, styler: styler)

    if case .text(let text) = FormSession.initialAnswer(question) {
      field.stringValue = text
    } else if case .number(let literal) = FormSession.initialAnswer(question) {
      field.stringValue = literal
    }

    field.placeholderString = question.placeholder
    field.delegate = self
    field.usesSingleLineMode = true
    field.lineBreakMode = .byTruncatingTail
    field.cell?.isScrollable = true
    field.setAccessibilityIdentifier("question-\(question.id)")
    field.setAccessibilityLabel(question.text)

    root.addArrangedSubview(field)
    stretch(field)

    if case .url = question.type { refuseEditsPastTheLimit() }
  }

  override var focusTarget: NSView? { field }

  override func lock() {
    field.isEnabled = false
  }

  /// A formatter sees an edit before the field takes it, so a refused one leaves the text, the
  /// cursor, and the undo history as they were. It does not see an input method's composition,
  /// which the field's editor holds to the same limit.
  private func refuseEditsPastTheLimit() {
    let formatter = ByteLimitFormatter(byteLimit: byteLimit)

    formatter.onRefuse = { [weak self] in self?.showRefusal() }
    field.formatter = formatter

    let editor = (field as? AsTypedTextField)?.editor

    editor?.byteLimit = byteLimit
    editor?.onRefuse = { [weak self] in self?.showRefusal() }

    let notice = styler.wrappingLabel(Self.editRefused, style: .callout, color: .red)

    notice.isHidden = true
    notice.setAccessibilityIdentifier("question-\(question.id)-notice")

    root.addArrangedSubview(notice)
    stretch(notice)
    self.notice = notice
  }

  private func showRefusal() {
    notice?.isHidden = false
    notice?.alphaValue = 1
    notice?.setAccessibilityHidden(false)
    postAnnouncement(Self.editRefused)
  }

  /// What the field holds as an answer: nothing when it is empty.
  private var answer: FormAnswer {
    let text = field.stringValue

    if isNumber {
      let trimmed = text.trimmingCharacters(in: .whitespaces)

      return trimmed.isEmpty ? .unanswered : .number(trimmed)
    }

    return text.isEmpty ? .unanswered : .text(text)
  }

  func controlTextDidChange(_ notification: Notification) {
    let text = field.stringValue

    notice?.alphaValue = 0
    notice?.setAccessibilityHidden(true)

    if field.formatter == nil, text.utf8.count > byteLimit {
      let cut = clipped(text, toBytes: byteLimit)

      if let editor = notification.userInfo?["NSFieldEditor"] as? NSTextView {
        editor.string = cut
      }

      field.stringValue = cut
    }

    onChange(answer)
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

// MARK: Several lines of text

/// The text view of a multiline field. Return inserts a newline, as in any text view. Tab leaves
/// the field, and Escape reaches the form.
@MainActor
final class AreaTextView: NSTextView {
  var onEscape: (() -> Void)?

  override func insertTab(_ sender: Any?) {
    window?.selectNextKeyView(self)
  }

  override func insertBacktab(_ sender: Any?) {
    window?.selectPreviousKeyView(self)
  }

  override func cancelOperation(_ sender: Any?) {
    onEscape?()
  }
}

/// A hint that lets every click through to the text under it.
final class HintLabel: NSTextField {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class TextAreaField: FieldWidget, NSTextViewDelegate {
  private let scroll = NSScrollView()
  private let textView = AreaTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 96))
  private let hint = HintLabel(labelWithString: "")
  private let byteLimit: Int

  override init(question: FormQuestion, styler: FormStyler) {
    byteLimit = question.answerByteLimit

    super.init(question: question, styler: styler)

    textView.minSize = NSSize(width: 0, height: 0)
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.textContainer?.widthTracksTextView = true
    textView.textContainerInset = NSSize(width: 4, height: 6)
    textView.isRichText = false
    textView.allowsUndo = true
    textView.font = NSFont.preferredFont(forTextStyle: .body)
    textView.textColor = .textColor
    textView.backgroundColor = .textBackgroundColor
    textView.delegate = self
    textView.onEscape = { [weak self] in self?.onEscape() }
    textView.setAccessibilityIdentifier("question-\(question.id)")
    textView.setAccessibilityLabel(question.text)

    if case .text(let text) = FormSession.initialAnswer(question) {
      textView.string = text
    }

    hint.stringValue = question.placeholder ?? ""
    hint.font = textView.font
    hint.textColor = .placeholderTextColor
    hint.frame = NSRect(x: 9, y: 6, width: 280, height: 18)
    hint.autoresizingMask = [.width]
    hint.lineBreakMode = .byTruncatingTail
    textView.addSubview(hint)

    scroll.documentView = textView
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    scroll.heightAnchor.constraint(equalToConstant: 96).isActive = true

    root.addArrangedSubview(scroll)
    stretch(scroll)

    refreshHint()
  }

  override var focusTarget: NSView? { textView }

  override func lock() {
    textView.isEditable = false
  }

  private func refreshHint() {
    hint.isHidden = !textView.string.isEmpty
  }

  func textView(
    _ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?
  ) -> Bool {
    guard let replacement = replacementString else { return true }

    let current = textView.string as NSString
    let result = current.replacingCharacters(in: range, with: replacement)

    return result.utf8.count <= byteLimit
  }

  func textDidChange(_ notification: Notification) {
    refreshHint()

    let text = textView.string

    onChange(text.isEmpty ? .unanswered : .text(text))
  }
}

// MARK: Yes or no

/// A checkbox. A question with no default has a third state, shown as a dash, that stands for no
/// answer. A question with a default has two states.
@MainActor
final class BooleanField: FieldWidget {
  private let box = NSButton(checkboxWithTitle: "", target: nil, action: nil)
  private let state: NSTextField
  private let allowsNoAnswer: Bool

  override init(question: FormQuestion, styler: FormStyler) {
    if case .boolean(let value) = question.type {
      allowsNoAnswer = value == nil
    } else {
      allowsNoAnswer = true
    }

    state = styler.plainLabel("", color: .subtext1)

    super.init(question: question, styler: styler)

    box.allowsMixedState = allowsNoAnswer
    box.target = self
    box.action = #selector(toggled(_:))
    box.setAccessibilityIdentifier("question-\(question.id)")
    box.setAccessibilityLabel(question.text)

    switch FormSession.initialAnswer(question) {
    case .boolean(let value): box.state = value ? .on : .off
    default: box.state = allowsNoAnswer ? .mixed : .off
    }

    let row = NSStackView(views: [box, state])
    row.orientation = .horizontal
    row.spacing = 6

    root.addArrangedSubview(row)

    refreshState()
  }

  override var focusTarget: NSView? { box }

  override func lock() {
    box.isEnabled = false
  }

  private var answer: FormAnswer {
    switch box.state {
    case .on: return .boolean(true)
    case .off: return .boolean(false)
    default: return .unanswered
    }
  }

  private func refreshState() {
    switch box.state {
    case .on: state.stringValue = "Yes"
    case .off: state.stringValue = "No"
    default: state.stringValue = "Not answered"
    }
  }

  @objc private func toggled(_ sender: Any?) {
    refreshState()
    onChange(answer)
  }
}
