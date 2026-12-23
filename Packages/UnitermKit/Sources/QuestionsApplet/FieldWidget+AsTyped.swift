import AppKit

/// The field of an `email` or `url` question. It keeps its text as typed: no replacement,
/// correction, or prediction may turn one address into another.
///
/// The system would apply those in the window's field editor, which every field shares. So this
/// field has an editor of its own, and the other fields keep the user's settings.
final class AsTypedTextField: NSTextField {
  override class var cellClass: AnyClass? {
    get { AsTypedCell.self }
    set {}
  }

  var editor: AsTypedEditor? { (cell as? AsTypedCell)?.editor }
}

final class AsTypedCell: NSTextFieldCell {
  lazy var editor: AsTypedEditor = {
    let editor = AsTypedEditor(frame: .zero)

    editor.isFieldEditor = true
    editor.isRichText = false
    editor.allowsUndo = true

    return editor
  }()

  override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }

  override func setUpFieldEditorAttributes(_ textObj: NSText) -> NSText {
    let text = super.setUpFieldEditorAttributes(textObj)

    (text as? AsTypedEditor)?.turnOffSubstitutions()

    return text
  }
}

/// A field editor that changes nothing the user types. It can also hold an input method's
/// composition to a byte limit.
///
/// A field's formatter is not asked about marked text, and a commit it refuses leaves the marked
/// text behind as if typed. So a composition that ends past the limit is taken back whole here.
final class AsTypedEditor: NSTextView {
  /// The most bytes a composition may leave in the field, or nil for no limit.
  var byteLimit: Int?
  var onRefuse: () -> Void = {}

  /// What the open composition took the place of, and the field's size before it.
  private var replaced = ""
  private var bytesBefore = 0

  /// True while the editor itself ends a composition, so that end is not judged again.
  private var isEndingComposition = false

  func turnOffSubstitutions() {
    isAutomaticTextReplacementEnabled = false
    isAutomaticSpellingCorrectionEnabled = false
    isAutomaticQuoteSubstitutionEnabled = false
    isAutomaticDashSubstitutionEnabled = false
    isAutomaticLinkDetectionEnabled = false
    isAutomaticDataDetectionEnabled = false
    isAutomaticTextCompletionEnabled = false
    isContinuousSpellCheckingEnabled = false
    smartInsertDeleteEnabled = false
    inlinePredictionType = .no
    enabledTextCheckingTypes = 0
  }

  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    if !hasMarkedText() {
      let range =
        replacementRange.location == NSNotFound ? self.selectedRange() : replacementRange

      replaced = (self.string as NSString).substring(with: range)
      bytesBefore = self.string.utf8.count
    }

    super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
  }

  override func insertText(_ string: Any, replacementRange: NSRange) {
    guard hasMarkedText() else {
      super.insertText(string, replacementRange: replacementRange)

      return
    }

    let range = replacementRange.location == NSNotFound ? markedRange() : replacementRange
    let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
    let result = (self.string as NSString).replacingCharacters(in: range, with: text)

    guard !passesLimit(result) else {
      refuseComposition()

      return
    }

    isEndingComposition = true
    super.insertText(string, replacementRange: replacementRange)
    isEndingComposition = false
  }

  override func unmarkText() {
    guard !isEndingComposition, hasMarkedText(), passesLimit(self.string) else {
      super.unmarkText()

      return
    }

    refuseComposition()
  }

  private func passesLimit(_ result: String) -> Bool {
    guard let byteLimit else { return false }

    return result.utf8.count > byteLimit && result.utf8.count > bytesBefore
  }

  private func refuseComposition() {
    let range = markedRange()

    isEndingComposition = true
    super.setMarkedText(
      replaced, selectedRange: NSRange(location: replaced.utf16.count, length: 0),
      replacementRange: range)
    super.unmarkText()
    inputContext?.discardMarkedText()
    isEndingComposition = false

    didChangeText()
    onRefuse()
  }
}

/// Refuses an edit that would take a field's text past a byte limit.
final class ByteLimitFormatter: Formatter {
  private let byteLimit: Int
  var onRefuse: @MainActor () -> Void = {}

  init(byteLimit: Int) {
    self.byteLimit = byteLimit

    super.init()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func string(for obj: Any?) -> String? { obj as? String }

  override func getObjectValue(
    _ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?, for string: String,
    errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?
  ) -> Bool {
    obj?.pointee = string as NSString

    return true
  }

  override func isPartialStringValid(
    _ partialStringPtr: AutoreleasingUnsafeMutablePointer<NSString>,
    proposedSelectedRange proposedSelRangePtr: NSRangePointer?, originalString origString: String,
    originalSelectedRange origSelRange: NSRange,
    errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?
  ) -> Bool {
    let proposed = partialStringPtr.pointee as String

    // A field that already holds more, as after a change no edit made, can still be shortened.
    guard proposed.utf8.count > byteLimit, proposed.utf8.count > origString.utf8.count else {
      return true
    }

    let refuse = onRefuse

    // AppKit asks a field's formatter on the main thread.
    MainActor.assumeIsolated { refuse() }

    return false
  }
}
