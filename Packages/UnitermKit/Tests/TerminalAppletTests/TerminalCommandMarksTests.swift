import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import StatusKit
import Theme
import XCTest

@testable import TerminalApplet
@testable import TerminalSurface

private let geometry = TerminalGridGeometry(
  cellSize: CGSize(width: 8, height: 16), origin: CGPoint(x: 2, y: 2))

private func command(
  _ number: UInt32, _ state: TerminalCommand.State = .finished, exit: Int? = 0,
  seconds: Double = 0, rows: Range<Int> = 0..<1, startsInView: Bool = true, textEnd: Int = 10
) -> TerminalCommand {
  TerminalCommand(
    result: TerminalCommandResult(
      number: TerminalCommandNumber(rawValue: number), exitCode: state == .finished ? exit : nil,
      duration: .seconds(seconds)),
    state: state, rows: rows, prompt: rows.lowerBound..<rows.lowerBound, line: rows,
    output: rows.upperBound..<rows.upperBound, startsInView: startsInView,
    firstRowTextEnd: textEnd)
}

private func commands(
  _ visible: [TerminalCommand], alternate: Bool = false, started: UInt64 = 0
) -> TerminalCommands {
  TerminalCommands(
    visible: visible, lastFinished: visible.last { $0.state == .finished }?.result,
    hasMarks: true, isAlternateScreen: alternate, startedCount: started)
}

/// The command stripes and details: how they are laid out, how often the session is asked, and what
/// the applet draws and says with the answer. The session is a fake. Where the real one draws its
/// grid is proved in `TerminalCommandTests`.
@MainActor
final class TerminalCommandMarksTests: XCTestCase {
  private var retained: [TerminalApplet] = []
  private var hosts: [RecordingHost] = []

  private func makeApplet() -> (TerminalApplet, FakeSession, NSWindow) {
    let engine = FakeEngine()
    let applet = TerminalApplet(engine: engine, directories: .testing())
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.contentView = applet.view
    addTeardownBlock { @MainActor in window.close() }

    let host = RecordingHost()
    hosts.append(host)
    applet.host = host
    applet.start(origin: .user)
    applet.view.layoutSubtreeIfNeeded()
    retained.append(applet)

    return (applet, engine.sessions[0], window)
  }

  private func show(
    _ visible: [TerminalCommand], alternate: Bool = false, in applet: TerminalApplet,
    _ session: FakeSession
  ) {
    session.commandsAnswer = commands(visible, alternate: alternate)
    session.onEvent?(.commandsChanged)
    applet.commandRefresh.flushNow()
  }

  // MARK: Durations

  /// Catches a duration that rounds up into a unit it has not reached, one shown for a quick
  /// command, and a format that differs from the one the user chose.
  func testADurationShowsFromTwoSeconds() {
    let cases: [(Duration, String?)] = [
      (.milliseconds(1999), nil), (.seconds(2), "2.0s"), (.milliseconds(4250), "4.2s"),
      (.milliseconds(9999), "9.9s"), (.seconds(48), "48s"), (.milliseconds(59_960), "59s"),
      (.seconds(60), "1m 00s"), (.seconds(72), "1m 12s"), (.seconds(3599), "59m 59s"),
      (.seconds(3600), "1h 00m"), (.seconds(3780), "1h 03m"),
    ]

    for (duration, shown) in cases {
      XCTAssertEqual(CommandDuration.shown(duration), shown, "\(duration)")
    }
  }

  /// Catches a tooltip or a spoken label that says nothing for a quick command, or that VoiceOver
  /// would read as meters.
  func testASpokenDurationNamesEveryDurationInWords() {
    let cases: [(Duration, String)] = [
      (.milliseconds(40), "under 0.1 seconds"), (.milliseconds(400), "0.4 seconds"),
      (.seconds(1), "1.0 second"), (.seconds(48), "48 seconds"),
      (.seconds(61), "1 minute 1 second"), (.seconds(3780), "1 hour 3 minutes"),
    ]

    for (duration, spoken) in cases {
      XCTAssertEqual(CommandDuration.spoken(duration), spoken, "\(duration)")
    }
  }

  // MARK: Layout

  /// Catches a stripe of the wrong color or width, one on a prompt that ran nothing, one that
  /// misses a command's rows, and a missing code that reads as a failure.
  func testEachStateHasItsStripeBesideItsRows() {
    let stripes = CommandStripe.layout(
      commands([
        command(1, exit: 0, rows: 0..<2), command(2, exit: 7, rows: 2..<3),
        command(3, exit: nil, rows: 3..<4), command(4, .running, rows: 4..<6),
        command(5, .prompt, rows: 6..<7),
      ]), in: geometry)

    XCTAssertEqual(stripes.map(\.style), [.succeeded, .failed, .noExitCode, .running])
    XCTAssertEqual(
      stripes.map(\.frame),
      [
        CGRect(x: 1, y: 2, width: 3, height: 31), CGRect(x: 1, y: 34, width: 5, height: 15),
        CGRect(x: 1, y: 50, width: 3, height: 15), CGRect(x: 1, y: 66, width: 3, height: 31),
      ])
  }

