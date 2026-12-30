import CJanet
import ControllerPackage
import Darwin
import Foundation
import ScriptWire
import TextViewerModel
import XCTest

@testable import ScriptRuntime

/// The presenter example, run as the real file in the real Janet shim against a host that answers
/// each call from a script. A synthetic deck goes in as the input file, and the calls the host saw
/// come out: the layouts it was asked for, each slide it was sent, and each status message.
///
/// These cases prove the deck rules, the start checks, the layout and refusal flow, and the
/// command loop. They cannot prove what the app does with a layout or a slide, which the package
/// tests of those parts and `PresentationUITests` prove.
final class PresenterExampleTests: XCTestCase {
  // MARK: The rig

  private enum Reply {
    case value(ScriptValue)
    case failure(ScriptFailureKind, String)
    case interrupted
  }

  private final class Rig {
    var calls: [ScriptCall] = []
    var statuses: [(level: ScriptStatusLevel, text: String)] = []

    /// The mode each `list-windows` call reports. The last one repeats.
    var modes = ["remote-controlled"]
    var modeCalls = 0

    /// The answer to each layout request. The last one repeats.
    var layouts: [Reply] = [PresenterExampleTests.placed]
    var layoutCalls = 0
    var placement: Reply = .value(.record(["outcome": .string("one-display")]))

    /// The answers to `unzoom-pane` and `zoom-pane`. They start as a window that nothing zooms.
    var unzoom: Reply = .value(.record(["outcome": .string("not-zoomed")]))
    var zoom: Reply = .value(.record(["outcome": .string("zoomed")]))
    var notesWindow: Reply = .value(
      .record([
        "outcome": .string("full-screen"),
        "window-id": .string("w:2"),
        "panes": .array([.record(["pane-id": .string("p:notes"), "tab-id": .string("t:notes")])]),
      ]))

    /// The answer to each `show-markdown`. The last one repeats.
    var sends: [Reply] = [.value(.record(["handle": .string("h1")]))]
    var sendCalls = 0

    /// The answer to each read of command events after the first. A read past the end fails as
    /// ended, as a run that ends does.
    var reads: [Reply] = []
    var readCalls = 0

    var timeouts: [UInt32] = []

    /// The seconds each successful read of command events sees on the presenter's clock. The last
    /// one repeats, so a test that never sets it never lets a typed number expire.
    var clock: [Double] = [0]

    func next(_ replies: [Reply], _ index: Int) -> Reply {
      replies[min(index, replies.count - 1)]
    }
  }

  private static let placed: Reply = .value(
    .record([
      "window-id": .string("w:1"),
      "panes": .array([
        .record(["window-id": .string("w:1"), "pane-id": .string("p:1"), "tab-id": .string("t:1")]),
        .record(["window-id": .string("w:1"), "pane-id": .string("p:2"), "tab-id": .string("t:2")]),
      ]),
    ]))

  private static let commandNames = [
    "next-slide", "previous-slide", "stop-presentation", "zoom-slide", "go-to-slide",
    "jump-to-typed-slide", "clear-typed-slide", "first-slide", "last-slide",
  ]

  private static func events(_ names: [String], input: String = "palette") -> Reply {
    .value(
      .record([
        "events": .array(
          names.map {
            .record(["name": .string($0), "pane": .string("p:2"), "input": .string(input)])
          }),
        "cursor": .integer(UInt64(names.count)), "dropped": .integer(0),
        "commands": .array(
          Self.commandNames.map { .string($0) }),
      ]))
  }

  /// Events that each carry their own input, as a key press or the palette does.
  private static func keyed(_ presses: [(name: String, input: String)]) -> Reply {
    .value(
      .record([
        "events": .array(
          presses.map {
            .record(["name": .string($0.name), "pane": .string("p:2"), "input": .string($0.input)])
          }),
        "cursor": .integer(UInt64(presses.count)), "dropped": .integer(0),
        "commands": .array(Self.commandNames.map { .string($0) }),
      ]))
  }

  private static func quiet() -> Reply {
    .value(
      .record([
        "events": .array([]), "cursor": .integer(0), "dropped": .integer(0),
        "commands": .array(
          Self.commandNames.map { .string($0) }),
      ]))
  }

  private static let callback:
    @convention(c) (
      UnsafeMutableRawPointer?, UnsafePointer<UInt8>?, Int,
      UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, UnsafeMutablePointer<Int>?,
      UnsafeMutablePointer<CChar>?, Int
    ) -> Int32 = { userdata, request, length, reply, replyLength, error, capacity in
      guard let userdata, let request, let reply, let replyLength else { return 1 }

      let rig = Unmanaged<Rig>.fromOpaque(userdata).takeUnretainedValue()
      var reader = ByteReader(Data(UnsafeBufferPointer(start: request, count: length)))

      guard let call = try? ScriptCall.decode(from: &reader) else { return 1 }

      rig.calls.append(call)

      let answer: Reply

      switch call {
      case .listWindows:
        let mode = rig.modes[min(rig.modeCalls, rig.modes.count - 1)]

        rig.modeCalls += 1
        answer = .value(
          .array([
            .record([
              "window-id": .string("w:1"), "pane-id": .string("p:1"), "control": .string(mode),
            ])
          ]))

      case .requestLayout:
        answer = rig.next(rig.layouts, rig.layoutCalls)
        rig.layoutCalls += 1

      case .placeWindow:
        answer = rig.placement

      case .openWindow:
        answer = rig.notesWindow

      case .unzoomPane:
        answer = rig.unzoom

      case .zoomPane:
        answer = rig.zoom

      case .sendCommand:
        answer = rig.next(rig.sends, rig.sendCalls)
        rig.sendCalls += 1

      case .readCommandEvents(let cursor, let timeout):
        if cursor == nil {
          answer = PresenterExampleTests.quiet()
        } else {
          rig.timeouts.append(timeout)

          answer =
            rig.readCalls < rig.reads.count
            ? rig.reads[rig.readCalls] : .failure(.ended, "the run ended")
          rig.readCalls += 1
        }

      default:
        answer = .value(.null)
      }

      switch answer {
      case .interrupted:
        return Int32(UNITERM_JANET_CALL_INTERRUPTED)

      case .failure(let kind, let text):
        if let error, capacity > 0 { _ = strlcpy(error, text, capacity) }

        return Int32(UNITERM_JANET_APP_FAILURE_BASE) + Int32(kind.rawValue)

      case .value(let value):
        guard let bytes = try? value.encoded(), let memory = malloc(bytes.count) else { return 1 }

        bytes.copyBytes(to: memory.assumingMemoryBound(to: UInt8.self), count: bytes.count)
        reply.pointee = memory.assumingMemoryBound(to: UInt8.self)
        replyLength.pointee = bytes.count

        return 0
      }
    }

  private static let statusCallback:
    @convention(c) (
      UnsafeMutableRawPointer?, Int32, UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<CChar>?,
      Int
    ) -> Int32 = { userdata, level, text, length, _, _ in
      guard let userdata, let text else { return 1 }

      let rig = Unmanaged<Rig>.fromOpaque(userdata).takeUnretainedValue()
      let body = String(decoding: UnsafeBufferPointer(start: text, count: length), as: UTF8.self)

      rig.statuses.append((ScriptStatusLevel(rawValue: UInt8(level)) ?? .info, body))

      return 0
    }

  private struct Outcome {
    let status: uniterm_script_status
    let failure: String
    let out: String
    let err: String
  }

  private static let folder = "/Users/synthetic/talk"

