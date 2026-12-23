import AppKit
import QuestionForm
import ScriptWire
import XCTest

@testable import QuestionsApplet

/// Proves each answer type's widget returns the answer shape the proposal's type table gives. A
/// widget is driven through its real controls, and its answer goes through the same outcome a
/// script receives. It cannot prove how a widget looks, which the UI tests attach in both
/// appearances.
@MainActor
final class FieldWidgetTests: XCTestCase {
  private func widget(_ body: String) throws -> (FieldWidget, FormSpec) {
    let spec = try FormSpecReader.decode(
      Data(#"{"items": [{"id": "q", "text": "Q?", \#(body)}]}"#.utf8))
    let widget = FieldWidget.make(
      spec.questions[0], styler: FormStyler(palette: .latte), clock: .fixed())

    return (widget, spec)
  }

  private func find<T: NSView>(_ type: T.Type, _ identifier: String, in view: NSView) -> T? {
    if let match = view as? T, view.accessibilityIdentifier() == identifier { return match }

    for subview in view.subviews {
      if let found = find(type, identifier, in: subview) { return found }
    }

    return nil
  }

  private func edit(_ field: NSTextField, to text: String) {
    field.stringValue = text
    field.delegate?.controlTextDidChange?(
      Notification(name: NSControl.textDidChangeNotification, object: field))
  }

  /// What the script receives for one question given this answer.
  private func received(_ spec: FormSpec, _ answer: FormAnswer?) -> ScriptValue? {
    let outcome = FormOutcome.submitted(
      submission: 1, action: "ok", answers: answer.map { ["q": $0] } ?? [:])

    guard case .record(let fields) = outcome.scriptValue(form: 1, spec: spec),
      case .record(let answers) = fields["answers"]
    else { return nil }

    return answers["q"]
  }

  private func record(_ widget: FieldWidget) -> () -> FormAnswer? {
    var last: FormAnswer?

    widget.onChange = { last = $0 }

    return { last }
  }

  func testStringAndTextReturnStrings() throws {
    for (body, text) in [
      (#""type": "string""#, "one line"),
      (#""type": "text""#, "single"),
    ] {
      let (widget, spec) = try widget(body)
      let last = record(widget)

      edit(try XCTUnwrap(find(NSTextField.self, "question-q", in: widget.root)), to: text)

      XCTAssertEqual(received(spec, last()), .string(text))
    }
  }

  func testMultilineTextReturnsAString() throws {
    let (widget, spec) = try widget(#""type": "text", "multiline": true"#)
    let last = record(widget)
    let view = try XCTUnwrap(find(AreaTextView.self, "question-q", in: widget.root))

    view.string = "two\nlines"
    view.delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: view))

    XCTAssertEqual(received(spec, last()), .string("two\nlines"))
  }

  /// Catches a widget that lets the user type past the cap the spec reader computed, which would
  /// make the reply cut an answer.
  func testAStringFieldStopsAtItsByteCap() throws {
    let (widget, _) = try widget(#""type": "string", "validate": {"maxLength": 3}"#)
    let last = record(widget)
    let field = try XCTUnwrap(find(NSTextField.self, "question-q", in: widget.root))

    edit(field, to: String(repeating: "x", count: 20))

    XCTAssertEqual(field.stringValue.utf8.count, 12)
    XCTAssertEqual(last(), .text(String(repeating: "x", count: 12)))
  }

  func testEmailAndURLReturnStrings() throws {
    for (type, text) in [
      ("email", "user@example.com"), ("url", "https://example.com/doc#s2"),
    ] {
      let (widget, spec) = try widget(#""type": "\#(type)""#)
      let last = record(widget)

      edit(try XCTUnwrap(find(NSTextField.self, "question-q", in: widget.root)), to: text)

      XCTAssertEqual(received(spec, last()), .string(text), type)
    }

    // The URL field takes a formatter after its default is in it.
    for (type, text) in [("email", "a@b.co"), ("url", "https://example.com/")] {
      let (widget, _) = try widget(#""type": "\#(type)", "default": "\#(text)""#)
      let field = try XCTUnwrap(find(NSTextField.self, "question-q", in: widget.root))

      XCTAssertEqual(field.stringValue, text, type)
    }
  }

  /// Catches an email field cut at its `maxLength`, which could leave another valid address, and
  /// one that holds more than the result budget counted.
  func testAnEmailFieldIsCutOnlyAtItsAnswerCap() throws {
    let (widget, spec) = try widget(#""type": "email", "validate": {"maxLength": 5}"#)
    let last = record(widget)
    let field = try XCTUnwrap(find(NSTextField.self, "question-q", in: widget.root))
    let address = "someone.long@example.com.uk.ab"

    edit(field, to: address)

    XCTAssertEqual(field.stringValue, address)

    edit(field, to: "a@" + String(repeating: "b", count: 2000))

    XCTAssertEqual(field.stringValue.utf8.count, FormLimits.maxEmailAnswerBytes)
    XCTAssertEqual(received(spec, last()), .null)
  }

  /// Catches a URL field that cuts a long paste into another URL.
  func testAURLFieldKeepsAPasteItsAnswerCannotHold() throws {
    let (widget, spec) = try widget(#""type": "url""#)
    let last = record(widget)
    let field = try XCTUnwrap(find(NSTextField.self, "question-q", in: widget.root))
    let long = "https://example.com/" + String(repeating: "a", count: 5000)

    edit(field, to: long)

    XCTAssertEqual(field.stringValue, long)
    XCTAssertEqual(last(), .text(long))
    XCTAssertEqual(received(spec, last()), .null)
    XCTAssertEqual(
      FormChecker.verdict(spec.questions[0], try XCTUnwrap(last())),
      .invalid("Keep this under 4096 bytes."))
  }

  /// Types into the field through its field editor, as a paste does, so AppKit asks the field
  /// whether to take each edit. Catches an edit past the field's limit that is cut or half taken,
  /// a refusal that says nothing, and a notice that stays after the next edit.
  func testAURLFieldRefusesAnEditPastItsLimitWholeAndSaysSo() throws {
    let (widget, _) = try widget(#""type": "url""#)
    let last = record(widget)
    let field = try XCTUnwrap(find(NSTextField.self, "question-q", in: widget.root))
    let notice = try XCTUnwrap(find(NSTextField.self, "question-q-notice", in: widget.root))
    var announced: [String] = []

    (widget as? TextLineField)?.postAnnouncement = { announced.append($0) }

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled],
      backing: .buffered, defer: true)

    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(widget.root)

    defer { window.close() }

    XCTAssertTrue(window.makeFirstResponder(field))

    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    let kept = "https://example.com/"

    editor.insertText(kept, replacementRange: editor.selectedRange())

    XCTAssertEqual(field.stringValue, kept)
    XCTAssertTrue(notice.isHidden, "the notice takes room before any refusal")
    XCTAssertEqual(announced, [])

    let rest = String(repeating: "a", count: FormLimits.maxURLFieldBytes - kept.utf8.count)

    editor.insertText(rest + "a", replacementRange: editor.selectedRange())

    XCTAssertEqual(field.stringValue, kept)
    XCTAssertEqual(editor.selectedRange(), NSRange(location: kept.utf16.count, length: 0))
    XCTAssertEqual(last(), .text(kept))
    XCTAssertTrue(says(notice))
    XCTAssertEqual(announced, [TextLineField.editRefused])

    // The last byte the field takes.
    editor.insertText(rest, replacementRange: editor.selectedRange())

    XCTAssertEqual(field.stringValue, kept + rest)
    XCTAssertFalse(says(notice), "the notice outlived the next edit")
    XCTAssertFalse(notice.isHidden, "the fields below the notice move as it comes and goes")
  }

  /// A window that holds the widget, so its field takes a real field editor.
  private func host(_ widget: FieldWidget) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled],
      backing: .buffered, defer: true)

    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(widget.root)

    return window
  }

  private func says(_ notice: NSTextField) -> Bool {
    !notice.isHidden && notice.alphaValue == 1
  }

  /// Types each character into the field's editor, as the keyboard does.
  private func type(_ text: String, into field: NSTextField) throws -> NSTextView {
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)

    for character in text {
      editor.insertText(String(character), replacementRange: editor.selectedRange())
    }

    return editor
  }

  private func substitutions(_ editor: NSTextView) -> [Bool] {
    [
      editor.isAutomaticTextReplacementEnabled, editor.isAutomaticSpellingCorrectionEnabled,
      editor.isAutomaticQuoteSubstitutionEnabled, editor.isAutomaticDashSubstitutionEnabled,
      editor.isAutomaticLinkDetectionEnabled, editor.isAutomaticDataDetectionEnabled,
      editor.isAutomaticTextCompletionEnabled, editor.smartInsertDeleteEnabled,
    ]
  }

  /// A window whose shared field editor has every substitution on, as for a user who turned them
  /// all on. Fields of one window share that editor.
  private func hostWithSubstitutions(_ widgets: [FieldWidget]) throws -> NSWindow {
    let window = host(widgets[0])

    for widget in widgets.dropFirst() { window.contentView?.addSubview(widget.root) }

    let shared = try XCTUnwrap(window.fieldEditor(true, for: nil) as? NSTextView)

    shared.isAutomaticTextReplacementEnabled = true
    shared.isAutomaticSpellingCorrectionEnabled = true
    shared.isAutomaticQuoteSubstitutionEnabled = true
    shared.isAutomaticDashSubstitutionEnabled = true
    shared.isAutomaticLinkDetectionEnabled = true
    shared.isAutomaticDataDetectionEnabled = true
    shared.isAutomaticTextCompletionEnabled = true
    shared.smartInsertDeleteEnabled = true

    return window
  }

  /// Catches an address or URL field that the system rewrites as the user types, which would send
  /// another address than the one typed. A dash substitution always fires on `--`. A text
  /// replacement fires where the machine has one for `omw`, as a stock account does. A string
  /// field of the same window keeps the user's settings.
  func testAnEmailOrURLFieldKeepsItsTextAsTyped() throws {
    for (type, text) in [
      ("email", "a--b@omw "), ("url", "x:a--b?omw "),
    ] {
      let (address, _) = try widget(#""type": "\#(type)""#)
      let (prose, _) = try widget(#""type": "string""#)
      let window = try hostWithSubstitutions([address, prose])
      let field = try XCTUnwrap(find(NSTextField.self, "question-q", in: address.root))
      let other = try XCTUnwrap(find(NSTextField.self, "question-q", in: prose.root))

      defer { window.close() }

      XCTAssertEqual(field.isBezeled, other.isBezeled)
      XCTAssertEqual(field.isEditable, other.isEditable)
      XCTAssertEqual(field.isSelectable, other.isSelectable)
      XCTAssertTrue(window.makeFirstResponder(field))

      let editor = try self.type(text, into: field)

      // Runs the checking the editor would run on its own after a pause in typing.
      editor.checkTextInDocument(nil)

      XCTAssertEqual(field.stringValue, text, type)
      XCTAssertEqual(substitutions(editor), Array(repeating: false, count: 8), type)
      XCTAssertEqual(editor.enabledTextCheckingTypes, 0, type)

      XCTAssertTrue(window.makeFirstResponder(other))

      XCTAssertEqual(field.stringValue, text, "editing's end rewrote the \(type) field")

      let shared = try XCTUnwrap(other.currentEditor() as? NSTextView)

      XCTAssertEqual(substitutions(shared), Array(repeating: true, count: 8), type)
    }
  }

  /// Composes text as an input method does: marked first, then committed over the mark.
  private func compose(_ marked: String, committing text: String?, in editor: NSTextView) {
    editor.setMarkedText(
      marked, selectedRange: NSRange(location: marked.utf16.count, length: 0),
      replacementRange: editor.selectedRange())

    if let text {
      editor.insertText(text, replacementRange: editor.markedRange())
    } else {
      editor.unmarkText()
    }
  }

  /// Catches a composition that ends past the limit and leaves part of itself in the field, while
  /// the notice says the edit was not made.
  func testAURLFieldRefusesAWholeCompositionThatEndsPastItsLimit() throws {
    let (widget, _) = try widget(#""type": "url""#)
    let last = record(widget)
    let window = host(widget)
    let field = try XCTUnwrap(find(NSTextField.self, "question-q", in: widget.root))
    let notice = try XCTUnwrap(find(NSTextField.self, "question-q-notice", in: widget.root))
    var announced: [String] = []

    defer { window.close() }

    (widget as? TextLineField)?.postAnnouncement = { announced.append($0) }

    XCTAssertTrue(window.makeFirstResponder(field))

    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    let kept = "x:" + String(repeating: "a", count: FormLimits.maxURLFieldBytes - 4)

    editor.insertText(kept, replacementRange: editor.selectedRange())

    // A commit within the limit is taken.
    compose("k", committing: "b", in: editor)

    XCTAssertEqual(field.stringValue, kept + "b")
    XCTAssertEqual(announced, [])

    editor.insertText("", replacementRange: NSRange(location: kept.utf16.count, length: 1))

    // Marked text reaches the limit, and the character it commits passes it.
    compose("ka", committing: "\u{6F22}", in: editor)

    XCTAssertFalse(editor.hasMarkedText())
    XCTAssertEqual(field.stringValue, kept)
    XCTAssertEqual(last(), .text(kept))
    XCTAssertTrue(says(notice))
    XCTAssertEqual(announced, [TextLineField.editRefused])

    // Marked text past the limit, committed as it stands.
    compose("kana", committing: nil, in: editor)

    XCTAssertFalse(editor.hasMarkedText())
    XCTAssertEqual(field.stringValue, kept)
    XCTAssertEqual(last(), .text(kept))
    XCTAssertEqual(announced.count, 2)

    // A composition over a selection gives the selected text back.
    editor.setSelectedRange(NSRange(location: 0, length: 2))
    compose("ka", committing: "\u{6F22}\u{6F22}\u{6F22}", in: editor)

    XCTAssertEqual(field.stringValue, kept)
    XCTAssertEqual(announced.count, 3)

    // Undo after a refusal works from text that is still there.
    editor.undoManager?.undo()

    XCTAssertLessThanOrEqual(field.stringValue.utf8.count, FormLimits.maxURLFieldBytes)
  }

  func testIntegerAndNumberReturnNumbers() throws {
    let (integer, integerSpec) = try widget(#""type": "integer""#)
    let integerLast = record(integer)

    edit(try XCTUnwrap(find(NSTextField.self, "question-q", in: integer.root)), to: " 42 ")

    XCTAssertEqual(received(integerSpec, integerLast()), .integer(42))

    let (number, numberSpec) = try widget(#""type": "number""#)
    let numberLast = record(number)

    edit(try XCTUnwrap(find(NSTextField.self, "question-q", in: number.root)), to: "-2.5")

    XCTAssertEqual(received(numberSpec, numberLast()), .number(-2.5))
  }

  /// Catches a boolean that has two states when it has no default, which cannot say "no answer",
  /// and one that has three when it has a default.
  func testBooleanHasThreeStatesWithoutADefaultAndTwoWithOne() throws {
    let (open, openSpec) = try widget(#""type": "boolean""#)
    let openLast = record(open)
    let box = try XCTUnwrap(find(NSButton.self, "question-q", in: open.root))

    XCTAssertEqual(box.state, .mixed)
    XCTAssertEqual(received(openSpec, .unanswered), .null)

    var seen: Set<NSControl.StateValue> = []

    for _ in 0..<3 {
      box.performClick(nil)
      seen.insert(box.state)

      switch box.state {
      case .on: XCTAssertEqual(openLast(), .boolean(true))
      case .off: XCTAssertEqual(openLast(), .boolean(false))
      default: XCTAssertEqual(openLast(), .unanswered)
      }
    }

    XCTAssertEqual(seen, [.on, .off, .mixed])

    let (fixed, _) = try widget(#""type": "boolean", "default": false"#)
    let fixedBox = try XCTUnwrap(find(NSButton.self, "question-q", in: fixed.root))

    XCTAssertEqual(fixedBox.state, .off)

    fixedBox.performClick(nil)
    fixedBox.performClick(nil)

    XCTAssertEqual(fixedBox.state, .off)
  }

  func testAFewChoicesShowAsRadiosAndOtherReturnsTheTypedText() throws {
    let (widget, spec) = try widget(
      #""type": "choice", "choices": [{"value": "red"}, {"value": "green"}], "other": true"#)
    let last = record(widget)
    let green = try XCTUnwrap(find(NSButton.self, "question-q-choice-1", in: widget.root))

    green.performClick(nil)

    XCTAssertEqual(received(spec, last()), .string("green"))

    let other = try XCTUnwrap(find(NSButton.self, "question-q-choice-other", in: widget.root))

    other.performClick(nil)
    edit(try XCTUnwrap(find(NSTextField.self, "question-q-other", in: widget.root)), to: "teal")

    XCTAssertEqual(received(spec, last()), .record(["other": .string("teal")]))
    XCTAssertEqual(green.state, .off)
  }

  /// Catches a long choice list that stays a column of radios, and a popup that cannot say "no
  /// answer". Six choices show in a pop-up that starts on its placeholder.
  func testManyChoicesShowInAPopupThatStartsUnanswered() throws {
    let (widget, spec) = try widget(
      #""type": "choice", "choices": [{"value": "a"}, {"value": "b"}, {"value": "c"}, {"value": "d"}, {"value": "e"}, {"value": "f"}]"#
    )
    let last = record(widget)
    let popup = try XCTUnwrap(find(NSPopUpButton.self, "question-q", in: widget.root))

    XCTAssertEqual(popup.titleOfSelectedItem, "Choose\u{2026}")
    XCTAssertEqual(received(spec, .unanswered), .null)

    popup.selectItem(at: 3)
    _ = popup.target?.perform(popup.action, with: popup)

    XCTAssertEqual(received(spec, last()), .string("c"))

    popup.selectItem(at: 0)
    _ = popup.target?.perform(popup.action, with: popup)

    XCTAssertEqual(last(), .unanswered)
  }

  /// Catches a pop-up that shows a real choice while its answer is empty. Clearing an optional
  /// choice that has a default returns the pop-up to its placeholder, so what shows is what the
  /// script receives.
  func testClearingAnOptionalPopUpShowsThePlaceholderNotAChoice() throws {
    let (widget, _) = try widget(
      #""type": "choice", "choices": [{"value": "a"}, {"value": "b"}, {"value": "c"}, {"value": "d"}, {"value": "e"}, {"value": "f"}], "default": "b""#
    )
    let last = record(widget)
    let popup = try XCTUnwrap(find(NSPopUpButton.self, "question-q", in: widget.root))

    XCTAssertEqual(popup.titleOfSelectedItem, "b")

    try XCTUnwrap(find(NSButton.self, "question-q-clear", in: widget.root)).performClick(nil)

    XCTAssertEqual(popup.titleOfSelectedItem, "Choose\u{2026}")
    XCTAssertEqual(last(), .unanswered)
  }

  func testAChoiceDefaultFillsTheSelection() throws {
    let (widget, _) = try widget(
      #""type": "choice", "choices": [{"value": "a"}, {"value": "b"}], "default": "b""#)
    let radio = try XCTUnwrap(find(NSButton.self, "question-q-choice-1", in: widget.root))

    XCTAssertEqual(radio.state, .on)
  }

  private func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
    ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
  }

  private func shows(_ text: String, in view: NSView) -> Bool {
    views(NSTextField.self, in: view).contains { $0.stringValue == text && !$0.isHidden }
  }

  private func button(_ identifier: String, in widget: FieldWidget) throws -> NSButton {
    try XCTUnwrap(find(NSButton.self, identifier, in: widget.root), identifier)
  }

  private func choose(_ index: Int, in popup: NSPopUpButton) {
    popup.selectItem(at: index)
    _ = popup.target?.perform(popup.action, with: popup)
  }

  /// Choices valued `a`, `v1`, `v2`, and so on, each labeled apart from its value.
  private static func objects(_ count: Int, detailed: Bool) -> String {
    let choices = (0..<count).map { index in
      let value = index == 0 ? "a" : "v\(index)"
      let detail = detailed ? #", "detail": "About \#(index)""# : ""

      return #"{"value": "\#(value)", "label": "Choice \#(index)"\#(detail)}"#
    }

    return "[" + choices.joined(separator: ",") + "]"
  }

  /// Catches a radio or checkbox that shows the value, loses its detail, or gives VoiceOver the
  /// label alone. A detail rides on the accessibility title, since the form owns the help.
  func testRadiosAndCheckboxesShowLabelsWithTheirDetails() throws {
    for type in ["choice", "multi"] {
      let (widget, _) = try widget(
        #""type": "\#(type)", "choices": [{"value": "eu", "label": "Europe", "detail": "Closest."}, {"value": "us", "label": "America"}]"#
      )
      let detailed = try button("question-q-choice-0", in: widget)
      let plain = try button("question-q-choice-1", in: widget)

      XCTAssertEqual(detailed.title, "Europe", type)
      XCTAssertEqual(plain.title, "America", type)
      XCTAssertTrue(shows("Closest.", in: widget.root), type)
      XCTAssertEqual(detailed.accessibilityTitle(), "Europe, Closest.", type)
    }
  }

  /// Catches a pop-up that shows values, drops a subtitle, or keeps a detail under the closed
  /// pop-up that belongs to nothing. The line is empty on the placeholder and on Other, and holds
  /// its place there, so the fields below do not move.
  func testAPopUpShowsLabelsSubtitlesAndTheSelectedDetail() throws {
    let (widget, spec) = try widget(
      #""type": "choice", "other": true, "choices": \#(Self.objects(6, detailed: true))"#)
    let last = record(widget)
    let popup = try XCTUnwrap(find(NSPopUpButton.self, "question-q", in: widget.root))
    let line = try XCTUnwrap(find(NSTextField.self, "question-q-choice-detail", in: widget.root))

    XCTAssertEqual(popup.item(at: 1)?.title, "Choice 0")
    XCTAssertEqual(popup.item(at: 1)?.subtitle, "About 0")
    XCTAssertNil(popup.item(at: 0)?.subtitle)
    let held = line.fittingSize.height

    XCTAssertEqual(line.stringValue, "")
    XCTAssertFalse(line.isHidden)
    XCTAssertGreaterThan(held, 0)

    choose(3, in: popup)

    XCTAssertEqual(line.stringValue, "About 2")
    XCTAssertEqual(line.fittingSize.height, held, "a one-line detail moved the fields below")
    XCTAssertEqual(received(spec, last()), .string("v2"))

    choose(popup.numberOfItems - 1, in: popup)

    XCTAssertEqual(line.stringValue, "", "Other kept the last choice's detail")
    XCTAssertFalse(line.isHidden)
    XCTAssertEqual(line.fittingSize.height, held, "the empty line gave up its place")

    choose(3, in: popup)
    choose(0, in: popup)

    XCTAssertEqual(line.stringValue, "", "the placeholder kept a detail")
  }

  /// Catches a label merged into the placeholder's or the Other item, which adding by title does.
  func testALabelEqualToThePlaceholderOrOtherKeepsItsOwnItem() throws {
    let (widget, spec) = try widget(
      #""type": "choice", "other": true, "choices": [{"value": "p", "label": "Choose…"}, {"value": "o", "label": "Other…"}, {"value": "c"}, {"value": "d"}, {"value": "e"}, {"value": "f"}]"#
    )
    let last = record(widget)
    let popup = try XCTUnwrap(find(NSPopUpButton.self, "question-q", in: widget.root))

    XCTAssertEqual(popup.itemArray.filter { !$0.isSeparatorItem }.count, 8)
    XCTAssertEqual(Array(popup.itemTitles.prefix(3)), ["Choose…", "Choose…", "Other…"])

    choose(1, in: popup)

    XCTAssertEqual(received(spec, last()), .string("p"))

    choose(2, in: popup)

    XCTAssertEqual(received(spec, last()), .string("o"))
  }

  /// Catches a free-text default that never reaches the field, so the user submits an empty one.
  func testAFreeTextDefaultShowsInTheOtherField() throws {
    for (type, value, answer) in [
      ("choice", #"{"other": "Mine"}"#, FormAnswer.choice(.other("Mine"))),
      ("multi", #"[{"other": "Mine"}, "a"]"#, .choices([.value("a"), .other("Mine")])),
    ] {
      for count in [2, 9] {
        let (widget, spec) = try widget(
          #""type": "\#(type)", "other": true, "choices": \#(Self.objects(count, detailed: false)), "default": \#(value)"#
        )
        let field = try XCTUnwrap(find(NSTextField.self, "question-q-other", in: widget.root))

        XCTAssertEqual(field.stringValue, "Mine", "\(type) \(count)")
        XCTAssertTrue(field.isEnabled, "\(type) \(count)")
        XCTAssertEqual(
          FormSession(spec: spec, timeZone: FormClock.fixed().timeZone).answer(for: "q"), answer,
          "\(type) \(count)")
      }
    }
  }

  /// Catches a free text that a `multi` loses, sends while unchecked or empty, or does not count
  /// against the entries the question takes.
  func testAMultiTakesAFreeTextBesideItsChoices() throws {
    let (widget, spec) = try widget(
      #""type": "multi", "other": true, "choices": [{"value": "a"}, {"value": "b"}], "validate": {"maxItems": 2}"#
    )
    let last = record(widget)
    let other = try button("question-q-choice-other", in: widget)
    let a = try button("question-q-choice-0", in: widget)
    let b = try button("question-q-choice-1", in: widget)
    let field = try XCTUnwrap(find(NSTextField.self, "question-q-other", in: widget.root))

    XCTAssertFalse(field.isEnabled)

    other.performClick(nil)

    XCTAssertTrue(field.isEnabled)
    XCTAssertEqual(last(), .unanswered, "an empty free text was an entry")

    b.performClick(nil)

    XCTAssertTrue(a.isEnabled, "a checked Other with no text took an entry")

    edit(field, to: "mine")

    XCTAssertFalse(a.isEnabled, "a free text took no entry")
    XCTAssertEqual(
      received(spec, last()), .array([.string("b"), .record(["other": .string("mine")])]))

    other.performClick(nil)

    XCTAssertEqual(last(), .choices([.value("b")]))
    XCTAssertTrue(a.isEnabled)
  }

  /// Catches a checked Other with no text that blocks a choice, though it sends nothing, and a
  /// field that then takes a free text past the entry cap.
  func testAnEmptyOtherNeitherBlocksAChoiceNorPassesTheCap() throws {
    let (widget, _) = try widget(
      #""type": "multi", "other": true, "choices": [{"value": "a"}, {"value": "b"}], "validate": {"maxItems": 1}"#
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.contentView = widget.root

    let last = record(widget)
    let other = try button("question-q-choice-other", in: widget)
    let a = try button("question-q-choice-0", in: widget)
    let field = try XCTUnwrap(find(NSTextField.self, "question-q-other", in: widget.root))

    other.performClick(nil)

    XCTAssertNotNil(field.currentEditor())
    XCTAssertTrue(a.isEnabled)

    a.performClick(nil)

    XCTAssertEqual(last(), .choices([.value("a")]))
    XCTAssertFalse(field.isEnabled, "the field would take an entry past the cap")
    XCTAssertNil(field.currentEditor(), "a disabled field still takes keys")
    XCTAssertTrue(other.isEnabled, "Other cannot be unchecked")

    a.performClick(nil)

    XCTAssertTrue(field.isEnabled)

    edit(field, to: "mine")

    XCTAssertFalse(a.isEnabled)

    edit(field, to: "")

    XCTAssertTrue(a.isEnabled)
  }

  /// Catches a pop-up with no details that keeps a blank line under it.
  func testAPopUpWithNoDetailsHasNoDetailLine() throws {
    let (widget, _) = try widget(
      #""type": "choice", "choices": \#(Self.objects(6, detailed: false))"#)

    XCTAssertNil(find(NSTextField.self, "question-q-choice-detail", in: widget.root))
  }

  /// Catches a `multi` with `other` that stops one entry short of all its choices and the free
  /// text, or a budget that counts fewer entries than the widget sends.
  func testEveryChoiceAndTheFreeTextComeBack() throws {
    let count = FormLimits.maxChoices
    let (widget, spec) = try widget(
      #""type": "multi", "other": true, "choices": \#(Self.objects(count, detailed: false))"#)
    let last = record(widget)

    for index in 0..<count {
      try button("question-q-choice-\(index)", in: widget).performClick(nil)
    }

    try button("question-q-choice-other", in: widget).performClick(nil)
    edit(try XCTUnwrap(find(NSTextField.self, "question-q-other", in: widget.root)), to: "x")

    guard case .array(let entries)? = received(spec, last()) else { return XCTFail("no list") }

    XCTAssertEqual(entries.count, count + 1)
    XCTAssertEqual(entries.last, .record(["other": .string("x")]))
    XCTAssertEqual(spec.questions[0].answerEntryLimit, count + 1)
  }

  /// Catches a detail that falls outside the scroll box of a long `multi`, where the user cannot
  /// reach it.
  func testALongMultiKeepsEveryChoiceAndDetailInItsScrollBox() throws {
    let count = MultiField.inlineLimit + 1
    let (widget, _) = try widget(
      #""type": "multi", "choices": \#(Self.objects(count, detailed: true))"#)
    let scroll = try XCTUnwrap(views(NSScrollView.self, in: widget.root).first)
    let document = try XCTUnwrap(scroll.documentView)

    for index in 0..<count {
      XCTAssertNotNil(find(NSButton.self, "question-q-choice-\(index)", in: document), "\(index)")
      XCTAssertTrue(shows("About \(index)", in: document), "\(index)")
    }
  }

  /// Catches a multi answer out of order, and a box that lets the user pick past the entry cap.
  func testMultiReturnsTheChoicesInOrderAndStopsAtItsLimit() throws {
    let (widget, spec) = try widget(
      #""type": "multi", "choices": [{"value": "a"}, {"value": "b"}, {"value": "c"}], "validate": {"maxItems": 2}"#
    )
    let last = record(widget)
    let boxes = try (0..<3).map {
      try XCTUnwrap(find(NSButton.self, "question-q-choice-\($0)", in: widget.root))
    }

    boxes[2].performClick(nil)
    boxes[0].performClick(nil)

    XCTAssertEqual(received(spec, last()), .array([.string("a"), .string("c")]))
    XCTAssertFalse(boxes[1].isEnabled)

    boxes[0].performClick(nil)

    XCTAssertTrue(boxes[1].isEnabled)
    XCTAssertEqual(last(), .choices([.value("c")]))
  }

  func testColorReturnsSRGBWithAlpha() throws {
    let (widget, spec) = try widget(#""type": "color""#)
    let last = record(widget)
    let well = try XCTUnwrap(find(NSColorWell.self, "question-q", in: widget.root))

    XCTAssertEqual(received(spec, .unanswered), .null)

    well.color = NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 0.5)
    _ = well.target?.perform(well.action, with: well)

    XCTAssertEqual(received(spec, last()), .string("#ff800080"))
  }

  func testAColorDefaultShowsInTheWell() throws {
    let (widget, _) = try widget(##""type": "color", "default": "#336699""##)
    let well = try XCTUnwrap(find(NSColorWell.self, "question-q", in: widget.root))
    let srgb = try XCTUnwrap(well.color.usingColorSpace(.sRGB))

    XCTAssertEqual(srgb.redComponent, 0.2, accuracy: 0.001)
    XCTAssertEqual(srgb.greenComponent, 0.4, accuracy: 0.001)
    XCTAssertEqual(srgb.blueComponent, 0.6, accuracy: 0.001)
  }

  /// Catches the panel's completion mishandling what the open panel returns, which no UI test can
  /// drive since the panel runs out of process. It calls the function the completion handler
  /// calls, with the response and URLs the panel would hand back. It cannot prove that the panel
  /// opens, which `testEscapeClosesTheFilePanelBeforeItCancels` does.
  func testThePanelsCompletionShapesTheFileAnswer() throws {
    let (single, singleSpec) = try widget(#""type": "file""#)
    let singleLast = record(single)
    let singleField = try XCTUnwrap(single as? FileField)

    singleField.panelDidEnd(.OK, urls: [URL(fileURLWithPath: "/tmp/a.txt")])

    XCTAssertEqual(received(singleSpec, singleLast()), .string("/tmp/a.txt"))

    let (many, manySpec) = try widget(
      #""type": "file", "multiple": true, "validate": {"maxItems": 2}"#)
    let manyLast = record(many)
    let manyField = try XCTUnwrap(many as? FileField)

    manyField.panelDidEnd(
      .OK, urls: ["/tmp/a", "/tmp/b", "/tmp/c"].map { URL(fileURLWithPath: $0) })

    XCTAssertEqual(received(manySpec, manyLast()), .array([.string("/tmp/a"), .string("/tmp/b")]))

    let summary = try XCTUnwrap(find(NSTextField.self, "question-q-paths", in: many.root))

    XCTAssertTrue(summary.stringValue.contains("1 more not kept"), summary.stringValue)
    XCTAssertTrue(summary.stringValue.contains("at most 2"), summary.stringValue)

    for mode in ["directory", "save"] {
      let (widget, spec) = try widget(#""type": "file", "mode": "\#(mode)""#)
      let last = record(widget)

      try XCTUnwrap(widget as? FileField).panelDidEnd(
        .OK, urls: [URL(fileURLWithPath: "/tmp/\(mode)")])

      XCTAssertEqual(received(spec, last()), .string("/tmp/\(mode)"), mode)
    }
  }

  /// Catches a cancelled panel that clears or replaces an answer already chosen, or reports a
  /// change. The answer and the summary stay as they were.
  func testACancelledPanelLeavesTheFileAnswerAlone() throws {
    let (widget, spec) = try widget(#""type": "file""#)
    var changes = 0
    var last: FormAnswer?

    widget.onChange = {
      changes += 1
      last = $0
    }

    let field = try XCTUnwrap(widget as? FileField)

    field.panelDidEnd(.OK, urls: [URL(fileURLWithPath: "/tmp/a")])
    field.panelDidEnd(.cancel, urls: [URL(fileURLWithPath: "/tmp/other")])

    let summary = try XCTUnwrap(find(NSTextField.self, "question-q-paths", in: widget.root))

    XCTAssertEqual(changes, 1, "a cancelled panel reported a change")
    XCTAssertEqual(received(spec, last), .string("/tmp/a"))
    XCTAssertEqual(summary.stringValue, "/tmp/a")
  }

  /// Catches the file panel's modes and types drifting from the spec. The panel itself runs in
  /// the user's process, so the UI test opens it.
  func testTheFileButtonNamesWhatItPicks() throws {
    for (body, title) in [
      (#""type": "file""#, "Choose file\u{2026}"),
      (#""type": "file", "mode": "directory""#, "Choose folder\u{2026}"),
      (#""type": "file", "mode": "save""#, "Choose where to save\u{2026}"),
      (#""type": "file", "multiple": true"#, "Choose files\u{2026}"),
    ] {
      let (widget, _) = try widget(body)
      let button = try XCTUnwrap(find(NSButton.self, "question-q", in: widget.root))

      XCTAssertEqual(button.title, title)
    }
  }
}