  /// Catches stripes or details drawn beside a full-screen program.
  func testTheAlternateScreenHasNeitherStripesNorDetails() {
    let shown = commands([command(1, exit: 1, seconds: 9)], alternate: true)

    XCTAssertEqual(CommandStripe.layout(shown, in: geometry), [])
    XCTAssertEqual(
      CommandDetail.layout(shown, in: geometry, columns: 80) { CGFloat($0.count * 8) }, [])
  }

  /// Catches details that cover the terminal's text, sit on a row that is not the command's first,
  /// show a code the shell never sent, or show for a quick command that succeeded.
  func testDetailsShowOnlyWhereTheyFitAndOnlyWhatIsWorthSaying() {
    func details(_ visible: [TerminalCommand]) -> [String] {
      CommandDetail.layout(commands(visible), in: geometry, columns: 40) { CGFloat($0.count * 8) }
        .map(\.text)
    }

    XCTAssertEqual(details([command(1, exit: 2, seconds: 48)]), ["\u{2717} 2 \u{00B7} 48s"])
    XCTAssertEqual(details([command(1, exit: 2)]), ["\u{2717} 2"])
    XCTAssertEqual(details([command(1, exit: 0, seconds: 4.25)]), ["4.2s"])
    XCTAssertEqual(details([command(1, exit: nil, seconds: 3)]), ["3.0s"])
    XCTAssertEqual(details([command(1, exit: nil)]), [])
    XCTAssertEqual(details([command(1, exit: 0)]), [])
    XCTAssertEqual(details([command(1, .running)]), [])
    XCTAssertEqual(details([command(1, .prompt)]), [])
    XCTAssertEqual(details([command(1, exit: 1, startsInView: false)]), [])

    // "✗ 1" takes three of the 40 columns, two cells past the text.
    XCTAssertEqual(details([command(1, exit: 1, textEnd: 35)]), ["\u{2717} 1"])
    XCTAssertEqual(details([command(1, exit: 1, textEnd: 36)]), [])
    XCTAssertEqual(details([command(1, exit: 1, textEnd: 40)]), [], "a full row or right prompt")
  }

  /// Catches details placed over the row's text, or on another row.
  func testDetailsStartTwoCellsPastTheText() throws {
    let detail = try XCTUnwrap(
      CommandDetail.layout(
        commands([command(1, exit: 1, rows: 3..<5, textEnd: 10)]), in: geometry, columns: 40
      ) { _ in 24 }.first)

    XCTAssertEqual(detail.frame, CGRect(x: 2 + 12 * 8, y: 2 + 3 * 16, width: 24, height: 16))
  }

  // MARK: Refresh

  /// Catches a session asked once per change while output scrolls, which puts a query and the
  /// terminal's lock on the main thread thousands of times a second, and a last change dropped with
  /// the rest.
  func testOutputThatScrollsAsksAtMostOnceAFrame() {
    let refresh = TerminalCommandRefresh()
    var time = SuspendingClock.now
    var scheduled: [(Duration, @MainActor () -> Void)] = []
    var flushed: [Set<AppletTabID>] = []
    let tab = AppletTabID.make()
    let other = AppletTabID.make()

    refresh.interval = { .milliseconds(16) }
    refresh.now = { time }
    refresh.schedule = { scheduled.append(($0, $1)) }
    refresh.flush = { flushed.append($0) }

    for _ in 0..<100 { refresh.request(tab) }
    refresh.request(other)

    XCTAssertEqual(flushed, [[tab]], "the first change did not wait")
    XCTAssertEqual(scheduled.map(\.0), [.milliseconds(16)])

    time = time.advanced(by: .milliseconds(16))
    scheduled.removeFirst().1()

    XCTAssertEqual(flushed, [[tab], [tab, other]])
    XCTAssertTrue(scheduled.isEmpty)

    refresh.request(tab)
    XCTAssertEqual(flushed.count, 2)

    // A flush made for a screenshot takes the pending tab, and the frame's timer finds nothing.
    refresh.flushNow()
    XCTAssertEqual(flushed.count, 3)

    time = time.advanced(by: .milliseconds(16))
    scheduled.removeFirst().1()
    XCTAssertEqual(flushed.count, 3)
  }

  /// Catches a timer that fires less than a frame after a screenshot's flush and asks again.
  func testAChangeAfterAnEarlyFlushStillWaitsAFrame() {
    let refresh = TerminalCommandRefresh()
    var time = SuspendingClock.now
    var scheduled: [(Duration, @MainActor () -> Void)] = []
    var flushed = 0
    let tab = AppletTabID.make()

    refresh.interval = { .milliseconds(16) }
    refresh.now = { time }
    refresh.schedule = { scheduled.append(($0, $1)) }
    refresh.flush = { _ in flushed += 1 }

    refresh.request(tab)
    refresh.request(tab)
    time = time.advanced(by: .milliseconds(10))
    refresh.flushNow()
    refresh.request(tab)
    time = time.advanced(by: .milliseconds(6))
    scheduled.removeFirst().1()

    XCTAssertEqual(flushed, 2)
    XCTAssertEqual(scheduled.map(\.0), [.milliseconds(10)])
  }