  private static var exampleURL: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("examples/presenter")
  }

  private static func example() throws -> Data {
    try Data(contentsOf: exampleURL.appendingPathComponent("presenter.janet"))
  }

  private func capture(_ body: () -> Void) -> (out: String, err: String) {
    let outPath = NSTemporaryDirectory() + "presenter-out-\(UUID().uuidString)"
    let errPath = NSTemporaryDirectory() + "presenter-err-\(UUID().uuidString)"

    defer {
      try? FileManager.default.removeItem(atPath: outPath)
      try? FileManager.default.removeItem(atPath: errPath)
    }

    fflush(stdout)
    fflush(stderr)

    let savedOut = dup(1)
    let savedErr = dup(2)
    let outFile = open(outPath, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
    let errFile = open(errPath, O_WRONLY | O_CREAT | O_TRUNC, 0o600)

    dup2(outFile, 1)
    dup2(errFile, 2)

    body()

    fflush(stdout)
    fflush(stderr)
    dup2(savedOut, 1)
    dup2(savedErr, 2)

    for descriptor in [savedOut, savedErr, outFile, errFile] { close(descriptor) }

    return (
      (try? String(contentsOfFile: outPath, encoding: .utf8)) ?? "",
      (try? String(contentsOfFile: errPath, encoding: .utf8)) ?? ""
    )
  }

  @discardableResult
  private func run(
    deck: String, folder: String = PresenterExampleTests.folder, rig: Rig,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> Outcome {
    let ticks = rig.clock.map { String($0) }.joined(separator: " ")
    let hook =
      "(import uniterm)\n(setdyn :presenter-pause (fn [s] (print \"paused \" s) (flush)))\n"
      + "(def test-ticks @[\(ticks)])\n"
      + "(setdyn :presenter-clock (fn [] (def t (first test-ticks))"
      + " (when (> (length test-ticks) 1) (array/remove test-ticks 0)) t))\n"
    let text = try XCTUnwrap(String(data: try Self.example(), encoding: .utf8))
      .replacingOccurrences(of: "(import uniterm)\n", with: hook)
    let source = Array(text.utf8)
    var failure = uniterm_script_failure()
    var status = UNITERM_SCRIPT_OK

    let captured = capture {
      withExtendedLifetime(rig) {
        var host = uniterm_host(
          userdata: Unmanaged.passUnretained(rig).toOpaque(), post_status: Self.statusCallback,
          call: Self.callback)
        let bytes = Array(deck.utf8)

        status = source.withUnsafeBufferPointer { code in
          bytes.withUnsafeBufferPointer { text in
            folder.withCString { path in
              var input = uniterm_input()

              input.kind = Int32(UNITERM_INPUT_TEXT)
              input.text = text.baseAddress
              input.text_length = text.count
              input.folder = path
              input.name = path

              return uniterm_janet_run_declared(
                &host, "presenter.janet", code.baseAddress, code.count,
                uniterm_janet_default_sandbox, nil, 0, &input, &failure)
            }
          }
        }
      }
    }

    let message = withUnsafeBytes(of: failure.message) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }

    return Outcome(status: status, failure: message, out: captured.out, err: captured.err)
  }

  /// The text of every `show-markdown` the host saw, with its other arguments.
  private func shown(_ rig: Rig) -> [(text: String, style: String?, folder: String?, bytes: Int)] {
    rig.calls.compactMap { call in
      guard case .sendCommand(_, _, _, let command, let arguments) = call,
        command == "show-markdown",
        let object = try? JSONSerialization.jsonObject(with: Data(arguments.utf8))
          as? [String: Any]
      else { return nil }

      return (
        object["text"] as? String ?? "", object["style"] as? String,
        object["base-folder"] as? String, arguments.utf8.count
      )
    }
  }

  private func layouts(_ rig: Rig) -> [[String: Any]] {
    rig.calls.compactMap { call in
      guard case .requestLayout(_, let layout) = call else { return nil }

      return (try? JSONSerialization.jsonObject(with: Data(layout.utf8))) as? [String: Any]
    }
  }

  /// The slides of a deck, in order. The run steps forward through the whole deck and stops.
  private func slides(
    of deck: String, file: StaticString = #filePath, line: UInt = #line
  ) throws -> [String] {
    let rig = Rig()

    rig.reads = [
      Self.events(
        Array(repeating: "next-slide", count: 400) + ["stop-presentation"], input: "right")
    ]

    let outcome = try run(deck: deck, rig: rig)

    XCTAssertEqual(
      outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err, file: file, line: line)

    return shown(rig).map(\.text)
  }

  private func assertSlides(
    _ deck: String, _ expected: [String], file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertEqual(try slides(of: deck, file: file, line: line), expected, file: file, line: line)
  }

  /// A deck refused at start. Nothing opened, and the details printed.
  private func refusal(
    _ deck: String, file: StaticString = #filePath, line: UInt = #line
  ) throws -> (outcome: Outcome, rig: Rig) {
    let rig = Rig()
    let outcome = try run(deck: deck, rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_RUNTIME_ERROR, file: file, line: line)
    XCTAssertTrue(layouts(rig).isEmpty, "a pane was asked for", file: file, line: line)
    XCTAssertTrue(shown(rig).isEmpty, file: file, line: line)

    return (outcome, rig)
  }

  // MARK: The file itself

  /// Catches an example that the lint reports on, a declaration the app would not read, or a
  /// command or key that drifts from the ones the presenter documents. The lint is the command
  /// users run, `uniterm lint`.
  func testTheExampleLintsCleanAndDeclaresTheDocumentedCommands() throws {
    let url = Self.exampleURL.appendingPathComponent("presenter.janet")
    let data = try Self.example()

    XCTAssertEqual(ScriptLintCommand.run(arguments: [url.path]), 0)

    guard case .report(let findings, _) = ScriptLint.lint(data) else {
      return XCTFail("the lint could not read the example")
    }

    XCTAssertEqual(findings.map(\.message), [])

    guard case .declared(let json) = DeclaredScript.read(data) else {
      return XCTFail("the example declares nothing")
    }

    let declared = try FileDeclaration.parse(json)

    XCTAssertTrue(declared.takesInputFile)

    let set = try XCTUnwrap(declared.permissions.compactMap(\.commandSet).first)

    XCTAssertEqual(
      set.commands.map(\.name),
      [
        "next-slide", "previous-slide", "stop-presentation", "zoom-slide", "go-to-slide",
        "jump-to-typed-slide", "clear-typed-slide", "first-slide", "last-slide",
      ])
    XCTAssertEqual(
      set.commands.map(\.title),
      [
        "Next Slide", "Previous Slide", "Stop Presentation", "Zoom Slide", "Go to Slide",
        "Jump to Typed Slide", "Clear Typed Slide", "First Slide", "Last Slide",
      ])
    XCTAssertEqual(
      set.commands[0].keys.map(\.spelling), ["right", "down", "page-down", "space"])
    XCTAssertEqual(set.commands[1].keys.map(\.spelling), ["left", "up", "page-up"])
    XCTAssertEqual(set.commands[2].keys, [], "Stop Presentation binds a key")
    XCTAssertEqual(set.commands[3].keys.map(\.spelling), ["z"])
    XCTAssertEqual(
      set.commands[4].keys.map(\.spelling), ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"])
    XCTAssertEqual(set.commands[5].keys.map(\.spelling), ["return"])
    XCTAssertEqual(set.commands[6].keys.map(\.spelling), ["escape"])
    XCTAssertEqual(set.commands[7].keys.map(\.spelling), ["home"])
    XCTAssertEqual(set.commands[8].keys.map(\.spelling), ["end"])
  }

  /// Catches the sample deck rotting against the presenter's own rules. It must start, every slide
  /// must fit, and its image definition at the foot must reach the slide that names it.
  func testTheSampleDeckStartsAndItsImageDefinitionReachesItsSlide() throws {
    let deck = try String(
      contentsOf: Self.exampleURL.appendingPathComponent("deck.md"), encoding: .utf8)
    let all = try slides(of: deck)

    XCTAssertEqual(all.count, 6)
    XCTAssertTrue(all[1].contains("Setext Heading\n---"), "the underline split a slide")
    XCTAssertTrue(all[2].contains("a line of three dashes inside a fence"))
    XCTAssertTrue(all[2].contains("neither does one inside a pre block"))

    let images = try XCTUnwrap(all.first { $0.contains("![A strip of color][chart]") })

    XCTAssertTrue(
      images.hasSuffix("\n\n[chart]: chart.png \"A strip of color\""), "the definition was lost")
    XCTAssertEqual(all.filter { $0.contains("[chart]: chart.png") }.count, 2)

    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: Self.exampleURL.appendingPathComponent("chart.png").path))
  }

  /// Catches notes that reach the slide, or a notes window that opens before the source window has
  /// moved. A tagged note leaves the slide as a placeholder comment and goes to the notes pane. The
  /// tag matches in any case, and a note may span lines. The presenter places the source window
  /// first, then opens the notes window. Zoom Slide ends a zoom on the slide before it zooms.
  func testTaggedNotesOpenOnThePresenterDisplayAfterPlacementAndNeverReachSlides() throws {
    let rig = Rig()
    rig.placement = .value(.record(["outcome": .string("full-screen")]))
    rig.reads = [Self.events(["next-slide", "zoom-slide", "stop-presentation"])]
    let deck = """
      Intro --> Client

      First line
      <!-- NoTeS: first note -->
      Second line
      <!--
      notes:
      more notes
      -->

      ---

      ## Second slide
      """
    let outcome = try run(deck: deck, rig: rig)
    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    let calls = rig.calls.map(\.kind)
    let place = try XCTUnwrap(calls.firstIndex(of: .placeWindow))
    let open = try XCTUnwrap(calls.firstIndex(of: .openWindow))
    XCTAssertLessThan(place, open)
    let shown = shown(rig)
    XCTAssertEqual(
      shown.map(\.text),
      [
        "Intro --> Client\n\nFirst line\n<!--um-notes-->\nSecond line\n<!--um-notes-->",
        "first note\n\nmore notes", "## Second slide", "",
      ])
    XCTAssertEqual(shown.map(\.style), ["slide", nil, "slide", nil])
    XCTAssertEqual(calls.filter { $0 == .zoomPane || $0 == .unzoomPane }, [.unzoomPane, .zoomPane])
  }

  /// Catches a Zoom Slide that stays silent when it cannot zoom, or that zooms after it ended a
  /// zoom. The presenter ends a zoom on the slide first. A zoom that ends gets no message and no
  /// second call. A window zoomed on another pane says how to end that zoom. A slide pane the run no
  /// longer owns says so, as a warning. The first answer in each row is the unzoom call's.
  func testZoomSlideSaysWhyWhenItCannotZoom() throws {
    typealias Row = (
      unzoom: String, zoom: String, calls: [ScriptCallKind],
      messages: [(level: ScriptStatusLevel, text: String)]
    )

    let ended = "Use Zoom Pane in the zoomed pane to end its zoom, then use Zoom Slide."
    let lost = "The slide pane is no longer controlled by the presenter."
    let rows: [Row] = [
      ("unzoomed", "zoomed", [.unzoomPane], []),
      ("not-zoomed", "zoomed", [.unzoomPane, .zoomPane], []),
      ("not-zoomed", "already-zoomed", [.unzoomPane, .zoomPane], [(.info, ended)]),
      ("not-a-member", "not-a-member", [.unzoomPane, .zoomPane], [(.warning, lost)]),
    ]

    for row in rows {
      let rig = Rig()

      rig.unzoom = .value(.record(["outcome": .string(row.unzoom)]))
      rig.zoom = .value(.record(["outcome": .string(row.zoom)]))
      rig.reads = [Self.events(["zoom-slide", "stop-presentation"])]

      let outcome = try run(deck: "# One", rig: rig)
      let label = "\(row.unzoom) then \(row.zoom)"

      XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
      XCTAssertEqual(
        rig.calls.map(\.kind).filter { $0 == .zoomPane || $0 == .unzoomPane }, row.calls, label)
      XCTAssertEqual(rig.statuses.map(\.level), row.messages.map(\.level), label)
      XCTAssertEqual(rig.statuses.map(\.text), row.messages.map(\.text), label)
    }
  }

  /// Catches a display outcome that the speaker never hears about. Each reply from `place-window`
  /// that leaves no notes window says why. A deck with tagged notes hears every outcome, and the
  /// one-display message says to rerun after connecting the projector. A deck with no tagged notes
  /// hears only the shared-Spaces one, since it never wanted a notes window. Only full screen and
  /// shared Spaces open the notes window.
  func testEveryDisplayOutcomeIsAnsweredInWordsAndOnlyTwoDisplaysOpenTheNotes() throws {
    let messages = [
      "mirrored-displays": "Displays are mirrored. Speaker notes need two separate displays.",
      "one-display":
        "Only one display is in use. Connect the projector and rerun to see speaker notes.",
      "no-audience-display":
        "No audience display was selected. Use exactly two separate displays.",
      "shared-spaces":
        "Displays share Spaces, so the slide window fills the display without entering full screen.",
    ]

    let outcomes = [
      "full-screen", "shared-spaces", "mirrored-displays", "one-display", "no-audience-display",
    ]

    for (deck, wantsNotes) in [("# One\n\n<!-- notes: say hello -->", true), ("# One", false)] {
      for outcome in outcomes {
        let rig = Rig()

        rig.placement = .value(.record(["outcome": .string(outcome)]))
        rig.reads = [Self.events(["stop-presentation"])]

        let result = try run(deck: deck, rig: rig)
        let kinds = rig.calls.map(\.kind)
        let opens = wantsNotes && (outcome == "full-screen" || outcome == "shared-spaces")
        let label = "\(wantsNotes ? "tagged" : "untagged") \(outcome)"

        XCTAssertEqual(result.status, UNITERM_SCRIPT_OK, result.failure + result.err)
        XCTAssertTrue(kinds.contains(.placeWindow), label)
        XCTAssertEqual(kinds.contains(.openWindow), opens, label)
        XCTAssertEqual(shown(rig).count, opens ? 2 : 1, "\(label) sent the notes wrongly")

        for (name, message) in messages {
          let hears = name == outcome && (wantsNotes || outcome == "shared-spaces")

          XCTAssertEqual(result.out.contains(message), hears, "\(label): \(message)")
        }
      }
    }
  }

  /// Catches a notes window that refuses and leaves the speaker no word, or a failed call that
  /// ends the talk. `open-window` answers with an outcome when no display can take the notes, and
  /// the presenter says the same words as it does for the placement. A refused placement and a
  /// refused open each warn and let the slides go on.
  func testARefusedPlacementOrNotesWindowWarnsAndTheSlidesGoOn() throws {
    let tagged = "# One\n\n<!-- notes: say hello -->"

    let refusedOpen = Rig()

    refusedOpen.placement = .value(.record(["outcome": .string("full-screen")]))
    refusedOpen.notesWindow = .value(.record(["outcome": .string("one-display")]))
    refusedOpen.reads = [Self.events(["stop-presentation"])]

    let open = try run(deck: tagged, rig: refusedOpen)

    XCTAssertEqual(open.status, UNITERM_SCRIPT_OK, open.failure + open.err)
    XCTAssertTrue(
      open.out.contains(
        "Only one display is in use. Connect the projector and rerun to see speaker notes."),
      open.out)
    XCTAssertEqual(shown(refusedOpen).count, 1, "the notes went to a window that never opened")

    let failedOpen = Rig()

    failedOpen.placement = .value(.record(["outcome": .string("full-screen")]))
    failedOpen.notesWindow = .failure(.refused, "This run can open one window.")
    failedOpen.reads = [Self.events(["stop-presentation"])]

    let failed = try run(deck: tagged, rig: failedOpen)

    XCTAssertEqual(failed.status, UNITERM_SCRIPT_OK, failed.failure + failed.err)
    XCTAssertTrue(failed.err.contains("The notes window could not open"), failed.err)
    XCTAssertTrue(failedOpen.statuses.contains { $0.level == .warning }, "\(failedOpen.statuses)")

    let failedPlacement = Rig()

    failedPlacement.placement = .failure(.refused, "The source window is already moving.")
    failedPlacement.reads = [Self.events(["stop-presentation"])]

    let placed = try run(deck: tagged, rig: failedPlacement)

    XCTAssertEqual(placed.status, UNITERM_SCRIPT_OK, placed.failure + placed.err)
    XCTAssertTrue(placed.err.contains("The source window could not be placed"), placed.err)
    XCTAssertFalse(failedPlacement.calls.map(\.kind).contains(.openWindow))
    XCTAssertEqual(shown(failedPlacement).count, 1)
  }

  /// Catches an inline comment read as notes, and an untagged deck that never says how to tag. Only
  /// a block comment tagged `notes:` is notes. A tagged comment inside a paragraph line stays in the
  /// slide, no notes window opens, and the source window is still placed. A deck whose block
  /// comments are all untagged starts and says how to tag one.
  func testOnlyABlockCommentIsNotesAndAnUntaggedDeckSaysHowToTag() throws {
    let inline = Rig()

    inline.placement = .value(.record(["outcome": .string("full-screen")]))
    inline.reads = [Self.events(["stop-presentation"])]

    let line = "Some text <!-- notes: hidden --> more text"
    let first = try run(deck: line, rig: inline)

    XCTAssertEqual(first.status, UNITERM_SCRIPT_OK, first.failure + first.err)
    XCTAssertEqual(shown(inline).map(\.text), [line])
    XCTAssertTrue(inline.calls.map(\.kind).contains(.placeWindow))
    XCTAssertFalse(inline.calls.map(\.kind).contains(.openWindow))

    let plain = Rig()

    plain.reads = [Self.events(["stop-presentation"])]

    let todo = "# One\n\n<!-- todo: fix the chart -->"
    let second = try run(deck: todo, rig: plain)

    XCTAssertEqual(second.status, UNITERM_SCRIPT_OK, second.failure + second.err)
    XCTAssertEqual(shown(plain).map(\.text), [todo])
    XCTAssertTrue(second.out.contains("To add speaker notes, start a block comment"), second.out)
    XCTAssertFalse(plain.calls.map(\.kind).contains(.openWindow))
  }

  /// Catches a deck whose notes would leak or overflow. Notes past the size cap, a closer with text
  /// after it, and a stray closer outside a code span are refused before any pane opens, and each
  /// refusal names its slide and line. A closer inside a code span is text and needs no refusal.
  func testOversizeNotesAndStrayClosersAreRefusedBeforeAnyPaneOpens() throws {
    let over = String(repeating: "n", count: 12_289)
    let (oversize, _) = try refusal(
      "One\n<!-- notes: \(over) -->\n\n---\n\nTwo\n<!-- notes: \(over) -->")
    XCTAssertTrue(oversize.err.contains("slide 1 has"))
    XCTAssertTrue(oversize.err.contains("slide 2 has"))

    let (trailing, _) = try refusal("Slide\n<!-- notes: hidden --> leaked")
    XCTAssertTrue(trailing.err.contains("slide 1, line 2"))

    let (stray, _) = try refusal("Slide\n<!-- notes: hidden -->\n`-->`\nleaked -->")
    XCTAssertTrue(stray.err.contains("slide 1, line 4"))

    let (escaped, _) = try refusal(
      "Slide\n<!-- notes: hidden -->\n" + #"\`foo --> bar`"#)
    XCTAssertTrue(escaped.err.contains("slide 1, line 3"))

    let twoBackslashes = #"\\`foo --> bar`"#
    let insideCode = #"`foo --> bar\`"#
    for text in [twoBackslashes, insideCode] {
      try assertSlides(
        "Slide\n<!-- notes: hidden -->\n" + text,
        ["Slide\n<!--um-notes-->\n" + text])
    }
    try assertSlides(
      "Slide\n<!-- notes: hidden -->\n`start\n--> end`",
      ["Slide\n<!--um-notes-->\n`start\n--> end`"])
  }

  // MARK: Splitting

  /// Catches a separator that is not read as one, and the blank slides a deck can make. A deck that
  /// starts with a separator opens on its first slide, two separators in a row make no blank slide,
  /// a slide of whitespace is dropped, and a trailing separator makes none.
  func testSeparatorsSplitAndNeverMakeABlankSlide() throws {
    try assertSlides("# One\n\n---\n\n# Two\n", ["# One", "# Two"])
    try assertSlides("---\n\n# One\n\n---\n\n# Two", ["# One", "# Two"])
    try assertSlides("---\n# One\n", ["# One"])
    try assertSlides("# One\n\n---\n---\n\n# Two", ["# One", "# Two"])
    try assertSlides("# One\n\n---\n   \n\t\n---\n\n# Two", ["# One", "# Two"])
    try assertSlides("# One\n\n---\n", ["# One"])
    try assertSlides("# One\n\n---   \n\n# Two\n\n---\t\n\n# Three", ["# One", "# Two", "# Three"])
  }

  /// Catches a line that only looks like a separator splitting a slide. An indent, a longer rule,
  /// text after the dashes, and an underline directly under text are all content.
  func testOnlyAnExactSeparatorLineSplits() throws {
    for line in [" ---", "----", "--- x", "***", "___", "- - -", "-- -", "--"] {
      let deck = "# One\n\n\(line)\n\n# Two"

      try assertSlides(deck, [deck])
    }

    try assertSlides("Title\n---\n\nBody", ["Title\n---\n\nBody"])
    try assertSlides("Title\n---\nBody\n\n---\n\nNext", ["Title\n---\nBody", "Next"])
  }

  /// Catches a deck that starts with YAML losing it. Front matter is not special, so the first
  /// `---` is a separator and the closing one sits under text and stays in the slide.
  func testAYamlBlockAtTheStartShowsAsText() throws {
    try assertSlides(
      "---\ntitle: Talk\n---\n\n# One\n\n---\n\n# Two",
      ["title: Talk\n---\n\n# One", "# Two"])
  }

  /// Catches a separator that splits inside a fence. A fence is tracked by its character and
  /// length, so a shorter or different closing line does not close it.
  func testASeparatorInsideAFenceNeverSplits() throws {
    let backticks = "# One\n\n```\nA\n\n---\n\nB\n```\n\n---\n\n# Two"

    try assertSlides(backticks, ["# One\n\n```\nA\n\n---\n\nB\n```", "# Two"])

    let tildes = "~~~sh\nA\n\n---\n\nB\n~~~\n\n---\n\n# Two"

    try assertSlides(tildes, ["~~~sh\nA\n\n---\n\nB\n~~~", "# Two"])

    let longer = "````\nA\n\n```\n\n---\n\nB\n````\n\n---\n\n# Two"

    try assertSlides(longer, ["````\nA\n\n```\n\n---\n\nB\n````", "# Two"])

    let mixed = "```\nA\n\n~~~\n\n---\n\nB\n```\n\n---\n\n# Two"

    try assertSlides(mixed, ["```\nA\n\n~~~\n\n---\n\nB\n```", "# Two"])

    let indented = "   ```\nA\n\n---\n\nB\n   ```\n\n---\n\n# Two"

    try assertSlides(indented, ["   ```\nA\n\n---\n\nB\n   ```", "# Two"])

    let tabbed = "    ```\n\n---\n\n# Two"

    try assertSlides(tabbed, ["    ```", "# Two"])
  }

  /// Catches a separator that splits inside an HTML block that runs past blank lines, and an HTML
  /// comment that is closed on its own line stopping the rule for the rest of the deck.
  func testASeparatorInsideAnHtmlBlockThatRunsPastBlankLinesNeverSplits() throws {
    for tag in ["pre", "script", "style", "textarea", "PRE"] {
      let deck = "<\(tag)>\nA\n\n---\n\nB\n</\(tag)>\n\n---\n\n# Two"

      try assertSlides(deck, ["<\(tag)>\nA\n\n---\n\nB\n</\(tag)>", "# Two"])
    }

    let comment = "# One\n\n<!--\nnote\n\n---\n\nmore\n-->\n\n---\n\n# Two"

    try assertSlides(comment, ["# One\n\n<!--\nnote\n\n---\n\nmore\n-->", "# Two"])

    try assertSlides("<!-- note -->\n\n---\n\n# Two", ["<!-- note -->", "# Two"])
    try assertSlides("<pre>x</pre>\n\n---\n\n# Two", ["<pre>x</pre>", "# Two"])
    try assertSlides("<div>\nA\n\n---\n\nB\n</div>", ["<div>\nA", "B\n</div>"])
    try assertSlides("<?php\nx\n\n---\n\n?>\n\n---\n\n# Two", ["<?php\nx\n\n---\n\n?>", "# Two"])
    try assertSlides(
      "<![CDATA[\nx\n\n---\n\n]]>\n\n---\n\n# Two", ["<![CDATA[\nx\n\n---\n\n]]>", "# Two"])
    try assertSlides("<!DOCTYPE html>\n\n---\n\n# Two", ["<!DOCTYPE html>", "# Two"])
  }

  /// Catches a deck written with Windows or old Mac line endings that does not split, and a
  /// control character check that trips on the CR.
  func testLineEndingsOfEveryKindSplit() throws {
    try assertSlides("# One\r\n\r\n---\r\n\r\n# Two\r\n", ["# One", "# Two"])
    try assertSlides("# One\r\r---\r\r# Two\r", ["# One", "# Two"])
  }

  /// Catches a fence left open being sent as a split slide, or a warning that is not posted. The
  /// rest of the deck is one slide, as the document view shows it.
  func testAFenceLeftOpenRunsToTheEndAndWarns() throws {
    let rig = Rig()
    let deck = "# One\n\n---\n\n```\ncode\n\n---\n\nmore\n"

    rig.reads = [Self.events(["next-slide", "next-slide"])]

    let outcome = try run(deck: deck, rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure)
    XCTAssertEqual(shown(rig).map(\.text), ["# One", "```\ncode\n\n---\n\nmore"])
    XCTAssertTrue(outcome.err.contains("warning: the code fence opened at line 5 is never closed"))
    XCTAssertTrue(
      rig.statuses.contains { $0.level == .warning && $0.text.contains("never closed") },
      "\(rig.statuses)")
  }

  // MARK: Definitions

  /// Catches an image by reference whose definition sits at the foot of the deck. The slide that
  /// names the label gets the definition after a blank line, and a label no slide names is not
  /// sent.
  func testADefinitionAtTheEndOfTheDeckReachesTheSlideThatNamesIt() throws {
    let deck = """
      # One

      ![alt][logo]

      ---

      # Two

      No images.

      [logo]: logo.png "Logo"
      [unused]: unused.png
      """

    try assertSlides(
      deck,
      [
        "# One\n\n![alt][logo]\n\n[logo]: logo.png \"Logo\"",
        "# Two\n\nNo images.\n\n[logo]: logo.png \"Logo\"\n[unused]: unused.png",
      ])
  }

  /// Catches a slide's own definition losing to the deck's. CommonMark takes the first, so the
  /// slide's own text comes first. A slide that defines a label gets no copy of another, and a
  /// slide that does not gets the first one in the deck.
  func testASlidesOwnDefinitionOfALabelWins() throws {
    let deck = """
      ![a][logo]

      [logo]: first.png

      ---

      ![b][logo]

      [logo]: own.png

      ---

      ![c][logo]
      """

    try assertSlides(
      deck,
      [
        "![a][logo]\n\n[logo]: first.png",
        "![b][logo]\n\n[logo]: own.png",
        "![c][logo]\n\n[logo]: first.png",
      ])
  }

  /// Catches a label match that depends on case, spacing, or the bracket form. A shortcut, a
  /// collapsed, and a full reference all name the label, in any case and spacing.
  func testALabelIsMatchedByItsFoldedForm() throws {
    let deck =
      "![a][ Logo   Mark ]\n\n![Logo Mark]\n\n![b][]\n\n---\n\n# Two\n\n[logo mark]: a.png\n[b]: b.png\n[c]: c.png"

    try assertSlides(
      deck,
      [
        "![a][ Logo   Mark ]\n\n![Logo Mark]\n\n![b][]\n\n[logo mark]: a.png\n[b]: b.png",
        "# Two\n\n[logo mark]: a.png\n[b]: b.png\n[c]: c.png",
      ])
  }

  /// Catches a label that the filter cannot judge being left out. A label with a non-ASCII
  /// character or a backslash is sent to every slide.
  func testALabelWithNonAsciiCharactersOrABackslashIsAlwaysSent() throws {
    let deck =
      "# One\n\n---\n\n# Two\n\n---\n\n# Three\n\n[Café]: a.png\n[a\\]b]: b.png\n[plain]: c.png"

    try assertSlides(
      deck,
      [
        "# One\n\n[Café]: a.png\n[a\\]b]: b.png",
        "# Two\n\n[Café]: a.png\n[a\\]b]: b.png",
        "# Three\n\n[Café]: a.png\n[a\\]b]: b.png\n[plain]: c.png",
      ])
  }

  /// Catches text that only looks like a definition being sent as one. A definition inside a fence
  /// or an HTML block, a line that continues a paragraph, an indented line, and a line with trailing
  /// words are not definitions, so the second slide names five labels and is sent none.
  func testOnlyARealDefinitionIsCollected() throws {
    let first = """
      Some text
      [para]: b.png

      ```
      [fenced]: a.png
      ```

          [indented]: c.png

      [words]: d.png extra words

      <!--
      [comment]: e.png
      -->
      """

    let second = "![a][fenced] ![b][para] ![c][indented] ![d][words] ![e][comment]"

    try assertSlides("\(first)\n\n---\n\n\(second)", [first, second])
  }

  /// Catches definitions sent after a block that is still open. A slide that ends inside a fence or
  /// an HTML block gets none, since a blank line would not end the block.
  func testASlideThatLeavesABlockOpenIsSentWithoutDefinitions() throws {
    let fence = "[a]: a.png\n\n---\n\n![x][a]\n\n```\nopen"
    let html = "[a]: a.png\n\n---\n\n![x][a]\n\n<!--\nopen"

    for (deck, last) in [(fence, "![x][a]\n\n```\nopen"), (html, "![x][a]\n\n<!--\nopen")] {
      try assertSlides(deck, [last])
    }
  }

  /// Catches a slide of nothing but definitions showing as a blank slide. A deck may keep its
  /// definitions in a slide of their own, at the end or between slides. That slide is dropped, no
  /// step lands on it, and the definitions still reach the slides that name them.
  func testASlideOfOnlyDefinitionsIsDroppedAndItsDefinitionsStillApply() throws {
    let ending = "# One\n\n![a][logo]\n\n---\n\n# Two\n\n---\n\n[logo]: logo.png\n[other]: o.png\n"

    try assertSlides(ending, ["# One\n\n![a][logo]\n\n[logo]: logo.png", "# Two"])

    let middle = "# One\n\n---\n\n[logo]: logo.png\n\n---\n\n![a][logo]"

    try assertSlides(middle, ["# One", "![a][logo]\n\n[logo]: logo.png"])

    let (outcome, _) = try refusal("[a]: a.png\n\n---\n\n[b]: b.png")

    XCTAssertTrue(outcome.err.contains("the deck is empty"), outcome.err)
  }

  /// Catches a deck with a definition for every slide being pushed over the cap, and an image that
  /// loses its definition on the way. Each slide carries only the one it names.
  func testADeckWithManyDefinitionsAtItsEndStartsAndEverySlideKeepsItsOwn() throws {
    var deck = ""

    for number in 0..<150 { deck += "# Slide \(number)\n\n![image][img-\(number)]\n\n---\n\n" }

    deck += "# End\n\n"

    for number in 0..<150 { deck += "[img-\(number)]: images/image-\(number).png\n" }

    let all = try slides(of: deck)

    XCTAssertEqual(all.count, 151)

    for number in 0..<min(150, all.count) {
      XCTAssertEqual(
        all[number],
        "# Slide \(number)\n\n![image][img-\(number)]\n\n[img-\(number)]: images/image-\(number).png"
      )
    }
  }

  // MARK: Size and content

  /// Catches the cap drifting from the text viewer's own. A slide of exactly the viewer's inline
  /// limit starts, and a slide one byte over is refused before any pane opens.
  func testASlideAtTheViewersLimitStartsAndOneByteOverIsRefused() throws {
    let cap = TextViewerLimits.maxInlineMarkdownBytes
    let atCap = String(repeating: "a", count: cap)
    let rig = Rig()

    rig.reads = []

    let outcome = try run(deck: atCap, rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(rig).map(\.bytes).count, 1)

    let over = try refusal(atCap + "a")

    XCTAssertTrue(over.outcome.err.contains("slide 1 (lines 1 to 1) is \(cap + 1) bytes"))
  }

  /// Catches the worst case for the helper's JSON limit. A slide at the cap of bytes that each cost
  /// two, with a long folder, must still be sent, and the arguments must stay under the helper's
  /// limit.
  func testASlideOfQuotesAtTheLimitStillFitsTheHelpersJsonLimit() throws {
    let cap = TextViewerLimits.maxInlineMarkdownBytes
    let rig = Rig()
    let folder = "/" + String(repeating: "b", count: 1000)

    let outcome = try run(
      deck: String(repeating: "\"", count: cap), folder: folder, rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)

    let sent = try XCTUnwrap(shown(rig).first)

    XCTAssertEqual(sent.text.utf8.count, cap)
    XCTAssertLessThanOrEqual(sent.bytes, ScriptProtocol.maxCommandArgumentBytes)
    XCTAssertEqual(sent.folder, folder)
  }

  /// Catches an oversized deck that lists one slide, or one without its numbers. Every slide over
  /// the cap is listed with its line range, its own size, and its definitions' bytes, and a
  /// definition can push a slide over.
  func testEveryOversizedSlideIsListedWithItsRangeAndSizes() throws {
    let cap = TextViewerLimits.maxInlineMarkdownBytes
    let big = String(repeating: "x", count: cap + 10)
    let nearly = String(repeating: "y", count: cap - 20) + "\n\n![i][img]"
    let deck =
      "# Small\n\n---\n\n\(big)\n\n---\n\n\(nearly)\n\n---\n\n\(big)\n\n---\n\n[img]: "
      + String(repeating: "d", count: 60) + ".png"

    let (outcome, _) = try refusal(deck)

    XCTAssertTrue(outcome.err.contains("slide 2 (lines 5 to 5) is \(cap + 10) bytes"), outcome.err)
    XCTAssertTrue(outcome.err.contains("slide 3 (lines 9 to 11) is "), outcome.err)
    XCTAssertTrue(outcome.err.contains("and its definitions add 73 bytes"), outcome.err)
    XCTAssertTrue(outcome.err.contains("slide 4 (lines 15 to 15)"), outcome.err)
    XCTAssertFalse(outcome.err.contains("slide 1 "), outcome.err)
  }

  /// Catches an oversized deck that does not point at the open fence behind it. The fence takes
  /// the rest of the deck into one slide, so the error names it as the likely cause.
  func testAnOversizedSlideBehindAnOpenFenceNamesTheFence() throws {
    let cap = TextViewerLimits.maxInlineMarkdownBytes
    let line = String(repeating: "z", count: 100)
    let body = (0..<(cap / 100 + 5)).map { _ in line }.joined(separator: "\n\n---\n\n")
    let (outcome, _) = try refusal("# One\n\n---\n\n```\n\(body)")

    XCTAssertTrue(
      outcome.err.contains("the code fence opened at line 5 is never closed"), outcome.err)
    XCTAssertTrue(outcome.err.contains("likely cause"), outcome.err)
  }

  /// Catches a control character reaching the helper, where it can cost six bytes and break the
  /// size guarantee. Each is refused with its line, and the message shows it, never sends it.
  func testAControlCharacterIsRefusedAndShownVisibly() throws {
    for (character, shownAs) in [("\u{1B}", "\\x1b"), ("\u{0}", "\\x00"), ("\u{7F}", "\\x7f")] {
      let (outcome, rig) = try refusal("# One\n\nbad \(character) here\n")

      XCTAssertTrue(
        outcome.err.contains("line 3 holds the control character \(shownAs)"), outcome.err)
      XCTAssertFalse(outcome.err.contains(character), "the control character reached the terminal")
      XCTAssertTrue(rig.statuses.allSatisfy { !$0.text.contains(character) })
      XCTAssertTrue(rig.statuses.contains { $0.level == .error && $0.text.contains(shownAs) })
    }

    try assertSlides("# One\n\n\ttabbed\r\nline\n", ["# One\n\n\ttabbed\nline"])
  }

  /// Catches an empty deck opening a pane. A deck with nothing but separators and whitespace is
  /// refused with a message that says so.
  func testAnEmptyDeckOpensNothingAndSaysSo() throws {
    for deck in ["", "\n\n  \n", "---\n---\n  \n---\n"] {
      let (outcome, _) = try refusal(deck)

      XCTAssertTrue(
        outcome.err.contains(
          "the deck is empty, or holds only separators, definitions, and whitespace"),
        "\(deck.debugDescription): \(outcome.err)")
    }
  }

  // MARK: Layout

  /// Catches a first layout that is not a row with the terminal on the left and the slide pane on
  /// the right at two thirds, that sends the slide without the slide style and the input folder,
  /// or that makes its reader after the layout. The first slide is shown and the start message
  /// says how to end.
  func testTheSlidePaneOpensBesideTheTerminalAtTwoThirdsAndShowsTheFirstSlide() throws {
    let rig = Rig()
    let outcome = try run(deck: "# One\n\n---\n\n# Two", rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)

    let layout = try XCTUnwrap(layouts(rig).first)
    let children = try XCTUnwrap(layout["children"] as? [[String: Any]])

    XCTAssertEqual(layouts(rig).count, 1)
    XCTAssertEqual(layout["split"] as? String, "row")
    XCTAssertEqual(children[0]["pane-id"] as? String, "p:1")
    XCTAssertEqual(children[1]["open"] as? String, "text-viewer")
    XCTAssertEqual(children[1]["control"] as? String, "remote-controlled")
    XCTAssertEqual(children[1]["weight"] as? Int, 2)

    let first = try XCTUnwrap(shown(rig).first)

    XCTAssertEqual(first.text, "# One")
    XCTAssertEqual(first.style, "slide")
    XCTAssertEqual(first.folder, Self.folder)

    let order = rig.calls.compactMap { call -> String? in
      switch call {
      case .listWindows: return "windows"
      case .readCommandEvents(nil, _): return "reader"
      case .requestLayout: return "layout"
      case .sendCommand: return "send"
      default: return nil
      }
    }

    XCTAssertEqual(Array(order.prefix(4)), ["windows", "reader", "layout", "send"])

    XCTAssertTrue(outcome.out.contains("Presenting 2 slides"), outcome.out)
    XCTAssertTrue(outcome.out.contains("Stop Presentation"), outcome.out)
    XCTAssertTrue(outcome.out.contains("Ctrl-C"), outcome.out)
    XCTAssertTrue(outcome.out.contains("disconnect this terminal"), outcome.out)

    guard
      case .sendCommand(let pane, let applet, let schema, _, _) = rig.calls.first(where: {
        if case .sendCommand = $0 { return true } else { return false }
      })!
    else { return }

    XCTAssertEqual(pane, .place("t:2"), "a viewer command names the viewer's tab")
    XCTAssertEqual(applet, "text-viewer")
    XCTAssertEqual(schema, ScriptSchemaVersion(major: 0, minor: 0))

    let targets = Set(
      rig.calls.compactMap { call -> String? in
        guard case .sendCommand(let place, _, _, _, _) = call, case .place(let tab) = place
        else { return nil }

        return tab
      })

    XCTAssertEqual(
      targets, ["t:2"],
      "a slide goes to the tab the presenter made, so a tab the user adds beside it never takes one"
    )
  }

  /// Catches a refusal at two thirds that does not retry once at equal weight, or a retry that
  /// does not read the terminal's mode again first.
  func testALayoutRefusedAtTwoThirdsIsAskedAgainAtEqualWeight() throws {
    let rig = Rig()

    rig.layouts = [.failure(.refused, "the pane would be too narrow"), Self.placed]

    let outcome = try run(deck: "# One", rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)

    let weights = layouts(rig).map {
      (($0["children"] as? [[String: Any]])?[1]["weight"] as? Int) ?? 0
    }

    XCTAssertEqual(weights, [2, 1])
    XCTAssertEqual(rig.modeCalls, 2, "the mode was not read again after the refusal")
    XCTAssertEqual(shown(rig).count, 1)
  }

  /// Catches a presenter that opens a pane when neither weight fits, or one that reports only
  /// "too narrow". The message says to widen the terminal's pane or close a stale slide pane, and
  /// carries the host's reason for each try. The mode is read after each refusal.
  func testWhenNeitherWeightFitsNoPaneOpensAndTheMessageCarriesTheHostsReasons() throws {
    let rig = Rig()

    rig.layouts = [
      .failure(.refused, "the pane is disconnected, or a sheet is open"),
      .failure(.refused, "the pane would be 90 points wide"),
    ]

    let outcome = try run(deck: "# One", rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_RUNTIME_ERROR)
    XCTAssertTrue(outcome.err.contains("Widen this terminal's pane, or close a stale slide pane"))
    XCTAssertTrue(
      outcome.err.contains("at two thirds: refused: the pane is disconnected, or a sheet is open"),
      outcome.err)
    XCTAssertTrue(
      outcome.err.contains("at equal weight: refused: the pane would be 90 points wide"),
      outcome.err)
    XCTAssertEqual(layouts(rig).count, 2)
    XCTAssertEqual(rig.modeCalls, 3)
    XCTAssertTrue(shown(rig).isEmpty)
    XCTAssertEqual(rig.readCalls, 0)
  }

  /// Catches a terminal that starts disconnected getting a pane, and an error without the enable
  /// step or the deck's own errors. One error names the step and lists the deck's problems.
  func testADisconnectedTerminalEndsWithTheEnableStepAndListsTheDeckErrors() throws {
    let rig = Rig()

    rig.modes = ["disconnected"]

    let outcome = try run(deck: "\u{1B} bad", rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_RUNTIME_ERROR)
    XCTAssertTrue(outcome.failure.contains("not remote-controlled"), outcome.failure)
    XCTAssertTrue(outcome.failure.contains("File, Enable Remote Control"), outcome.failure)
    XCTAssertTrue(outcome.err.contains("holds the control character \\x1b"), outcome.err)
    XCTAssertTrue(layouts(rig).isEmpty)
    XCTAssertTrue(shown(rig).isEmpty)
  }

  /// Catches a disconnect between the check and the layout, or between the two layouts, being
  /// reported as a layout that does not fit. The presenter tells it apart by reading the mode, and
  /// the refusal's own text is not consulted.
  func testADisconnectAfterTheCheckEndsWithTheEnableStepWhateverTheRefusalSays() throws {
    for refusals in [1, 2] {
      let rig = Rig()

      rig.modes =
        refusals == 1
        ? ["remote-controlled", "disconnected"]
        : ["remote-controlled", "remote-controlled", "disconnected"]
      rig.layouts = [.failure(.refused, "the pane would be too narrow")]

      let outcome = try run(deck: "# One", rig: rig)

      XCTAssertEqual(outcome.status, UNITERM_SCRIPT_RUNTIME_ERROR)
      XCTAssertTrue(outcome.failure.contains("not remote-controlled"), outcome.failure)
      XCTAssertFalse(outcome.err.contains("Widen"), outcome.err)
      XCTAssertEqual(layouts(rig).count, refusals)
      XCTAssertTrue(shown(rig).isEmpty)
    }
  }

  // MARK: The command loop

  /// Catches a step that does not move one slide, a step past either end that moves or does not
  /// say so, and a read that waits longer than a second. The slide stays and the status bar says
  /// which end it is.
  func testSteppingMovesOneSlideAndTheEndsStayPutWithAMessage() throws {
    let rig = Rig()

    rig.reads = [
      Self.events([
        "previous-slide", "next-slide", "next-slide", "next-slide", "previous-slide",
        "stop-presentation",
      ])
    ]

    let deck = "# One\n\n---\n\n# Two\n\n---\n\n# Three"
    let outcome = try run(deck: deck, rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(rig).map(\.text), ["# One", "# Two", "# Three", "# Two"])

    let infos = rig.statuses.filter { $0.level == .info }.map(\.text)

    XCTAssertEqual(infos, ["This is the first slide.", "This is the last slide."])
    XCTAssertTrue(rig.timeouts.allSatisfy { $0 <= 1000 }, "\(rig.timeouts)")
    XCTAssertFalse(rig.timeouts.isEmpty)
  }

  /// Catches Stop Presentation ending the run with an error, and a read that fails as ended
  /// doing the same. Both end it quietly, and the presenter reads nothing after.
  func testStopAndAnEndedReadBothEndTheRunWithoutAnError() throws {
    let stopping = Rig()

    stopping.reads = [Self.events(["stop-presentation"]), Self.quiet()]

    var outcome = try run(deck: "# One\n\n---\n\n# Two", rig: stopping)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(stopping.readCalls, 1)
    XCTAssertTrue(outcome.out.contains("The presentation ended"), outcome.out)

    let ended = Rig()

    ended.reads = [Self.quiet(), .failure(.ended, "the run was revoked")]
    outcome = try run(deck: "# One", rig: ended)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(ended.readCalls, 2)
    XCTAssertTrue(ended.statuses.isEmpty, "\(ended.statuses)")
  }

  /// Catches a send that fails mid-talk ending the talk or moving the slide. The failure is posted
  /// to the status bar, the next step tries the same slide, and the presenter goes on.
  func testASendThatFailsMidTalkKeepsTheSlideAndPostsTheError() throws {
    let rig = Rig()
    let ok: Reply = .value(.record(["handle": .string("h1")]))

    rig.sends = [ok, .failure(.refused, "the viewer is busy"), ok]
    rig.reads = [Self.events(["next-slide", "next-slide", "next-slide", "stop-presentation"])]

    let outcome = try run(deck: "# One\n\n---\n\n# Two\n\n---\n\n# Three", rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(rig).map(\.text), ["# One", "# Two", "# Two", "# Three"])

    let errors = rig.statuses.filter { $0.level == .error }

    XCTAssertEqual(errors.count, 1)
    XCTAssertTrue(errors[0].text.contains("Slide 2 did not show: refused: the viewer is busy"))
  }

  /// Catches a slide pane that popped out, or closed, leaving the presenter running with nothing to
  /// show. The pane's old identity names nothing, so every later send fails as not found. The first
  /// such send ends the presentation with one message that says the slide pane left, and the
  /// presenter reads no more commands. It never posts an error for each step that follows.
  func testASlidePaneThatLeftEndsThePresentationWithOneMessage() throws {
    let rig = Rig()
    let ok: Reply = .value(.record(["handle": .string("h1")]))

    rig.sends = [ok, .failure(.notFound, "the pane is not open in this launch")]
    rig.reads = [Self.events(["next-slide", "next-slide", "next-slide"])]

    let outcome = try run(deck: "# One\n\n---\n\n# Two\n\n---\n\n# Three", rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(rig).map(\.text), ["# One", "# Two"], "a step went on after the end")
    XCTAssertEqual(rig.readCalls, 1)
    XCTAssertEqual(rig.statuses.filter { $0.level == .error }.count, 0, "\(rig.statuses)")

    let warnings = rig.statuses.filter { $0.level == .warning }.map(\.text)

    XCTAssertEqual(warnings.count, 1, "\(rig.statuses)")

    let warning = try XCTUnwrap(warnings.first)

    XCTAssertTrue(warning.contains("slide pane"), warning)
    XCTAssertTrue(warning.contains("ended"), warning)
    XCTAssertTrue(outcome.out.contains("The presentation ended"), outcome.out)
  }

  /// Catches a notes pane that popped out, or closed, dropping the notes with no word to the
  /// presenter. The first send to it fails as not found. The presenter posts one notice that the
  /// notes are no longer shown, stops sending to it, and keeps stepping the slides.
  func testANotesPaneThatLeftPostsOneNoticeAndTheSlidesKeepStepping() throws {
    let rig = Rig()
    let ok: Reply = .value(.record(["handle": .string("h1")]))

    rig.placement = .value(.record(["outcome": .string("full-screen")]))
    rig.sends = [ok, ok, ok, .failure(.notFound, "the pane is not open in this launch"), ok]
    rig.reads = [Self.events(["next-slide", "next-slide", "stop-presentation"])]

    let deck = """
      # One

      <!-- notes: first -->

      ---

      # Two

      <!-- notes: second -->

      ---

      # Three

      <!-- notes: third -->
      """
    let outcome = try run(deck: deck, rig: rig)
    let sent = shown(rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(
      sent.map(\.style), ["slide", nil, "slide", nil, "slide"],
      "the third slide sent notes to a pane that left")
    XCTAssertEqual(sent.last?.text, "# Three\n\n<!--um-notes-->")
    XCTAssertEqual(rig.statuses.filter { $0.level == .error }.count, 0, "\(rig.statuses)")

    let notices = rig.statuses.filter { $0.text.contains("notes") }

    XCTAssertEqual(notices.count, 1, "\(rig.statuses)")

    let notice = try XCTUnwrap(notices.first)

    XCTAssertEqual(notice.level, .warning)
    XCTAssertTrue(notice.text.contains("no longer shown"), notice.text)
    XCTAssertTrue(outcome.out.contains("The presentation ended"), outcome.out)
  }

  /// Catches a presenter that errors, posts, or hangs when its own terminal pops out. The pop-out
  /// revokes the run, and the read that waits for a command fails as ended. The presenter ends
  /// without an error and posts nothing. The run stands revoked, and a rerun starts from the
  /// terminal where it is now.
  func testTheSourceTerminalPoppingOutRevokesTheRunAndEndsThePresenterQuietly() throws {
    let rig = Rig()

    rig.reads = [
      Self.events(["next-slide"]),
      .failure(.ended, "You revoked this program's control of uniterm panes."),
    ]

    let outcome = try run(deck: "# One\n\n---\n\n# Two", rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(rig).map(\.text), ["# One", "# Two"])
    XCTAssertEqual(rig.readCalls, 2)
    XCTAssertTrue(rig.statuses.isEmpty, "\(rig.statuses)")
    XCTAssertTrue(outcome.out.contains("The presentation ended"), outcome.out)
  }

  /// Catches a first slide that fails to send being swallowed. The run ends with an error that
  /// names the cause, and no command is read.
  func testAFirstSlideThatFailsToSendEndsTheRunNamingTheCause() throws {
    let rig = Rig()

    rig.sends = [.failure(.badArgument, "style: not one of slide")]

    let outcome = try run(deck: "# One", rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_RUNTIME_ERROR)
    XCTAssertTrue(outcome.failure.contains("the first slide did not show"), outcome.failure)
    XCTAssertTrue(outcome.err.contains("style: not one of slide"), outcome.err)
    XCTAssertEqual(rig.readCalls, 0)
  }

  /// Catches an interrupt that the loop swallows as an error to post, and a dropped event that
  /// ends the talk. A held key drops events, and the talk goes on.
  func testAnInterruptEndsTheRunAndADropIsPostedAndSurvived() throws {
    let interrupted = Rig()

    interrupted.reads = [.interrupted]

    var outcome = try run(deck: "# One", rig: interrupted)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_RUNTIME_ERROR)
    XCTAssertTrue(interrupted.statuses.isEmpty, "\(interrupted.statuses)")

    let dropping = Rig()

    dropping.reads = [
      .value(
        .record([
          "events": .array([]), "cursor": .integer(300), "dropped": .integer(40),
          "commands": .array([.string("next-slide")]),
        ])),
      Self.events(["stop-presentation"]),
    ]
    outcome = try run(deck: "# One", rig: dropping)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertTrue(
      dropping.statuses.contains { $0.level == .warning && $0.text.contains("dropped") })
  }

  /// Catches failed reads that end the talk in milliseconds. Each failure that does not end the run
  /// waits half a second through the pause hook, which the test replaces, so five failures span
  /// two seconds of waits and no test sleeps. The fifth ends the run with no wait after it.
  func testEachFailedReadWaitsBeforeTheNextOne() throws {
    let rig = Rig()

    rig.reads = Array(repeating: .failure(.failed, "the app is busy"), count: 9)

    let outcome = try run(deck: "# One", rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_RUNTIME_ERROR)
    XCTAssertEqual(rig.readCalls, 5)
    XCTAssertEqual(
      outcome.out.components(separatedBy: "\n").filter { $0.hasPrefix("paused ") },
      Array(repeating: "paused 0.5", count: 4))

    let quiet = Rig()

    quiet.reads = [Self.events(["stop-presentation"])]

    XCTAssertFalse(try run(deck: "# One", rig: quiet).out.contains("paused"))
  }

  /// Catches a read that fails over and over keeping the presenter alive forever. It posts each
  /// failure and ends after five in a row, and a good read in between resets the count.
  func testRepeatedReadFailuresEndTheRunAfterFive() throws {
    let rig = Rig()

    rig.reads = Array(repeating: .failure(.failed, "the app is busy"), count: 9)

    let outcome = try run(deck: "# One", rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_RUNTIME_ERROR)
    XCTAssertTrue(outcome.failure.contains("repeated failures"), outcome.failure)
    XCTAssertEqual(rig.readCalls, 5)
    XCTAssertEqual(rig.statuses.filter { $0.level == .error }.count, 5)

    let recovering = Rig()
    let bad: Reply = .failure(.failed, "the app is busy")

    recovering.reads = [
      bad, bad, bad, bad, Self.events(["next-slide"]), bad, bad, bad, bad,
      Self.events(["stop-presentation"]),
    ]

    let again = try run(deck: "# One", rig: recovering)

    XCTAssertEqual(again.status, UNITERM_SCRIPT_OK, again.failure)
  }

  // MARK: Go to Slide

  private func numbered(_ count: Int, title: (Int) -> String = { "Title \($0)" }) -> String {
    (1...count).map { "# \(title($0))" }.joined(separator: "\n\n---\n\n")
  }

  private let slideStyleArrow = "\u{25B6}"

  /// The index page the presenter should send: the entries from `first` through `last`, with the
  /// one at `highlight` marked, under a header that names the highlighted slide.
  private func indexPage(
    page: Int, of pages: Int, first: Int, last: Int, highlight: Int,
    title: (Int) -> String = { "Title \($0)" }
  ) -> String {
    let entries = (first...last).map {
      $0 == highlight ? "- **\(slideStyleArrow) \($0): \(title($0))**" : "- \($0): \(title($0))"
    }

    return "**Go to slide.** Page \(page) of \(pages).\n\n"
      + "Return jumps to **\(highlight): \(title(highlight))**.\n\n"
      + entries.joined(separator: "\n")
      + "\n\nUp and Down move. Left and Right turn the page. Escape closes."
  }

  /// Catches a typed number that never reaches Return, a jump that lands on the wrong slide, or a
  /// status bar that does not show the number as it grows. Two digit presses and Return show the
  /// slide the digits name, and the status bar reads the number after each press and the jump.
  func testTypedDigitsAndReturnShowThatSlideAndTheStatusBarFollowsTheNumber() throws {
    let rig = Rig()

    rig.reads = [
      Self.keyed([("go-to-slide", "1")]), Self.keyed([("go-to-slide", "2")]),
      Self.keyed([("jump-to-typed-slide", "return")]),
      Self.keyed([("stop-presentation", "palette")]),
    ]

    let outcome = try run(deck: numbered(30), rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(rig).map(\.text), ["# Title 1", "# Title 12"])
    XCTAssertEqual(
      rig.statuses.map(\.text),
      [
        "Go to slide: 1 of 30. Return jumps. Escape clears.",
        "Go to slide: 12 of 30. Return jumps. Escape clears.",
        "Slide 12 of 30.",
      ])
  }

  /// Catches an out-of-range number that moves the slide, shows nothing, or lingers to fire on a
  /// later Return. The slide stays, the status bar names the range, and a second Return does
  /// nothing because the number was cleared.
  func testANumberOutOfRangeLeavesTheSlideAndSaysTheRange() throws {
    let rig = Rig()

    rig.reads = [
      Self.keyed([("go-to-slide", "9"), ("go-to-slide", "9"), ("jump-to-typed-slide", "return")]),
      Self.keyed([("jump-to-typed-slide", "return"), ("go-to-slide", "0")]),
      Self.keyed([("jump-to-typed-slide", "return"), ("stop-presentation", "palette")]),
    ]

    let outcome = try run(deck: numbered(30), rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(rig).map(\.text), ["# Title 1"])

    let warnings = rig.statuses.filter { $0.level == .warning }.map(\.text)

    XCTAssertEqual(
      warnings,
      [
        "There is no slide 99. Slides run from 1 to 30.",
        "There is no slide 0. Slides run from 1 to 30.",
      ])
  }

  /// Catches a stale digit that survives a step and fires on a later Return. A step key clears the
  /// number, says so, and the Return after it does nothing.
  func testAStepKeyClearsATypedNumberSoALaterReturnDoesNothing() throws {
    let rig = Rig()

    rig.reads = [
      Self.keyed([("go-to-slide", "3"), ("next-slide", "right"), ("jump-to-typed-slide", "return")]
      ),
      Self.keyed([("stop-presentation", "palette")]),
    ]

    let outcome = try run(deck: numbered(30), rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(rig).map(\.text), ["# Title 1", "# Title 2"])
    XCTAssertEqual(
      rig.statuses.map(\.text),
      ["Go to slide: 3 of 30. Return jumps. Escape clears.", "Slide number cleared."])
  }

  /// Catches a typed number that never expires, one that expires on the read timeout, or digits
  /// that join across a long pause. The presenter's clock decides, with its own five-second
  /// interval measured from the last digit. A number left alone clears on a read that times out. A
  /// digit after the interval starts a new number. Digits inside it keep growing the number.
  func testATypedNumberClearsAfterItsOwnQuietIntervalAndNotTheReadTimeout() throws {
    let idle = Rig()

    idle.clock = [0, 100]
    idle.reads = [
      Self.keyed([("go-to-slide", "3")]), Self.quiet(),
      Self.keyed([("jump-to-typed-slide", "return"), ("stop-presentation", "palette")]),
    ]

    var outcome = try run(deck: numbered(30), rig: idle)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(idle).map(\.text), ["# Title 1"])
    XCTAssertEqual(idle.statuses.last?.text, "Slide number cleared.")
    XCTAssertTrue(idle.timeouts.allSatisfy { $0 == 1000 }, "\(idle.timeouts)")

    let stale = Rig()

    stale.clock = [0, 100]
    stale.reads = [
      Self.keyed([("go-to-slide", "1")]),
      Self.keyed([("go-to-slide", "2"), ("jump-to-typed-slide", "return")]),
      Self.keyed([("stop-presentation", "palette")]),
    ]
    outcome = try run(deck: numbered(30), rig: stale)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(stale).map(\.text), ["# Title 1", "# Title 2"])

    let growing = Rig()

    growing.clock = [0, 4, 8]
    growing.reads = [
      Self.keyed([("go-to-slide", "1")]), Self.keyed([("go-to-slide", "2")]),
      Self.keyed([("jump-to-typed-slide", "return"), ("stop-presentation", "palette")]),
    ]
    outcome = try run(deck: numbered(30), rig: growing)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(growing).map(\.text), ["# Title 1", "# Title 12"])
  }

  /// Catches Return or Escape with nothing typed and no index doing anything. Neither shows a slide
  /// or posts a status, so a Return meant for a tabbed link is never answered by the presenter.
  func testReturnAndEscapeWithNothingTypedDoNothing() throws {
    let rig = Rig()

    rig.reads = [
      Self.keyed([
        ("jump-to-typed-slide", "return"), ("clear-typed-slide", "escape"),
        ("stop-presentation", "palette"),
      ])
    ]

    let outcome = try run(deck: numbered(5), rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(rig).map(\.text), ["# Title 1"])
    XCTAssertEqual(rig.statuses.map(\.text), [])
  }

  /// Catches Escape on a typed number leaving it standing. Escape clears it and says so.
  func testEscapeClearsATypedNumber() throws {
    let rig = Rig()

    rig.reads = [
      Self.keyed([
        ("go-to-slide", "4"), ("clear-typed-slide", "escape"), ("jump-to-typed-slide", "return"),
        ("stop-presentation", "palette"),
      ])
    ]

    let outcome = try run(deck: numbered(5), rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(rig).map(\.text), ["# Title 1"])
    XCTAssertEqual(rig.statuses.last?.text, "Slide number cleared.")
  }

  /// Catches Home and End that step instead of jumping. Each shows the first or last slide from
  /// wherever the talk is.
  func testHomeAndEndShowTheFirstAndLastSlide() throws {
    let rig = Rig()

    rig.reads = [
      Self.keyed([
        ("next-slide", "right"), ("last-slide", "end"), ("first-slide", "home"),
        ("stop-presentation", "palette"),
      ])
    ]

    let outcome = try run(deck: numbered(30), rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(
      shown(rig).map(\.text), ["# Title 1", "# Title 2", "# Title 30", "# Title 1"])
  }

  /// Catches an index that the palette cannot open, one that does not open on the current slide, or
  /// one that Down cannot walk across a page into the next. Go to Slide from the palette shows page
  /// one with the first entry highlighted. Twelve Downs reach the first entry of page two, and
  /// Return jumps to it.
  func testTheIndexOpensFromThePaletteAndDownWalksAcrossPagesToAJump() throws {
    let rig = Rig()

    rig.reads = [
      Self.keyed([("go-to-slide", "palette")]),
      Self.keyed(Array(repeating: ("next-slide", "down"), count: 12)),
      Self.keyed([("jump-to-typed-slide", "return"), ("stop-presentation", "palette")]),
    ]

    let outcome = try run(deck: numbered(30), rig: rig)
    let sent = shown(rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(sent.count, 15)
    XCTAssertEqual(sent[1].text, indexPage(page: 1, of: 3, first: 1, last: 12, highlight: 1))
    XCTAssertEqual(sent[1].style, "slide")
    XCTAssertEqual(sent[1].folder, Self.folder)
    XCTAssertEqual(sent[12].text, indexPage(page: 1, of: 3, first: 1, last: 12, highlight: 12))
    XCTAssertEqual(sent[13].text, indexPage(page: 2, of: 3, first: 13, last: 24, highlight: 13))
    XCTAssertEqual(sent[14].text, "# Title 13")
    XCTAssertEqual(rig.statuses.last?.text, "Slide 13 of 30.")
  }

  /// Catches an index that opens on the first slide instead of the current one, and an Escape that
  /// leaves the index showing. The highlight opens on slide 14, which is on page two, and Escape
  /// shows the current slide again with nothing posted.
  func testTheHighlightOpensOnTheCurrentSlideAndEscapeReturnsToIt() throws {
    let rig = Rig()

    rig.reads = [
      Self.keyed(
        Array(repeating: ("next-slide", "right"), count: 13) + [("go-to-slide", "palette")]),
      Self.keyed([("clear-typed-slide", "escape"), ("stop-presentation", "palette")]),
    ]

    let outcome = try run(deck: numbered(30), rig: rig)
    let sent = shown(rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(sent.count, 16)
    XCTAssertEqual(sent[14].text, indexPage(page: 2, of: 3, first: 13, last: 24, highlight: 14))
    XCTAssertEqual(sent[15].text, "# Title 14")
    XCTAssertEqual(sent[15].style, "slide")
    XCTAssertEqual(rig.statuses.map(\.text), [])
  }

  /// Catches page keys that move the slide instead of the index, and ends of the index that wrap or
  /// fail silently. Right and Space turn the page forward, Left turns it back, and a page past
  /// either end says so. The highlight keeps its place in the page, clamped to the last entry.
  func testPageKeysTurnTheIndexAndTheEndsSayWhichEnd() throws {
    let rig = Rig()

    rig.reads = [
      Self.keyed([
        ("go-to-slide", "palette"), ("next-slide", "right"), ("next-slide", "space"),
        ("next-slide", "page-down"), ("previous-slide", "left"), ("previous-slide", "page-up"),
        ("previous-slide", "left"), ("stop-presentation", "palette"),
      ])
    ]

    let outcome = try run(deck: numbered(30), rig: rig)
    let sent = shown(rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(sent.count, 6)
    XCTAssertEqual(sent[2].text, indexPage(page: 2, of: 3, first: 13, last: 24, highlight: 13))
    XCTAssertEqual(sent[3].text, indexPage(page: 3, of: 3, first: 25, last: 30, highlight: 25))
    XCTAssertEqual(sent[4].text, indexPage(page: 2, of: 3, first: 13, last: 24, highlight: 13))
    XCTAssertEqual(sent[5].text, indexPage(page: 1, of: 3, first: 1, last: 12, highlight: 1))
    XCTAssertEqual(
      rig.statuses.map(\.text),
      ["This is the last page of the index.", "This is the first page of the index."])
  }

  /// Catches Home and End in the index that leave the slide instead of the highlight. While the
  /// index shows they move the highlight to the first and last entry, and the slide stays.
  func testHomeAndEndMoveTheHighlightWhileTheIndexShows() throws {
    let rig = Rig()

    rig.reads = [
      Self.keyed([
        ("go-to-slide", "palette"), ("last-slide", "end"), ("first-slide", "home"),
        ("stop-presentation", "palette"),
      ])
    ]

    let outcome = try run(deck: numbered(30), rig: rig)
    let sent = shown(rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(sent.count, 4)
    XCTAssertEqual(sent[2].text, indexPage(page: 3, of: 3, first: 25, last: 30, highlight: 30))
    XCTAssertEqual(sent[3].text, indexPage(page: 1, of: 3, first: 1, last: 12, highlight: 1))
  }

  /// Catches a highlight that beats a typed number on Return, and a typed number that survives a
  /// highlight move. A number typed in the index wins over the highlight. Moving the highlight
  /// clears it, so the highlight wins after that.
  func testATypedNumberBeatsTheHighlightUntilTheHighlightMoves() throws {
    let typed = Rig()

    typed.reads = [
      Self.keyed([
        ("go-to-slide", "palette"), ("go-to-slide", "7"), ("jump-to-typed-slide", "return"),
        ("stop-presentation", "palette"),
      ])
    ]

    var outcome = try run(deck: numbered(30), rig: typed)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(typed).last?.text, "# Title 7")

    let moved = Rig()

    moved.reads = [
      Self.keyed([
        ("go-to-slide", "palette"), ("go-to-slide", "7"), ("next-slide", "down"),
        ("jump-to-typed-slide", "return"), ("stop-presentation", "palette"),
      ])
    ]
    outcome = try run(deck: numbered(30), rig: moved)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(shown(moved).last?.text, "# Title 2")
  }

  /// Catches a title that carries Markdown into the index, a title that runs past one line, a slide
  /// that lists with a heading that is not its own, and slide numbers that count a slide the deck
  /// drops. The title's image, tag, entity, emphasis, and link all show as text. A heading inside
  /// a code fence is no title. A slide with no heading lists by number. A whitespace-only slide is
  /// gone, so the last slide is number four.
  func testTitlesShowAsEscapedTextOnOneLineAndSlidesWithoutOneListByNumber() throws {
    let deck = [
      "# ![x](https://e.example/a.png) <b>hi</b> &amp; *a* [l](u)",
      "Just text, no heading.",
      "```text\n# not a title\n```\n\n## Real ##",
      "   ",
      "# " + String(repeating: "x", count: 100),
    ].joined(separator: "\n\n---\n\n")

    let rig = Rig()

    rig.reads = [Self.keyed([("go-to-slide", "palette"), ("stop-presentation", "palette")])]

    let outcome = try run(deck: deck, rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)

    let index = try XCTUnwrap(shown(rig).last).text
    let lines = index.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }

    XCTAssertEqual(
      lines,
      [
        "- **\(slideStyleArrow) 1: "
          + #"\!\[x\]\(https\:\/\/e\.example\/a\.png\) \<b\>hi\<\/b\> \&amp\; \*a\* \[l\]\(u\)**"#,
        "- 2",
        "- 3: Real",
        "- 4: " + String(repeating: "x", count: 60) + "...",
      ])

    XCTAssertTrue(index.contains("Page 1 of 1."))
  }

  /// Catches an index page over the size cap, or an entry that runs onto a second line, in the worst
  /// case: titles of four-byte characters, and titles that are all punctuation. Every page of a
  /// long deck fits the slide byte limit, and holds at most twelve entries of one line each.
  func testEveryIndexPageFitsTheSizeCapWithOneLinePerEntry() throws {
    let wide = String(repeating: "\u{1F600}", count: 100)
    let marks = String(repeating: "*", count: 100)
    let rig = Rig()

    rig.reads = [
      Self.keyed(
        [("go-to-slide", "palette")] + Array(repeating: ("next-slide", "right"), count: 2)
          + [("stop-presentation", "palette")])
    ]

    let outcome = try run(
      deck: numbered(30, title: { $0 % 2 == 0 ? wide : marks }), rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)

    let pages = shown(rig).dropFirst()

    XCTAssertEqual(pages.count, 3)

    for page in pages {
      XCTAssertLessThanOrEqual(page.text.utf8.count, 12288)

      let entries = page.text.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }

      XCTAssertLessThanOrEqual(entries.count, 12)
      XCTAssertEqual(page.text.components(separatedBy: "\n\n").count, 4, "a blank line in an entry")
    }
  }

  /// Catches the index or the typed number reaching the slide pane when a notes window is open, and
  /// the notes failing to come back. With notes, the index and the typed number show in the notes
  /// window, which the audience does not see. The slide pane keeps the slide until a jump. Escape
  /// restores the slide's notes. A jump shows the new slide and its notes.
  func testWithANotesWindowTheIndexAndTheTypedNumberShowThereAndNotInTheSlidePane() throws {
    let rig = Rig()

    rig.placement = .value(.record(["outcome": .string("full-screen")]))
    rig.reads = [
      Self.keyed([
        ("go-to-slide", "palette"), ("next-slide", "down"), ("clear-typed-slide", "escape"),
        ("go-to-slide", "2"), ("jump-to-typed-slide", "return"), ("stop-presentation", "palette"),
      ])
    ]

    let deck = (1...3).map { "# Title \($0)\n\n<!-- notes: note \($0) -->" }
      .joined(separator: "\n\n---\n\n")
    let outcome = try run(deck: deck, rig: rig)
    let sent = shown(rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(
      sent.map(\.style), ["slide", nil, nil, nil, nil, nil, "slide", nil],
      sent.map { $0.text }.joined(separator: " | "))

    XCTAssertEqual(sent[1].text, "note 1")
    XCTAssertEqual(
      sent[2].text, indexPage(page: 1, of: 1, first: 1, last: 3, highlight: 1))
    XCTAssertEqual(
      sent[3].text, indexPage(page: 1, of: 1, first: 1, last: 3, highlight: 2))
    XCTAssertEqual(sent[4].text, "note 1")
    XCTAssertEqual(
      sent[5].text, "**Go to slide:** 2 of 3\n\nReturn jumps. Escape clears.")
    XCTAssertEqual(sent[6].text, "# Title 2\n\n<!--um-notes-->")
    XCTAssertEqual(sent[7].text, "note 2")
  }

  /// Catches an index that is still open after the notes window it showed in is gone. The next
  /// highlight move would draw the index in the slide pane, in front of the audience. When the
  /// notes window is lost while the index shows there, the index closes and the status bar says so.
  /// Down then steps the slide, and Go to Slide from the palette follows the rule for no notes
  /// window and shows the index in the slide pane.
  func testLosingTheNotesWindowWhileTheIndexShowsThereClosesTheIndex() throws {
    let rig = Rig()
    let ok: Reply = .value(.record(["handle": .string("h1")]))

    rig.placement = .value(.record(["outcome": .string("full-screen")]))
    rig.sends = [ok, ok, ok, .failure(.notFound, "the pane is not open in this launch"), ok]
    rig.reads = [
      Self.keyed([
        ("go-to-slide", "palette"), ("next-slide", "down"), ("next-slide", "down"),
        ("go-to-slide", "palette"), ("stop-presentation", "palette"),
      ])
    ]

    let deck = (1...3).map { "# Title \($0)\n\n<!-- notes: note \($0) -->" }
      .joined(separator: "\n\n---\n\n")
    let outcome = try run(deck: deck, rig: rig)
    let sent = shown(rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(sent.count, 6, sent.map { $0.text }.joined(separator: " | "))
    XCTAssertEqual(sent[4].style, "slide")
    XCTAssertEqual(sent[4].text, "# Title 2\n\n<!--um-notes-->", "the index drew in the slide pane")
    XCTAssertEqual(sent[5].style, "slide")
    XCTAssertEqual(sent[5].text, indexPage(page: 1, of: 1, first: 1, last: 3, highlight: 2))

    let warnings = rig.statuses.filter { $0.level == .warning }.map(\.text)

    XCTAssertEqual(warnings.count, 1, "\(rig.statuses)")
    XCTAssertTrue(warnings[0].contains("no longer shown"), warnings[0])
    XCTAssertTrue(warnings[0].contains("index closed"), warnings[0])
  }

  /// Catches an index that closes before the jump it leads to has drawn. A jump whose slide fails
  /// to draw leaves the index showing, so the next Down moves the highlight and does not step.
  func testAJumpWhoseSlideFailsToDrawLeavesTheIndexOpen() throws {
    let rig = Rig()
    let ok: Reply = .value(.record(["handle": .string("h1")]))

    rig.sends = [ok, ok, .failure(.refused, "the viewer is busy"), ok]
    rig.reads = [
      Self.keyed([
        ("go-to-slide", "palette"), ("jump-to-typed-slide", "return"), ("next-slide", "down"),
        ("stop-presentation", "palette"),
      ])
    ]

    let outcome = try run(deck: numbered(5), rig: rig)
    let sent = shown(rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(sent.count, 4, sent.map { $0.text }.joined(separator: " | "))
    XCTAssertEqual(sent[3].text, indexPage(page: 1, of: 1, first: 1, last: 5, highlight: 2))
    XCTAssertEqual(rig.statuses.filter { $0.level == .error }.count, 1, "\(rig.statuses)")
  }

  /// Catches a title taken from a line the viewer renders as no heading. A line starting with a
  /// hash inside a pre block or an HTML comment is raw text there, so the slide's title is its
  /// first real heading after the block.
  func testAHeadingLikeLineInsideAnHtmlBlockIsNoTitle() throws {
    let deck = [
      "<pre>\n# not a title\n\n# nor this\n</pre>\n\n## Real One",
      "<!--\n# hidden\n-->\n\n## Real Two",
      "<!-- one line -->\n# Real Three",
    ].joined(separator: "\n\n---\n\n")
    let rig = Rig()

    rig.reads = [Self.keyed([("go-to-slide", "palette"), ("stop-presentation", "palette")])]

    let outcome = try run(deck: deck, rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)

    let lines = try XCTUnwrap(shown(rig).last).text.components(separatedBy: "\n")
      .filter { $0.hasPrefix("- ") }

    XCTAssertEqual(
      lines, ["- **\(slideStyleArrow) 1: Real One**", "- 2: Real Two", "- 3: Real Three"])
  }

  // MARK: PDF and folder inputs

  /// Runs the presenter on a PDF or a folder input, as the command would pass it.
  private func runInput(
    kind: Int32, name: String, pageCount: Int = 0, titles: [(page: UInt32, title: String)] = [],
    images: [String] = [], rig: Rig
  ) throws -> Outcome {
    let hook =
      "(import uniterm)\n(setdyn :presenter-pause (fn [s] (print \"paused \" s) (flush)))\n"
    let text = try XCTUnwrap(String(data: try Self.example(), encoding: .utf8))
      .replacingOccurrences(of: "(import uniterm)\n", with: hook)
    let source = Array(text.utf8)
    var failure = uniterm_script_failure()
    var status = UNITERM_SCRIPT_OK

    let folderPointer = strdup(Self.folder)
    let namePointer = strdup(name)
    let titlePointers = titles.map { strdup($0.title) }
    let imagePointers = images.map { strdup($0) }
    let pages = titles.map(\.page)

    defer {
      free(folderPointer)
      free(namePointer)
      for pointer in titlePointers + imagePointers { free(pointer) }
    }

    let captured = capture {
      withExtendedLifetime(rig) {
        var host = uniterm_host(
          userdata: Unmanaged.passUnretained(rig).toOpaque(), post_status: Self.statusCallback,
          call: Self.callback)

        status = source.withUnsafeBufferPointer { code in
          pages.withUnsafeBufferPointer { pageBuffer in
            titlePointers.map { UnsafePointer($0) }.withUnsafeBufferPointer { titleBuffer in
              imagePointers.map { UnsafePointer($0) }.withUnsafeBufferPointer { imageBuffer in
                var input = uniterm_input()

                input.kind = kind
                input.folder = UnsafePointer(folderPointer)
                input.name = UnsafePointer(namePointer)
                input.page_count = pageCount
                input.title_count = titles.count
                input.title_pages = pageBuffer.baseAddress
                input.titles = titleBuffer.baseAddress
                input.image_count = images.count
                input.images = imageBuffer.baseAddress

                return uniterm_janet_run_declared(
                  &host, "presenter.janet", code.baseAddress, code.count,
                  uniterm_janet_default_sandbox, nil, 0, &input, &failure)
              }
            }
          }
        }
      }
    }

    let message = withUnsafeBytes(of: failure.message) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }

    return Outcome(status: status, failure: message, out: captured.out, err: captured.err)
  }

  /// Catches a PDF deck that is not one slide per page, that shows a page by another address than
  /// the percent-encoded canonical name with its page fragment, or that loses the outline titles
  /// from the index. A name with a space, a hash, a percent sign, and a parenthesis needs every
  /// one escaped, and the alt text keeps the name as it is with Markdown escaped.
  func testAPDFDeckIsOneSlidePerPageNamedByItsEscapedAddress() throws {
    let rig = Rig()

    rig.reads = [
      Self.events(
        ["next-slide", "next-slide", "go-to-slide", "stop-presentation"], input: "palette")
    ]

    let outcome = try runInput(
      kind: Int32(UNITERM_INPUT_PDF), name: "My #1 (100%).PDF", pageCount: 3,
      titles: [(1, "Intro"), (3, "Caf\u{E9} [end]")], rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)

    let texts = shown(rig).map(\.text)
    let address = "My%20%231%20%28100%25%29.PDF"

    XCTAssertEqual(
      Array(texts.prefix(3)),
      [
        "![Page 1](\(address)#page=1)", "![Page 2](\(address)#page=2)",
        "![Page 3](\(address)#page=3)",
      ])
    XCTAssertEqual(shown(rig).first?.folder, Self.folder)

    let index = try XCTUnwrap(texts.last)

    XCTAssertTrue(index.contains("1: Intro"), index)
    XCTAssertTrue(index.contains("- 2"), index)
    XCTAssertTrue(index.contains("3: Caf\u{E9} \\[end\\]"), index)
    XCTAssertTrue(outcome.out.contains("Presenting 3 slides"), outcome.out)
  }

  /// Catches a name with every byte needing an escape, at the longest a name can be, producing a
  /// slide the viewer would refuse for size or an address that decodes to another name.
  func testAPDFNameOfEveryEscapedByteFitsAndRoundTrips() throws {
    let rig = Rig()

    rig.reads = [Self.events(["stop-presentation"])]

    let name = String(repeating: "\u{E9}", count: 127) + ".pdf"
    let outcome = try runInput(
      kind: Int32(UNITERM_INPUT_PDF), name: name, pageCount: 1, rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)

    let slide = try XCTUnwrap(shown(rig).first)

    XCTAssertEqual(slide.text, "![Page 1](\(String(repeating: "%C3%A9", count: 127)).pdf#page=1)")
    XCTAssertEqual(slide.text.removingPercentEncoding?.contains(name), true)
    XCTAssertLessThan(slide.bytes, 12_288)
  }

  /// Catches a name with a control character reaching a slide, and a pane opening for it. The run
  /// ends first, with the reason, so no pane is asked for.
  func testAPDFNameWithAControlCharacterEndsTheRunBeforeAnyPane() throws {
    let rig = Rig()
    let outcome = try runInput(
      kind: Int32(UNITERM_INPUT_PDF), name: "bad\u{1}.pdf", pageCount: 1, rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_RUNTIME_ERROR)
    XCTAssertTrue(outcome.err.contains("control character"), outcome.err)
    XCTAssertTrue(layouts(rig).isEmpty)
    XCTAssertTrue(shown(rig).isEmpty)
  }

  /// Catches a folder deck that is not one slide per image, in the order given, with each name as
  /// its alt text, and an empty folder that opens a pane.
  func testAFolderDeckIsOneSlidePerImageAndAnEmptyOneIsRefused() throws {
    let rig = Rig()

    rig.reads = [Self.events(["next-slide", "stop-presentation"], input: "right")]

    let outcome = try runInput(
      kind: Int32(UNITERM_INPUT_FOLDER), name: "talk", images: ["a b.png", "c_[1].jpg"], rig: rig)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.failure + outcome.err)
    XCTAssertEqual(
      shown(rig).map(\.text), ["![a b\\.png](a%20b.png)", "![c\\_\\[1\\]\\.jpg](c_%5B1%5D.jpg)"])

    let empty = Rig()
    let refused = try runInput(kind: Int32(UNITERM_INPUT_FOLDER), name: "talk", rig: empty)

    XCTAssertEqual(refused.status, UNITERM_SCRIPT_RUNTIME_ERROR)
    XCTAssertTrue(refused.err.contains("no image"), refused.err)
    XCTAssertTrue(layouts(empty).isEmpty)
  }
}