  // MARK: The applet

  /// Catches a gutter that takes width only once marks arrive, which would resize the grid, and a
  /// link preview that sits over the gutter.
  func testTheGutterIsThereBeforeAnyMarkAndMovesNothingAfter() {
    let (applet, session, _) = makeApplet()
    let before = session.view.convert(session.view.bounds, to: applet.view)

    XCTAssertEqual(before, NSRect(x: 8, y: 0, width: 392, height: 300))
    XCTAssertEqual(applet.commandGutter.frame, NSRect(x: 0, y: 0, width: 8, height: 300))
    XCTAssertFalse(applet.commandGutter.isHidden)

    session.commandsAnswer = TerminalCommands(
      visible: [], lastFinished: nil, hasMarks: false, isAlternateScreen: false)
    session.onEvent?(.commandsChanged)
    applet.commandRefresh.flushNow()

    XCTAssertEqual(applet.commandGutter.stripes, [], "a tab with no marks has a stripe")
    XCTAssertEqual(applet.commandGutter.accessibilityChildren()?.count, 0)

    show([command(1, exit: 1, rows: 0..<2)], in: applet, session)

    XCTAssertEqual(session.view.convert(session.view.bounds, to: applet.view), before)
    XCTAssertEqual(applet.commandGutter.stripes.count, 1)

    session.onEvent?(.linkHovered("https://example.com"))
    XCTAssertEqual(applet.linkPreview.frame.minX, 16, "8 points past the gutter")
  }

  /// Catches a tab's stripes left beside another tab's terminal.
  func testTheGutterShowsTheSelectedTabsCommands() {
    let (applet, session, _) = makeApplet()

    show([command(1, exit: 1)], in: applet, session)
    applet.openResolvedTab()

    XCTAssertEqual(applet.commandGutter.stripes, [])
    XCTAssertEqual(applet.commandDetails.details, [])

    applet.selectTab(at: 0)

    XCTAssertEqual(applet.commandGutter.stripes.map(\.style), [.failed])
  }

  /// Catches the status bar, the inspector, and the details reading a failed code from different
  /// places. A code past 255 is the one that shows it, since the engine's own action caps it.
  func testACodeAbove255ReadsTheSameEverywhere() throws {
    let (applet, session, _) = makeApplet()

    session.onEvent?(.commandFinished(exitCode: 1, duration: .zero))
    show([command(1, exit: 256)], in: applet, session)

    XCTAssertEqual(applet.segments.last?.text, "256")
    XCTAssertEqual(applet.commandDetails.details.map(\.text), ["\u{2717} 256"])

    let fields = applet.inspectionSections(of: applet.publishedTabs.selected).flatMap(\.fields)

    XCTAssertEqual(fields.first { $0.id == "exit-code" }?.value, .text("256"))
  }

  /// Catches a status bar and an inspector that keep an old code when a command ends behind a full
  /// screen program, such as an `ssh` that drops under a remote editor. The session reports no
  /// change of the commands until that screen goes, only that the command finished.
  func testACommandThatEndsBehindTheAlternateScreenReachesTheStatusBar() {
    let (applet, session, _) = makeApplet()

    show([], alternate: true, in: applet, session)

    session.commandsAnswer = TerminalCommands(
      visible: [],
      lastFinished: TerminalCommandResult(
        number: TerminalCommandNumber(rawValue: 1), exitCode: 7, duration: .seconds(1)),
      hasMarks: true, isAlternateScreen: true)
    session.onEvent?(.commandFinished(exitCode: 7, duration: .seconds(1)))
    applet.commandRefresh.flushNow()

    XCTAssertEqual(applet.segments.last?.text, "7")

    let fields = applet.inspectionSections(of: applet.publishedTabs.selected).flatMap(\.fields)

    XCTAssertEqual(fields.first { $0.id == "exit-code" }?.value, .text("7"))
  }

  /// Catches an element left where its stripe was, or saying what its command was doing, when the
  /// stripes move or the window does and nothing asks for the elements again.
  func testAStripesElementStaysWithItsStripe() throws {
    let (applet, session, window) = makeApplet()
    let gutter = applet.commandGutter

    func stripeOnScreen() -> NSRect {
      window.convertToScreen(gutter.convert(gutter.stripes[0].frame, to: nil))
    }

    show([command(1, .running, rows: 0..<1)], in: applet, session)

    let element = try XCTUnwrap(
      gutter.accessibilityChildren()?.first as? NSAccessibilityElement)

    XCTAssertEqual(element.accessibilityFrame(), stripeOnScreen())

    show([command(1, exit: 3, rows: 5..<7)], in: applet, session)

    XCTAssertEqual(element.accessibilityFrame(), stripeOnScreen(), "after the stripe moved")
    XCTAssertEqual(element.accessibilityLabel(), "Command, exit code 3, ran under 0.1 seconds")

    window.setFrameOrigin(NSPoint(x: window.frame.minX + 40, y: window.frame.minY + 30))

    XCTAssertEqual(element.accessibilityFrame(), stripeOnScreen(), "after the window moved")

    // A taller pane leaves each stripe at its distance from the top.
    window.setContentSize(NSSize(width: 400, height: 360))
    applet.view.layoutSubtreeIfNeeded()

    XCTAssertEqual(element.accessibilityFrame(), stripeOnScreen(), "after the pane grew")
  }

  /// Catches a click, a drag, or a scroll over the gutter that stops there.
  func testTheGutterSendsMouseEventsToTheTerminal() throws {
    let (applet, session, window) = makeApplet()

    for type in [
      NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown,
      .rightMouseUp,
    ] {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: NSPoint(x: 3, y: 100), modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: 0))

      switch type {
      case .leftMouseDown: applet.commandGutter.mouseDown(with: event)
      case .leftMouseDragged: applet.commandGutter.mouseDragged(with: event)
      case .leftMouseUp: applet.commandGutter.mouseUp(with: event)
      case .rightMouseDown: applet.commandGutter.rightMouseDown(with: event)
      default: applet.commandGutter.rightMouseUp(with: event)
      }
    }

    let beside = applet.view.convert(NSPoint(x: 3, y: 100), to: applet.view.superview)

    XCTAssertTrue(applet.view.hitTest(beside) === applet.commandGutter)

    XCTAssertEqual(
      session.forwarded,
      [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseUp])

    let wheel = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
    let scroll = try XCTUnwrap(NSEvent(cgEvent: wheel))

    applet.commandGutter.scrollWheel(with: scroll)

    XCTAssertEqual(session.forwarded.last, .scrollWheel)
  }

  /// Catches a click on a command's details that never reaches the terminal under them.
  func testTheDetailsTakeNoClick() {
    let (applet, session, _) = makeApplet()

    show([command(1, exit: 1)], in: applet, session)

    let label = applet.commandDetails.labels[0]
    let point = label.convert(
      NSPoint(x: label.bounds.midX, y: label.bounds.midY), to: applet.view.superview)

    XCTAssertTrue(applet.view.hitTest(point) === session.view)
  }

  /// Catches a stripe that VoiceOver and the pointer cannot read: its command, its exit code, and
  /// its duration.
  func testEachStripeSaysItsCommandItsCodeAndItsDuration() throws {
    let (applet, session, _) = makeApplet()

    session.commandLines = [
      TerminalCommandNumber(rawValue: 1): "make\ttest", TerminalCommandNumber(rawValue: 2): "true",
    ]
    show(
      [
        command(1, exit: 2, seconds: 48, rows: 0..<2), command(2, exit: nil, rows: 2..<3),
        command(3, .running, seconds: 90, rows: 3..<4),
      ], in: applet, session)

    let elements = try XCTUnwrap(
      applet.commandGutter.accessibilityChildren() as? [NSAccessibilityElement])

    XCTAssertEqual(
      elements.prefix(2).map { $0.accessibilityLabel() },
      [
        "make test, exit code 2, ran 48 seconds",
        "true, no exit code, ran under 0.1 seconds",
      ])
    XCTAssertTrue(
      elements[2].accessibilityLabel()?.hasPrefix("Command, running for 1 minute 30") == true,
      elements[2].accessibilityLabel() ?? "no label")

    let tooltip = applet.commandGutter.view(
      applet.commandGutter, stringForToolTip: 0, point: NSPoint(x: 6, y: 10), userData: nil)

    XCTAssertEqual(tooltip, "make test, exit code 2, ran 48 seconds")

    let again = try XCTUnwrap(
      applet.commandGutter.accessibilityChildren() as? [NSAccessibilityElement])

    XCTAssertTrue(again[0] === elements[0], "a command's element changed under VoiceOver")
  }

  // MARK: Jumps

  private func jumpCommand(_ name: String = "jump-to-previous-prompt") throws -> AppletCommand {
    try XCTUnwrap(TerminalApplet.commandSet.commands.first { $0.name == name })
  }

  private func number(_ value: UInt32) -> TerminalCommandNumber {
    TerminalCommandNumber(rawValue: value)
  }

  /// Catches the jumps staying live in a tab with no marks, or refused with no word why, and a
  /// full screen program whose key is held back.
  func testTheJumpsSayWhyTheyAreUnavailable() throws {
    let (applet, session, _) = makeApplet()
    let commands = [try jumpCommand(), try jumpCommand("jump-to-next-prompt")]

    XCTAssertEqual(commands.map(\.title), ["Jump to Previous Prompt", "Jump to Next Prompt"])
    XCTAssertEqual(commands.map(\.key), [KeyChord("\u{F700}"), KeyChord("\u{F701}")])

    for (marks, alternate, expected) in [
      (false, false, AppletCommandUnavailable.Key.consumed),
      (false, true, .passedOn),
      (true, true, .passedOn),
    ] {
      session.commandsAnswer = TerminalCommands(
        visible: [], lastFinished: nil, hasMarks: marks, isAlternateScreen: alternate)

      for command in commands {
        let why = try XCTUnwrap(command.unavailable(applet), command.name)

        XCTAssertEqual(why.key, expected, "marks \(marks), alternate screen \(alternate)")
        XCTAssertEqual(
          why.reason,
          alternate
            ? "A full-screen program is using this tab."
            : "This shell has sent no prompt marks. zsh, fish, and a bash newer than macOS's own "
              + "send them.")
      }
    }

    session.commandsAnswer = TerminalCommands(
      visible: [], lastFinished: nil, hasMarks: true, isAlternateScreen: false)
    XCTAssertNil(commands[0].unavailable(applet))
    XCTAssertTrue(commands[0].isAvailable(applet))
  }

  /// Catches a tab that runs a program being told about a shell it does not have.
  func testAProgramTabsReasonNamesNoShell() throws {
    let engine = FakeEngine()
    let applet = try TerminalApplet(engine: engine, program: "vim", directories: .testing())
    retained.append(applet)
    applet.start(origin: .user)

    let session = try XCTUnwrap(engine.sessions.first)
    session.commandsAnswer = TerminalCommands(
      visible: [], lastFinished: nil, hasMarks: false, isAlternateScreen: false)

    let why = try XCTUnwrap(try jumpCommand().unavailable(applet))

    XCTAssertEqual(why.key, .consumed)
    XCTAssertEqual(
      why.reason, "This tab runs a program, not a shell, and it has marked no prompts.")
  }

  /// Catches an older target that a keyed copy would act on after newer commands ran below it,
  /// though its prompt is still in view.
  func testTheTargetGoesWhenACommandStarts() throws {
    let (applet, session, _) = makeApplet()
    let marked = [command(1, rows: 2..<5)]

    session.commandsAnswer = commands(marked, started: 4)
    session.jumpAnswer = number(1)
    try jumpCommand().run(applet)

    session.onEvent?(.commandsChanged)
    applet.commandRefresh.flushNow()
    XCTAssertEqual(applet.jumpTarget, number(1), "the target went with no command started")

    session.commandsAnswer = commands(marked, started: 5)
    session.onEvent?(.commandsChanged)
    applet.commandRefresh.flushNow()

    XCTAssertNil(applet.jumpTarget)
    XCTAssertNil(applet.commandGutter.target)

    // A command the refresh has not answered yet ends it too, before the next jump starts.
    try jumpCommand().run(applet)
    XCTAssertEqual(applet.jumpTarget, number(1))

    session.commandsAnswer = commands(marked, started: 6)
    session.jumpAnswer = nil
    try jumpCommand().run(applet)

    XCTAssertNil(session.jumps.last?.from)
    XCTAssertNil(applet.jumpTarget)
  }

  /// Catches an answer kept from the last report. The screen can change between it and the key.
  func testAJumpAsksTheSessionWhetherTheAlternateScreenIsUp() throws {
    let (applet, session, _) = makeApplet()
    let previous = try jumpCommand()

    show([command(1)], in: applet, session)
    XCTAssertNil(previous.unavailable(applet))

    session.commandsAnswer = commands([], alternate: true)
    let asked = session.commandQueries

    XCTAssertEqual(previous.unavailable(applet)?.key, .passedOn)
    XCTAssertEqual(session.commandQueries, asked + 1)
  }

  /// Catches a jump that leaves no mark, one whose mark sits on the wrong row or needs a stripe to
  /// show, and a next jump that forgets where the last one went.
  func testAJumpMarksItsTargetAndTheNextStartsThere() throws {
    let (applet, session, window) = makeApplet()
    let gutter = applet.commandGutter
    let responder = window.firstResponder

    session.commandsAnswer = commands([
      command(1, rows: 2..<5), command(2, .prompt, rows: 5..<6),
    ])
    session.onEvent?(.commandsChanged)
    applet.commandRefresh.flushNow()
    XCTAssertNil(gutter.target)

    session.jumpAnswer = number(1)
    try jumpCommand().run(applet)

    XCTAssertEqual(session.jumps.map(\.direction), [.previous])
    XCTAssertNil(session.jumps[0].from)
    XCTAssertEqual(gutter.target?.number, number(1))
    XCTAssertEqual(gutter.target?.frame, CGRect(x: 0, y: 2 + 2 * 16, width: 8, height: 16))

    // Nothing moved, so the session reported no change. The next jump still starts at the target.
    session.jumpAnswer = number(2)
    try jumpCommand("jump-to-next-prompt").run(applet)

    XCTAssertEqual(session.jumps.last?.direction, .next)
    XCTAssertEqual(session.jumps.last?.from, number(1))

    // A prompt that has run nothing has no stripe, and is marked all the same.
    XCTAssertEqual(gutter.stripes.map(\.number), [number(1)])
    XCTAssertEqual(gutter.target?.number, number(2))
    XCTAssertEqual(gutter.target?.frame.minY, 2 + 5 * 16)

    let elements = try XCTUnwrap(gutter.accessibilityChildren() as? [NSAccessibilityElement])
    let marked = try XCTUnwrap(elements.last)

    XCTAssertEqual(marked.accessibilityIdentifier(), TerminalCommandGutter.targetIdentifier)
    XCTAssertEqual(marked.accessibilityLabel(), "Jump target, Empty prompt")
    XCTAssertEqual(
      marked.accessibilityFrame(),
      window.convertToScreen(gutter.convert(try XCTUnwrap(gutter.target).frame, to: nil)))

    // With nothing further that way, the target stays.
    session.jumpAnswer = nil
    try jumpCommand("jump-to-next-prompt").run(applet)
    XCTAssertEqual(gutter.target?.number, number(2))

    XCTAssertEqual(session.sent, [], "a jump typed into the shell")
    XCTAssertTrue(window.firstResponder === responder, "a jump moved the keyboard")
  }

  /// Catches a target that outlives its place on screen, which a copy would then act on unseen.
  func testTheTargetGoesWhenTheViewMovesOffIt() throws {
    let (applet, session, _) = makeApplet()
    let marked = [command(1, rows: 2..<5)]

    func jumpToFirst() throws {
      session.commandsAnswer = commands(marked)
      session.jumpAnswer = number(1)
      try jumpCommand().run(applet)
      XCTAssertEqual(applet.commandGutter.target?.number, number(1))
      session.jumpAnswer = nil
    }

    for (name, left) in [
      ("its prompt scrolled out", commands([command(1, rows: 0..<3, startsInView: false)])),
      ("it scrolled out", commands([command(2)])),
      ("a full screen program", commands([], alternate: true)),
    ] {
      try jumpToFirst()

      session.commandsAnswer = left
      session.onEvent?(.commandsChanged)
      applet.commandRefresh.flushNow()

      XCTAssertNil(applet.commandGutter.target, name)
      XCTAssertNil(applet.jumpTarget, name)

      session.commandsAnswer = commands(marked)
      session.onEvent?(.commandsChanged)
      applet.commandRefresh.flushNow()

      XCTAssertNil(applet.jumpTarget, "\(name): the target came back")
    }

    // A scroll the refresh has not answered yet must not leave the jump starting out of sight.
    try jumpToFirst()
    session.commandsAnswer = commands([command(2)])
    try jumpCommand().run(applet)

    XCTAssertNil(session.jumps.last?.from)
  }

  /// Catches one target shared by the tabs, and a tab that shows another's.
  func testEachTabKeepsItsOwnTarget() throws {
    let (applet, session, _) = makeApplet()

    session.commandsAnswer = commands([command(1)])
    session.jumpAnswer = number(1)
    try jumpCommand().run(applet)

    applet.openResolvedTab()
    XCTAssertNil(applet.jumpTarget)
    XCTAssertNil(applet.commandGutter.target)

    applet.selectTab(at: 0)
    XCTAssertEqual(applet.jumpTarget, number(1))
    XCTAssertEqual(applet.commandGutter.target?.number, number(1))
  }

  // MARK: Copies

  private func copyCommand(_ name: String = "copy-command-output") throws -> AppletCommand {
    try XCTUnwrap(TerminalApplet.commandSet.commands.first { $0.name == name })
  }

  private func copyCommands() throws -> [AppletCommand] {
    [try copyCommand("copy-command-line"), try copyCommand()]
  }

  private func answer(
    _ visible: [TerminalCommand] = [], last: UInt32?, started: UInt64 = 0
  ) -> TerminalCommands {
    TerminalCommands(
      visible: visible,
      lastFinished: last.map {
        TerminalCommandResult(number: number($0), exitCode: 0, duration: .zero)
      }, hasMarks: true, isAlternateScreen: false, startedCount: started)
  }

  /// Catches a copy that acts on a command other than the jump's target while it stands, or other
  /// than the last finished one without it, and one that asks the session more than once.
  func testACopyActsOnTheTargetAndOtherwiseOnTheLastFinishedCommand() throws {
    let (applet, session, _) = makeApplet()
    let marked = [command(1, rows: 2..<5)]

    session.commandsAnswer = answer(marked, last: 3, started: 3)

    for (command, part) in [
      (try copyCommand("copy-command-line"), TerminalCommandPart.line),
      (try copyCommand(), .output),
    ] {
      let asked = session.commandQueries

      command.run(applet)

      XCTAssertEqual(session.commandQueries, asked + 1)
      XCTAssertEqual(session.copies.last?.number, number(3))
      XCTAssertEqual(session.copies.last?.part, part)
    }

    session.jumpAnswer = number(1)
    try jumpCommand().run(applet)
    try copyCommand().run(applet)
    XCTAssertEqual(session.copies.last?.number, number(1))

    // The view left the target since the last frame, and the copy must not act on it unseen.
    session.commandsAnswer = answer([command(2)], last: 3, started: 3)
    try copyCommand().run(applet)
    XCTAssertEqual(session.copies.last?.number, number(3))

    // A command that started since the jump ends the target, though its prompt is still in view.
    session.commandsAnswer = answer(marked, last: 3, started: 3)
    try jumpCommand().run(applet)
    session.commandsAnswer = answer(marked, last: 4, started: 4)
    try copyCommand().run(applet)
    XCTAssertEqual(session.copies.last?.number, number(4))
  }

  /// Catches copies that stay live, or go without a word, where there is nothing to copy, and keys
  /// held back from a full screen program.
  func testTheCopiesSayWhyTheyAreUnavailable() throws {
    let (applet, session, _) = makeApplet()
    let commands = try copyCommands()

    XCTAssertEqual(commands.map(\.title), ["Copy Command Line", "Copy Command Output"])
    XCTAssertEqual(commands.map(\.key), [nil, nil])

    for (marks, alternate, reason, key) in [
      (
        false, false,
        "This shell has sent no prompt marks. zsh, fish, and a bash newer than macOS's own send "
          + "them.", AppletCommandUnavailable.Key.consumed
      ),
      (true, true, "A full-screen program is using this tab.", .passedOn),
      (true, false, "No command has finished in this tab.", .consumed),
    ] {
      session.commandsAnswer = TerminalCommands(
        visible: [], lastFinished: nil, hasMarks: marks, isAlternateScreen: alternate)

      for command in commands {
        let why = try XCTUnwrap(command.unavailable(applet), command.name)

        XCTAssertEqual(why.reason, reason)
        XCTAssertEqual(why.key, key)
      }
    }

    session.commandsAnswer = answer(last: 1)
    XCTAssertNil(commands[0].unavailable(applet))
    XCTAssertTrue(commands[0].isAvailable(applet))

    // A jump's target can be copied before anything has finished.
    session.commandsAnswer = answer([command(1, .running)], last: nil)
    session.jumpAnswer = number(1)
    try jumpCommand().run(applet)
    XCTAssertNil(commands[1].unavailable(applet))
  }

  /// Catches a copy that ends with nothing said, one that says the wrong thing, and a successful one
  /// that is remarked on.
  func testEachWayACopyGoesSaysWhatItNeedsTo() async throws {
    let (applet, session, _) = makeApplet()
    let host = try XCTUnwrap(hosts.last)
    session.commandsAnswer = answer(last: 1)

    let outcomes: [(TerminalCommandCopyOutcome, TerminalCommandPart, StatusLevel?, String?)] = [
      (.copied(trimmed: false), .output, nil, nil),
      (
        .copied(trimmed: true), .output, .info,
        "Copied what is left of the output. Its start is no longer in the scrollback."
      ),
      (.superseded, .output, nil, nil),
      (.closed, .output, nil, nil),
      (
        .clipboardChanged, .line, .warning,
        "Nothing was copied. The clipboard changed while the command line was being read."
      ),
      (
        .gone, .output, .warning, "Nothing was copied. That command is no longer in the scrollback."
      ),
      (.nothingToCopy, .output, .warning, "Nothing was copied. The command printed nothing."),
      (
        .lineUnknown, .line, .warning,
        "Nothing was copied. This prompt ran nothing, or its shell did not report the command line."
      ),
      (.failed, .output, .warning, "Nothing was copied. The output could not be copied."),
    ]

    for (outcome, part, level, text) in outcomes {
      session.copyAnswer = outcome
      host.forgetSent()

      applet.copyCommand(part)
      await applet.pendingCopy?.value

      XCTAssertEqual(host.sent.map(\.level), level.map { [$0] } ?? [], "\(outcome)")
      XCTAssertEqual(host.sent.map(\.text), text.map { [$0] } ?? [], "\(outcome)")
    }
  }

  // MARK: Context menu

  private func rightClick(at y: CGFloat, x: CGFloat, in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
        pressure: 1))
  }

  /// A window point on the terminal's row `row`, counted from the top of the view.
  private func windowY(ofRow row: Int, in applet: TerminalApplet, _ session: FakeSession) -> CGFloat
  {
    let top = geometry.top(ofRow: row) + geometry.cellSize.height / 2
    let y = session.view.isFlipped ? top : session.view.bounds.height - top

    return session.view.convert(NSPoint(x: 20, y: y), to: nil).y
  }

  /// Catches a menu with more or fewer than the two copies, one that acts on a command other than
  /// the one clicked, one for a row no command holds or a prompt that ran nothing, and a menu that
  /// follows the view as output scrolls on under it.
  func testARightClickOnACommandOffersItsTwoCopies() throws {
    let (applet, session, window) = makeApplet()
    var menus: [NSMenu] = []
    applet.presentContextMenu = { menu, _, _ in menus.append(menu) }

    session.commandsAnswer = answer(
      [command(1, rows: 1..<3), command(2, .prompt, rows: 3..<4)], last: 1)

    let handler = try XCTUnwrap(session.onContextMenu)

    for (row, shown) in [(0, false), (1, true), (2, true), (3, false), (4, false)] {
      menus = []

      let event = try rightClick(at: windowY(ofRow: row, in: applet, session), x: 40, in: window)

      XCTAssertEqual(handler(event), shown, "row \(row)")
      XCTAssertEqual(menus.count, shown ? 1 : 0, "row \(row)")
    }

    let event = try rightClick(at: windowY(ofRow: 2, in: applet, session), x: 40, in: window)
    menus = []
    XCTAssertTrue(handler(event))
    let menu = try XCTUnwrap(menus.first)

    XCTAssertEqual(menu.items.map(\.title), ["Copy Command Line", "Copy Command Output"])
    XCTAssertTrue(menu.items.allSatisfy(\.isEnabled))

    // The view moved while the menu was up. The items still act on the command it opened on.
    session.commandsAnswer = answer([command(5, rows: 1..<3)], last: 5)

    for index in 0..<2 {
      menu.performActionForItem(at: index)
    }

    XCTAssertEqual(session.copies.map(\.number), [number(1), number(1)])
    XCTAssertEqual(session.copies.map(\.part), [.line, .output])
  }

  /// Catches a right-click on a stripe that reaches the terminal as well as opening the menu, and one
  /// beside no command that opens a menu or goes nowhere.
  func testARightClickOnTheGutterOpensTheMenuBesideACommand() throws {
    let (applet, session, window) = makeApplet()
    let gutter = applet.commandGutter
    var menus = 0
    applet.presentContextMenu = { _, _, _ in menus += 1 }
    session.commandsAnswer = answer([command(1, rows: 1..<3)], last: 1)

    func release(at y: CGFloat) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: .rightMouseUp, location: NSPoint(x: 3, y: y), modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: 0))
    }

    let on = windowY(ofRow: 1, in: applet, session)
    gutter.rightMouseDown(with: try rightClick(at: on, x: 3, in: window))
    gutter.rightMouseUp(with: try release(at: on))

    XCTAssertEqual(menus, 1)
    XCTAssertEqual(session.forwarded, [])

    let off = windowY(ofRow: 6, in: applet, session)
    gutter.rightMouseDown(with: try rightClick(at: off, x: 3, in: window))
    gutter.rightMouseUp(with: try release(at: off))

    XCTAssertEqual(menus, 1)
    XCTAssertEqual(session.forwarded, [.rightMouseDown, .rightMouseUp])
  }

  // MARK: Screenshots

  /// A frame of one color, as the session would hand back.
  private func blue(_ size: CGSize) -> TerminalFrame {
    let context = CGContext(
      data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

    context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
    context.fill(
      CGRect(origin: .zero, size: CGSize(width: size.width * 2, height: size.height * 2)))

    return TerminalFrame(image: context.makeImage()!)
  }

  /// Catches a pane screenshot that leaves out the stripes or the details, or one taken before a
  /// change still waiting for its frame is in them.
  func testAPaneCaptureShowsTheGutterAndTheDetails() throws {
    let (applet, session, _) = makeApplet()

    // A frame that never ends while the test runs, so only the capture can flush the change.
    applet.commandRefresh.interval = { .seconds(3600) }
    session.frameResult = .success(blue(session.view.bounds.size))
    show([], in: applet, session)

    session.commandsAnswer = commands([command(1, exit: 1, rows: 0..<2)])
    session.onEvent?(.commandsChanged)

    var result: CaptureResult?
    applet.capture(CaptureRequest(target: .pane, scale: 2)) { result = $0 }

    let pixels = CapturePixels(try XCTUnwrap(result).get().image)
    let red = ThemePalette.latte[.red]
    let stripe = [red.red, red.green, red.blue]

    XCTAssertTrue(pixels.isNear(6, 20, stripe, tolerance: 40), "the stripe")
    XCTAssertTrue(pixels.isNear(300, 500, [0, 0, 255], tolerance: 3), "the frame")

    let detail = try XCTUnwrap(applet.commandDetails.details.first).frame.offsetBy(dx: 8, dy: 0)
    var drawn = false

    for x in Int(detail.minX * 2)..<Int(detail.maxX * 2) {
      for y in Int(detail.minY * 2)..<Int(detail.maxY * 2)
      where !pixels.isNear(x, y, [0, 0, 255], tolerance: 40) {
        drawn = true
      }
    }

    XCTAssertTrue(drawn, "no detail over the frame")
  }

  /// Catches an arrowhead drawn under the stripe, or left out of a screenshot.
  func testAPaneCaptureShowsTheJumpTargetOverItsStripe() throws {
    let (applet, session, _) = makeApplet()

    session.frameResult = .success(blue(session.view.bounds.size))
    session.commandsAnswer = commands([command(1, exit: 1, rows: 0..<2)])
    session.jumpAnswer = number(1)
    try jumpCommand().run(applet)

    var result: CaptureResult?
    applet.capture(CaptureRequest(target: .pane, scale: 2)) { result = $0 }

    let pixels = CapturePixels(try XCTUnwrap(result).get().image)
    let latte = ThemePalette.latte
    let accent = [latte[.blue].red, latte[.blue].green, latte[.blue].blue]
    let red = [latte[.red].red, latte[.red].green, latte[.red].blue]

    XCTAssertTrue(pixels.isNear(5, 20, accent, tolerance: 40), "the arrowhead over the stripe")
    XCTAssertTrue(pixels.isNear(6, 56, red, tolerance: 40), "the stripe below it")
  }
}
