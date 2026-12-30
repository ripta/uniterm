import AppKit
import AppletTestSupport
import DirectoryTestSupport
import StatusKit
import Synchronization
import Theme
import XCTest

@testable import AppletKit
@testable import TerminalApplet
@testable import TerminalSurface

private final class Answers: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [Bool] = []

  /// Records whether the answer let the request through.
  func append(_ answer: TerminalClipboardAnswer) {
    append(answer != .deny)
  }

  func append(_ value: Bool) {
    lock.lock()
    values.append(value)
    lock.unlock()
  }

  var all: [Bool] {
    lock.lock()
    defer { lock.unlock() }
    return values
  }
}

@MainActor
final class FakeSession: TerminalSession {
  let view = NSView()
  var onEvent: (@MainActor (TerminalEvent) -> Void)?
  var title = ""
  var workingDirectory: String?
  var gridSize = TerminalGridSize(columns: 80, rows: 24)

  /// Where the fake says its grid is drawn, for the applet's stripes and details.
  var gridGeometry: TerminalGridGeometry? = TerminalGridGeometry(
    cellSize: CGSize(width: 8, height: 16), origin: CGPoint(x: 2, y: 2))

  /// What `commands` answers, and how many times it was asked.
  var commandsAnswer: TerminalCommands?
  var commandQueries = 0

  func commands() -> TerminalCommands? {
    commandQueries += 1
    return commandsAnswer
  }

  /// The command lines `readCommand` answers with.
  var commandLines: [TerminalCommandNumber: String] = [:]

  func readCommand(
    _ number: TerminalCommandNumber, part: TerminalCommandPart,
    from position: TerminalCommandReadPosition?, maxRows: Int
  ) throws(TerminalCommandReadError) -> TerminalCommandText {
    guard let line = commandLines[number] else { throw .lineUnknown }

    return TerminalCommandText(text: line, next: nil, isTrimmed: false)
  }

  /// What each jump asked for, the command it answers with, and what moving there does.
  var jumps: [(direction: TerminalCommandJump, from: TerminalCommandNumber?)] = []
  var jumpAnswer: TerminalCommandNumber?
  var onJump: (@MainActor () -> Void)?

  func jumpToCommand(_ direction: TerminalCommandJump, from: TerminalCommandNumber?)
    -> TerminalCommandNumber?
  {
    jumps.append((direction, from))
    onJump?()

    return jumpAnswer
  }

  /// Every copy asked for, and how it goes. A test sets `copyAnswer`.
  var copies: [(number: TerminalCommandNumber, part: TerminalCommandPart)] = []
  var copyAnswer: TerminalCommandCopyOutcome = .copied(trimmed: false)
  var onContextMenu: (@MainActor (NSEvent) -> Bool)?

  func copyCommand(_ number: TerminalCommandNumber, part: TerminalCommandPart)
    -> Task<TerminalCommandCopyOutcome, Never>
  {
    copies.append((number, part))

    let answer = copyAnswer
    return Task { answer }
  }

  /// The text the applet sent to the child.
  var sent: [String] = []

  var forwarded: [NSEvent.EventType] = []

  func forwardMouse(_ event: NSEvent) { forwarded.append(event.type) }

  /// Reports a command that ended, as the engine does once the command's end mark is read.
  func finishCommand(exitCode: Int?) {
    commandsAnswer = TerminalCommands(
      visible: [],
      lastFinished: TerminalCommandResult(
        number: TerminalCommandNumber(rawValue: 1), exitCode: exitCode, duration: .seconds(1)),
      hasMarks: true, isAlternateScreen: false)
    onEvent?(.commandsChanged)
  }

  var isRunningSomething = false
  var hasExited = false
  var closed = false
  var visible = true
  var launch: TerminalLaunch

  init(launch: TerminalLaunch) { self.launch = launch }

  func send(text: String) { sent.append(text) }
  var acceptsInput = true
  func perform(_ action: TerminalAction) {}
  func resize(to size: CGSize) {}
  /// How many times the applet set the session's focus or visibility, including calls that changed
  /// nothing.
  var focusAndVisibilityCalls = 0

  func setFocused(_ focused: Bool) { focusAndVisibilityCalls += 1 }

  func setVisible(_ visible: Bool) {
    self.visible = visible
    focusAndVisibilityCalls += 1
  }

  /// Every policy the session was given, the one it was made with first.
  var clipboardPolicies: [TerminalClipboardPolicy] = []
  var clipboardPolicy: TerminalClipboardPolicy { clipboardPolicies.last ?? .interactive }
  func setClipboardPolicy(_ policy: TerminalClipboardPolicy) { clipboardPolicies.append(policy) }

  /// What `scrollbackText` answers.
  var scrollback: String?
  func scrollbackText() -> String? { scrollback }

  /// The commands that come with `scrollback`.
  var savedCommands: [TerminalSavedCommand] = []

  func scrollbackWithCommands() -> TerminalScrollback? {
    scrollback.map { TerminalScrollback(text: $0, commands: savedCommands) }
  }

  /// The replay the fake engine could not show, when the engine was told to show none.
  var undeliveredReplay: TerminalScrollback?

  /// What `captureFrame` gives, and how many times it was asked. A test sets `holdsFrames` to
  /// finish the requests itself, in any order.
  var frameResult: Result<TerminalFrame, TerminalFrameFailure> = .failure(.empty)
  var frameRequests = 0
  var holdsFrames = false
  var heldFrames: [@MainActor (Result<TerminalFrame, TerminalFrameFailure>) -> Void] = []

  func captureFrame(
    completion: @escaping @MainActor (Result<TerminalFrame, TerminalFrameFailure>) -> Void
  ) {
    frameRequests += 1

    if holdsFrames {
      heldFrames.append(completion)
    } else {
      completion(frameResult)
    }
  }

  func close() { closed = true }

  /// What `reportNotificationDrops` reports, as a real session reports what it lost since the last
  /// report.
  var lostNotifications = 0

  func reportNotificationDrops() {
    guard lostNotifications > 0 else { return }

    let count = lostNotifications
    lostNotifications = 0
    onEvent?(.notificationsDropped(count: count))
  }
}

@MainActor
final class FakeEngine: TerminalEngine {
  var sessions: [FakeSession] = []
  var anySessionRunningSomething = false

  /// When set, the next sessions fail to start with this error.
  var failure: (any Error)?

  /// The area each session was started for, in order.
  var areas: [TerminalArea] = []

  /// When true, each session starts without its replay and hands it back, as the real engine does
  /// when the replay file cannot be written.
  var showsNoReplay = false

  func makeSession(
    launch: TerminalLaunch, clipboardPolicy: TerminalClipboardPolicy, area: TerminalArea
  ) throws -> any TerminalSession {
    if let failure { throw failure }

    let session = FakeSession(launch: launch)

    if showsNoReplay {
      session.undeliveredReplay = launch.replay
      session.launch.replay = nil
    }

    session.clipboardPolicies = [clipboardPolicy]
    sessions.append(session)
    areas.append(area)
    return session
  }

  func apply(palette: ThemePalette) throws {}
}

@MainActor
final class TerminalAppletTests: XCTestCase {
  /// A session holds its applet weakly, so a test that drops the applet would drop the handler.
  private var retained: [TerminalApplet] = []

  private func makeApplet() -> (TerminalApplet, FakeEngine, RecordingHost, FakeSession) {
    let engine = FakeEngine()
    let host = RecordingHost()
    let applet = TerminalApplet(
      engine: engine, directories: .testing(home: NSHomeDirectory()))
    applet.host = host
    applet.start(origin: .user)
    retained.append(applet)
    return (applet, engine, host, engine.sessions[0])
  }

  // MARK: Starting size

  /// Catches a shell that starts on a grid its pane does not have. Each way a tab starts must pass
  /// the size its view then gets: the first tab, a second tab, whose start brings the tab bar into
  /// view, and a tab reopened beside one other. A shell started 28 points too tall would be resized
  /// after it drew. The command gutter takes 8 points of the width from the start, so a shell never
  /// starts wider than its terminal.
  func testEachTabStartsAtTheSizeItsViewGets() async throws {
    let engine = FakeEngine()
    let applet = TerminalApplet(engine: engine, directories: .testing(home: NSHomeDirectory()))
    let host = RecordingHost()
    applet.host = host
    retained.append(applet)
    applet.view.frame = NSRect(x: 0, y: 0, width: 500, height: 300)

    applet.start(origin: .user)

    XCTAssertEqual(engine.areas.map(\.size), [CGSize(width: 492, height: 300)])
    XCTAssertEqual(engine.sessions[0].view.frame.size, engine.areas[0].size)

    let second = try XCTUnwrap(applet.openResolvedTab())

    XCTAssertEqual(
      engine.areas.last?.size, CGSize(width: 492, height: 300 - AppletTabBar.height))
    XCTAssertEqual(engine.sessions[1].view.frame.size, engine.areas[1].size)

    _ = await applet.closeTabs(ids: [second])
    let stamp = try XCTUnwrap(applet.closedTabStamps.last)
    _ = await applet.reopenTab(stamp: stamp, resolving: .testing(home: NSHomeDirectory()))

    XCTAssertEqual(engine.areas.count, 3)
    XCTAssertEqual(
      engine.areas.last?.size, CGSize(width: 492, height: 300 - AppletTabBar.height))
    XCTAssertEqual(engine.sessions.last?.view.frame.size, engine.areas.last?.size)
  }

  /// What every launch carries and nothing else, when the caller added no variables.
  private var identity: [String: String] {
    TerminalIdentity.environment(version: TerminalIdentity.bundleVersion)
  }

  // MARK: Identity

  /// Catches a launch path that reports libghostty's `TERM_PROGRAM=ghostty`. Every way a terminal
  /// starts must name uniterm: the first shell, a program, a new tab, a restored shell, and a
  /// restored program once the user runs it. Undo restores through the same description, so it is
  /// the restored cases.
  func testEveryLaunchKindReportsUnitermAsTheTerminalProgram() async throws {
    let (applet, engine, _, _) = makeApplet()
    applet.openResolvedTab()

    let restoredShell = try TerminalApplet(
      engine: engine, restoring: applet.describe(), directories: .testing())
    retained.append(restoredShell)
    restoredShell.start(origin: .user)
    await restoredShell.settleStarts()

    let program = try TerminalApplet(engine: engine, program: "vim", directories: .testing())
    retained.append(program)
    program.start(origin: .user)

    let host = RecordingHost()
    let restoredProgram = try restoreProgram(
      try programDescription(), engine: engine, host: host)
    let prompt = try XCTUnwrap(
      restoredProgram.view.subviews.compactMap { $0 as? TerminalRunPrompt }.first)
    prompt.run()
    await restoredProgram.settleStarts()

    XCTAssertEqual(engine.sessions.count, 6)

    for session in engine.sessions {
      XCTAssertEqual(session.launch.environment["TERM_PROGRAM"], "uniterm")
      XCTAssertEqual(
        session.launch.environment["TERM_PROGRAM_VERSION"], TerminalIdentity.bundleVersion)
    }

    withExtendedLifetime(host) {}
  }

  // MARK: Directories

  /// Catches a property that checks the file system. The main thread would wait on a mount that
  /// stopped answering. Any absolute path the shell reported is returned as held, even one that is
  /// gone, and a path that is not absolute, such as one from an ssh login, is not.
  func testCurrentDirectoryFollowsTheShellAndChecksNothing() {
    let engine = FakeEngine()
    let applet = TerminalApplet(
      engine: engine, start: .resolved(.testing("/tmp")), directories: .testing(home: "/home-x"))
    retained.append(applet)
    applet.start(origin: .user)

    XCTAssertEqual(applet.currentDirectory, "/tmp")

    let session = engine.sessions[0]
    session.onEvent?(.workingDirectoryChanged("/private/var"))
    XCTAssertEqual(applet.currentDirectory, "/private/var")

    for path in ["/no/such/uniterm-directory", "/etc/hosts"] {
      session.onEvent?(.workingDirectoryChanged(path))
      XCTAssertEqual(applet.currentDirectory, path)
    }

    for path in ["me@host:/srv", "relative/dir"] {
      session.onEvent?(.workingDirectoryChanged(path))
      XCTAssertNil(applet.currentDirectory, path)
    }
  }

  /// Catches a new tab that hands the engine the reported directory unchecked. The property does not
  /// filter, so the tab is checked off the main thread. A reported directory that is gone falls
  /// back to the directory the tab started in, then to home.
  func testANewTabNeverStartsInAReportedDirectoryThatIsGone() async {
    let engine = FakeEngine()
    let existing = Mutex<Set<String>>(["/start", "/live"])

    let applet = TerminalApplet(
      engine: engine, start: .resolved(.testing("/start")),
      directories: .testing(
        home: "/home-x", exists: { path in existing.withLock { $0.contains(path) } }))
    retained.append(applet)
    applet.start(origin: .user)

    engine.sessions[0].onEvent?(.workingDirectoryChanged("/gone"))
    applet.openTab()
    await applet.settleStarts()
    XCTAssertEqual(engine.sessions[1].launch.workingDirectory.path, "/start")

    engine.sessions[1].onEvent?(.workingDirectoryChanged("/live"))
    applet.openTab()
    await applet.settleStarts()
    XCTAssertEqual(engine.sessions[2].launch.workingDirectory.path, "/live")

    existing.withLock {
      $0.remove("/live")
      $0.remove("/start")
    }

    engine.sessions[2].onEvent?(.workingDirectoryChanged("/gone"))
    applet.openTab()
    await applet.settleStarts()
    XCTAssertEqual(engine.sessions[3].launch.workingDirectory.path, "/home-x")
  }

  /// Catches a terminal that leaves its start to the engine. A held directory that is usable is
  /// passed on, and anything else starts in the home directory, for a shell and for a program.
  func testATerminalAlwaysLaunchesWithAnExplicitDirectory() async throws {
    let engine = FakeEngine()

    let cases: [(given: String?, expected: String)] = [
      (nil, "/home-x"), ("/tmp", "/tmp"), ("/no/such/uniterm-directory", "/home-x"),
      ("me@host:/srv", "/home-x"),
    ]

    let directories = DirectoryResolver.testing(home: "/home-x", exists: { $0 == "/tmp" })

    for (given, expected) in cases {
      let start = given.map { StartDirectory.held($0) }
      let shell = TerminalApplet(engine: engine, start: start, directories: directories)
      let program = try TerminalApplet(
        engine: engine, program: "htop", start: start, directories: directories)

      for applet in [shell, program] {
        retained.append(applet)
        applet.start(origin: .user)
        await applet.settleStarts()
      }

      XCTAssertEqual(
        engine.sessions.suffix(2).map { $0.launch.workingDirectory.path }, [expected, expected],
        "\(given ?? "nil")")
    }
  }

  /// Catches a new tab that carries a path from another machine into the engine. It falls back to
  /// the directory the tab started in instead, and to home when that is gone too.
  func testANewTabFromARemotePathStartsInTheTabsStartDirectory() async {
    let engine = FakeEngine()
    let applet = TerminalApplet(
      engine: engine, start: .resolved(.testing("/tmp")),
      directories: .testing(home: "/home-x", exists: { $0 == "/tmp" }))
    retained.append(applet)
    applet.start(origin: .user)

    engine.sessions[0].onEvent?(.workingDirectoryChanged("me@host:/srv"))
    applet.openTab()
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions[1].launch.workingDirectory.path, "/tmp")
  }

  /// Waits for the applet's confirmation task, which hops through the main actor.
  private func settle(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() {
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  /// Catches an applet that starts a shell by reaching past the protocol, or that never hosts the
  /// session's view.
  func testStartMakesOneSessionAndHostsItsView() {
    let (applet, engine, _, session) = makeApplet()

    XCTAssertEqual(engine.sessions.count, 1)
    XCTAssertTrue(session.view.isDescendant(of: applet.view))
  }

  /// Catches a pane that stays open after its shell ends.
  func testExitAsksTheHostToClosePane() {
    let (_, _, host, session) = makeApplet()

    session.onEvent?(.exited)

    XCTAssertTrue(host.exited)
  }

  /// Catches a notification that posts without a source level, or one whose control characters
  /// forge a second line in the status bar.
  func testNotificationPostsSanitizedInfo() {
    let (_, _, host, session) = makeApplet()

    session.onEvent?(.notification(title: "Build\nOK", body: "all\u{1B}[31m done"))

    XCTAssertEqual(host.posts.count, 1)
    XCTAssertEqual(host.posts[0].0, .info)
    XCTAssertFalse(host.posts[0].1.contains("\n"))
    XCTAssertFalse(host.posts[0].1.contains("\u{1B}"))
    XCTAssertEqual(host.posts[0].1, "Build OK: all [31m done")
  }

  /// Catches a drop count that takes a turn on the bar, or a count that is lost. The count is a
  /// history row under the pane's source, with the tab's cleaned title.
  func testADropCountIsAHistoryRowOnly() {
    let (_, _, host, session) = makeApplet()

    session.onEvent?(.notificationsDropped(count: 12))
    session.onEvent?(.notificationsDropped(count: 0))

    XCTAssertEqual(host.posts.count, 0, "a drop count took a turn on the bar")
    XCTAssertEqual(host.records.count, 1)
    XCTAssertEqual(host.records[0].level, .info)
    XCTAssertTrue(host.records[0].text.hasPrefix("12 notifications from "), host.records[0].text)
  }

  /// Catches a quit that loses the drop count of a terminal that floods until the app quits. A
  /// quit closes no terminal view, so the applet must pull each live tab's count itself. Each tab
  /// leaves one row, and a second settle leaves none.
  func testAQuitRecordsEveryLiveTabsDropCountOnce() {
    let (applet, engine, host, first) = makeApplet()
    applet.openResolvedTab()

    let second = engine.sessions[1]
    first.lostNotifications = 7
    second.lostNotifications = 3

    applet.settleForQuit()
    applet.settleForQuit()

    XCTAssertEqual(host.posts.count, 0)
    XCTAssertEqual(host.records.count, 2)
    XCTAssertTrue(host.records[0].text.hasPrefix("7 notifications from "), host.records[0].text)
    XCTAssertTrue(host.records[1].text.hasPrefix("3 notifications from "), host.records[1].text)
  }

  func testTheDropTextCleansTheTabTitleAndAgreesInNumber() {
    XCTAssertEqual(
      TerminalApplet.droppedText(count: 1, tab: "a\nb"),
      "1 notification from the terminal tab \u{2018}a b\u{2019} was dropped to stay within the terminal's bound."
    )
    XCTAssertTrue(
      TerminalApplet.droppedText(count: 2, tab: "").hasPrefix(
        "2 notifications from a terminal tab were"))
  }

  private struct Refused: LocalizedError {
    var errorDescription: String? { "the shell is missing" }
  }

  /// Catches a start failure rated as lost work. A shell that cannot start loses nothing the user
  /// made. It leaves the requested content unshown, which is a warning, for the first shell and
  /// for a tab opened later.
  func testASessionThatCannotStartIsAWarning() async {
    let engine = FakeEngine()
    engine.failure = Refused()
    let host = RecordingHost()
    let applet = TerminalApplet(engine: engine, directories: .testing())
    applet.host = host
    retained.append(applet)

    applet.start(origin: .user)

    XCTAssertEqual(host.posts.map(\.0), [.warning])
    XCTAssertTrue(host.posts[0].1.hasPrefix("The terminal could not start"))
    XCTAssertTrue(host.exited)

    let (live, liveEngine, liveHost, _) = makeApplet()
    liveEngine.failure = Refused()
    live.openResolvedTab()

    XCTAssertEqual(liveHost.posts.map(\.0), [.warning])
    XCTAssertTrue(liveHost.posts[0].1.hasPrefix("The tab could not open"))

    let programEngine = FakeEngine()
    let programHost = RecordingHost()
    let restored = try? restoreProgram(
      try programDescription(), engine: programEngine, host: programHost)
    programEngine.failure = Refused()

    let prompt = restored?.view.subviews.compactMap { $0 as? TerminalRunPrompt }.first
    prompt?.run()
    await restored?.settleStarts()

    XCTAssertEqual(programHost.posts.map(\.0), [.warning])
    XCTAssertTrue(programHost.posts.first?.1.hasPrefix("The terminal could not start") == true)
  }

  /// Catches many restored terminals that fail to start and bury the bar. A start failure on a
  /// launch restore is a warning that raises attention and takes no turn. The same failure on a
  /// user start takes a turn.
  func testAStartFailureOnALaunchRestoreRaisesAttentionWithoutATurn() {
    func failing(_ origin: StartOrigin) -> RecordingHost {
      let engine = FakeEngine()
      engine.failure = Refused()
      let host = RecordingHost()
      let applet = TerminalApplet(engine: engine, directories: .testing())
      applet.host = host
      retained.append(applet)
      applet.start(origin: origin)
      return host
    }

    let restored = failing(.restore)

    XCTAssertTrue(restored.posts.isEmpty, "\(restored.posts)")
    XCTAssertEqual(restored.attentions.map(\.0), [.warning])
    XCTAssertTrue(restored.attentions[0].1.hasPrefix("The terminal could not start"))

    XCTAssertEqual(failing(.user).posts.map(\.0), [.warning])
  }

  func testLongNotificationIsCapped() {
    let (_, _, host, session) = makeApplet()

    session.onEvent?(.notification(title: "", body: String(repeating: "x", count: 5000)))

    XCTAssertEqual(host.posts[0].1.count, 200)
  }

  /// Catches an OSC 52 read that is answered before the user chose. The request is open while the
  /// host's answer is pending, and a declined request stays declined.
  func testClipboardReadWaitsForTheUserAndDenies() async {
    let (_, _, host, session) = makeApplet()
    host.answer = false

    let answers = Answers()
    let request = TerminalClipboardRequest(kind: .read, text: "secret") { answers.append($0) }
    session.onEvent?(.clipboardRequest(request))

    XCTAssertEqual(answers.all, [], "answered before the host was asked")

    await settle { answers.all.count == 1 }

    XCTAssertEqual(host.confirmations.count, 1)
    XCTAssertEqual(answers.all, [false])
    XCTAssertTrue(host.confirmations[0].detail.contains("secret"))
  }

  func testClipboardReadIsAllowedOnlyWhenTheUserAgrees() async {
    let (_, _, host, session) = makeApplet()
    host.answer = true

    let answers = Answers()
    let request = TerminalClipboardRequest(kind: .read, text: "x") { answers.append($0) }
    session.onEvent?(.clipboardRequest(request))

    await settle { answers.all.count == 1 }

    XCTAssertEqual(answers.all, [true])
  }

  /// A second answer to one request does nothing.
  func testRequestResolvesOnce() {
    let answers = Answers()
    let request = TerminalClipboardRequest(kind: .read, text: "x") { answers.append($0) }

    request.resolve(allow: true)
    request.resolve(allow: false)

    XCTAssertEqual(answers.all, [true])
  }

  func testRunningStateComesFromTheSession() {
    let (applet, _, _, session) = makeApplet()

    XCTAssertFalse(applet.isRunningSomething)
    session.isRunningSomething = true
    XCTAssertTrue(applet.isRunningSomething)

    session.hasExited = true
    XCTAssertFalse(applet.isRunningSomething)
  }

  func testCloseHangsUpTheSession() {
    let (applet, _, _, session) = makeApplet()

    applet.close()

    XCTAssertTrue(session.closed)
    XCTAssertNil(session.view.superview)
  }

  /// The description follows the shell's last reported directory, and restoring it starts a shell
  /// in that directory. Nothing else runs.
  func testDescriptionTracksDirectoryAndRestores() async throws {
    let (applet, engine, _, session) = makeApplet()
    session.onEvent?(.workingDirectoryChanged("/var/tmp"))

    let description = applet.describe()
    let restored = try TerminalApplet(
      engine: engine, restoring: description, directories: .testing())
    retained.append(restored)
    restored.start(origin: .user)
    await restored.settleStarts()

    XCTAssertEqual(engine.sessions.count, 2)
    XCTAssertEqual(engine.sessions[1].launch.workingDirectory.path, "/var/tmp")
  }

  /// Catches segments that go stale, or a change that does not tell the host.
  func testSegmentsFollowTheDirectoryAndTheLastExitCode() {
    let (applet, _, host, session) = makeApplet()
    XCTAssertEqual(applet.segments, [AppletSegment(symbolName: "folder", text: "~")])

    session.onEvent?(.workingDirectoryChanged("/var/tmp"))
    XCTAssertEqual(applet.segments, [AppletSegment(symbolName: "folder", text: "tmp")])
    XCTAssertEqual(host.changes, 1)

    session.finishCommand(exitCode: 2)
    applet.commandRefresh.flushNow()
    XCTAssertEqual(
      applet.segments,
      [
        AppletSegment(symbolName: "folder", text: "tmp"),
        AppletSegment(symbolName: "xmark.circle", text: "2", style: .error),
      ])
    XCTAssertEqual(host.changes, 2)

    session.finishCommand(exitCode: 0)
    applet.commandRefresh.flushNow()
    XCTAssertEqual(applet.segments, [AppletSegment(symbolName: "folder", text: "tmp")])
    XCTAssertEqual(host.changes, 3)
  }

  /// Catches a directory label that shows a long path, or the home folder as its own name.
  func testDirectoryLabelShowsTheLastComponentAndTildeForHome() {
    XCTAssertEqual(TerminalApplet.directoryLabel("/Users/pat", home: "/Users/pat"), "~")
    XCTAssertEqual(TerminalApplet.directoryLabel("/Users/pat/src/app", home: "/Users/pat"), "app")
    XCTAssertEqual(TerminalApplet.directoryLabel("/", home: "/Users/pat"), "/")
    XCTAssertEqual(TerminalApplet.directoryLabel("/tmp/a\nb", home: "/Users/pat"), "a b")
  }

  private func programDescription(
    _ command: String? = "./deploy.sh --now", directory: String? = "/work"
  ) throws -> AppletDescription {
    try TerminalDescription(
      mode: .program, command: command, tabs: [.init(workingDirectory: directory)]
    ).appletDescription()
  }

  private func restoreProgram(
    _ description: AppletDescription, engine: FakeEngine, host: RecordingHost
  ) throws -> TerminalApplet {
    let restored = try TerminalApplet(
      engine: engine, restoring: description, directories: .testing())
    restored.host = host
    retained.append(restored)
    restored.start(origin: .user)
    return restored
  }

  /// Catches a restore that runs the program unasked. Starting a restored program-mode applet makes
  /// no session, shows the command with a Run button, and asks the host nothing. The applet is not
  /// running anything, so closing it never needs a dialog.
  func testProgramDescriptionRestoresIntoAPromptThatRunsNothing() throws {
    let engine = FakeEngine()
    let host = RecordingHost()

    let restored = try restoreProgram(try programDescription(), engine: engine, host: host)

    XCTAssertTrue(engine.sessions.isEmpty, "a session started without the user asking")
    XCTAssertFalse(host.exited, "an applet waiting to run asked its pane to close")
    XCTAssertFalse(restored.isRunningSomething)
    XCTAssertTrue(restored.isAwaitingRun)

    let prompt = try XCTUnwrap(
      restored.view.subviews.compactMap { $0 as? TerminalRunPrompt }.first)
    XCTAssertFalse(prompt.isHidden)
    XCTAssertEqual(prompt.command, "./deploy.sh --now")
  }

  /// Catches a Run action that does not start the one program. Pressing Run makes exactly one
  /// session. It runs the saved words in the saved directory, in program mode, and hides the prompt.
  func testRunStartsTheSavedProgramOnce() async throws {
    let engine = FakeEngine()
    let host = RecordingHost()
    let restored = try restoreProgram(try programDescription(), engine: engine, host: host)
    let prompt = try XCTUnwrap(
      restored.view.subviews.compactMap { $0 as? TerminalRunPrompt }.first)

    prompt.run()
    prompt.run()
    await restored.settleStarts()

    XCTAssertEqual(engine.sessions.count, 1)
    XCTAssertEqual(engine.sessions[0].launch.program, ["./deploy.sh", "--now"])
    XCTAssertEqual(engine.sessions[0].launch.workingDirectory.path, "/work")
    XCTAssertTrue(prompt.isHidden)
    XCTAssertFalse(restored.isAwaitingRun)
    XCTAssertFalse(restored.canOpenTab)
  }

  /// Catches a Close button that runs the program, or that leaves the pane open. Pressing Close
  /// starts no session and ends the pane the way a program that exited at once would.
  func testCloseEndsThePaneWithoutRunningTheProgram() throws {
    let engine = FakeEngine()
    let host = RecordingHost()
    let restored = try restoreProgram(try programDescription(), engine: engine, host: host)
    let prompt = try XCTUnwrap(
      restored.view.subviews.compactMap { $0 as? TerminalRunPrompt }.first)

    prompt.close()

    XCTAssertTrue(engine.sessions.isEmpty, "Close started the program")
    XCTAssertTrue(host.exited, "Close left the pane open")
  }

  /// Catches a description that forgets the command after a restore, so a second close and undo
  /// would lose it.
  func testARestoredProgramDescribesItselfWithTheSameCommand() throws {
    let host = RecordingHost()
    let restored = try restoreProgram(try programDescription(), engine: FakeEngine(), host: host)

    let again = try TerminalDescription.decode(restored.describe())

    XCTAssertEqual(again.mode, .program)
    XCTAssertEqual(again.command, "./deploy.sh --now")
  }

  /// Catches a stored command that cannot be read and still restores. An unclosed quote and a
  /// missing command are corrupt, and no session starts.
  func testAProgramDescriptionWithoutAUsableCommandIsRefused() throws {
    let engine = FakeEngine()

    for command in ["echo 'open", nil] {
      let description = try programDescription(command)

      XCTAssertThrowsError(
        try TerminalApplet(engine: engine, restoring: description, directories: .testing())
      ) { error in
        guard case .corrupt = error as? AppletRestoreError else {
          return XCTFail("expected a corrupt description, got \(error)")
        }
      }
    }

    XCTAssertTrue(engine.sessions.isEmpty)
  }

  /// Catches a restored shell that starts in a directory the description cannot vouch for. Each
  /// tab's reported directory wins when it exists. Otherwise its starting directory is next, and
  /// the home directory is last. A path that is not absolute, such as one from a remote login, is
  /// skipped even when something by that name exists.
  func testRestoredShellsFollowTheDirectoryRule() async throws {
    let engine = FakeEngine()
    let description = try TerminalDescription(
      mode: .shell, command: nil,
      tabs: [
        .init(workingDirectory: "/reported", startDirectory: "/start"),
        .init(workingDirectory: "/gone", startDirectory: "/start"),
        .init(workingDirectory: "/gone", startDirectory: "/also-gone"),
        .init(workingDirectory: "me@host:/srv", startDirectory: nil),
      ]
    ).appletDescription()

    let existing: Set<String> = ["/reported", "/start", "me@host:/srv"]
    let restored = try TerminalApplet(
      engine: engine, restoring: description,
      directories: .testing(home: "/home/pat", exists: { existing.contains($0) }))
    retained.append(restored)
    restored.start(origin: .user)
    await restored.settleStarts()

    // The tabs resolve at once and may answer in any order, so each is read through its own tab.
    let started = restored.tabs.compactMap { ($0.session as? FakeSession)?.launch }

    XCTAssertEqual(
      started.map { $0.workingDirectory.path }, ["/reported", "/start", "/home/pat", "/home/pat"])
    XCTAssertTrue(started.allSatisfy { $0.program == nil })
  }

  /// Catches a description that drops the starting directory, so the fallback has nothing to use.
  /// A tab launched in /start that has since reported /elsewhere describes both.
  func testTheDescriptionCarriesTheStartingDirectory() throws {
    let engine = FakeEngine()
    let applet = TerminalApplet(
      engine: engine,
      launch: .loginShell(
        workingDirectory: .testing("/start"), fallbackDirectory: .testing("/synthetic/home")),
      directories: .testing())
    retained.append(applet)
    applet.start(origin: .user)
    engine.sessions[0].onEvent?(.workingDirectoryChanged("/elsewhere"))

    let described = try TerminalDescription.decode(applet.describe())

    XCTAssertEqual(described.tabs[0].workingDirectory, "/elsewhere")
    XCTAssertEqual(described.tabs[0].startDirectory, "/start")
  }

  /// Catches a description from before the starting directory existed that no longer reads.
  func testADescriptionWithoutAStartingDirectoryStillReads() throws {
    let payload: JSONValue = .object([
      "mode": .string("shell"), "selectedTab": .number(0),
      "tabs": .array([.object(["workingDirectory": .string("/old")])]),
    ])

    let decoded = try TerminalDescription.decode(
      AppletDescription(type: "terminal", version: 1, payload: payload))

    XCTAssertEqual(decoded.tabs[0].workingDirectory, "/old")
    XCTAssertNil(decoded.tabs[0].startDirectory)
  }

  // MARK: Tabs

  private func tabBar(of applet: TerminalApplet) throws -> AppletTabBar {
    try XCTUnwrap(applet.view.subviews.compactMap { $0 as? AppletTabBar }.first)
  }

  /// Catches a tab bar that runs under the host's control badge. The badge covers the bar's
  /// trailing 24 points here, so the new-tab button must end before that edge.
  func testTheNewTabButtonStaysClearOfTheControlBadge() throws {
    let (applet, _, _, _) = makeApplet()
    applet.view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
    applet.openResolvedTab()

    applet.hostBadgeReachDidChange(24)
    applet.view.layoutSubtreeIfNeeded()

    let bar = try tabBar(of: applet)
    bar.layoutSubtreeIfNeeded()

    let button = try XCTUnwrap(bar.subviews.first { $0.accessibilityIdentifier() == "new-tab" })
    let end = bar.convert(button.frame, to: applet.view).maxX

    XCTAssertLessThanOrEqual(end, applet.view.bounds.width - 24)

    applet.hostBadgeReachDidChange(0)
    bar.layoutSubtreeIfNeeded()

    XCTAssertGreaterThan(bar.convert(button.frame, to: applet.view).maxX, end)
  }

  /// Catches a reselect that leaves the selected tab out of view. The user scrolls the selected tab
  /// off the bar, then selects it again from the keyboard or the palette. The tab is already
  /// selected, yet it comes back into view.
  func testReselectingTheSelectedTabScrollsItBackIntoView() throws {
    let (applet, _, _, _) = makeApplet()
    applet.view.frame = NSRect(x: 0, y: 0, width: 500, height: 300)

    for _ in 0..<9 { applet.openResolvedTab() }

    applet.view.layoutSubtreeIfNeeded()

    let bar = try tabBar(of: applet)
    let last = applet.tabCount - 1

    XCTAssertEqual(applet.selectedTabIndex, last)
    XCTAssertTrue(TabBarProbe.isFullyInView(bar, tab: last))

    TabBarProbe.scroll(bar, by: -10_000)
    XCTAssertFalse(TabBarProbe.isFullyInView(bar, tab: last))

    applet.selectTab(at: last)
    applet.view.layoutSubtreeIfNeeded()

    XCTAssertTrue(TabBarProbe.isFullyInView(bar, tab: last))

    TabBarProbe.scroll(bar, by: -10_000)
    XCTAssertTrue(applet.selectTab(id: applet.publishedTabs.selected))
    applet.view.layoutSubtreeIfNeeded()

    XCTAssertTrue(TabBarProbe.isFullyInView(bar, tab: last), "the palette's reselect")
  }

  /// Catches a tab bar that shows for a single tab, or that stays after the second tab closes.
  func testTheTabBarShowsOnlyWhileThereIsMoreThanOneTab() async throws {
    let (applet, _, _, _) = makeApplet()
    let bar = try tabBar(of: applet)
    XCTAssertTrue(bar.isHidden)

    applet.openResolvedTab()
    XCTAssertFalse(bar.isHidden)

    let closed = await applet.closeCurrentTab()
    XCTAssertEqual(closed, .closed)
    XCTAssertTrue(bar.isHidden)
  }

  /// Catches a terminal tab marked as controlled. A terminal owns its input and takes neither
  /// commands nor sent content, so even a grant the host accepted marks no tab.
  func testATerminalTabNeverCarriesTheAuthorityMarker() throws {
    let (applet, _, _, _) = makeApplet()

    applet.openResolvedTab()
    applet.authorityDidChange(PaneAuthority(owners: [AppletCaller(grant: "connection 1")]))

    XCTAssertTrue(applet.publishedTabs.all.allSatisfy { $0.markers.isEmpty })

    let bar = try tabBar(of: applet)

    XCTAssertTrue(bar.subviews.allSatisfy { !($0 is AppletMarkerView) })
  }

  /// Catches a chip that lands on every tab, on the wrong one, or not in the bar. The host names the
  /// second tab, so only that tab publishes the chip, and the bar draws it there. A terminal still
  /// takes no authority marker. Dropping the tab from the host's value clears the chip, and the
  /// host hears of each change.
  func testTheTerminalPublishesTheChipOnTheTabTheHostNames() throws {
    let (applet, _, host, _) = makeApplet()

    applet.openResolvedTab()

    let tabs = applet.publishedTabs.all
    let before = host.tabChanges

    applet.authorityDidChange(PaneAuthority(controlling: [tabs[1].id: ["watch (PID 5)"]]))

    XCTAssertEqual(applet.publishedTabs.all[0].markers.isEmpty, true)
    XCTAssertEqual(applet.publishedTabs.all[1].markers[.chip]?.controllers, ["watch (PID 5)"])
    XCTAssertNil(applet.publishedTabs.all[1].markers[.authority])
    XCTAssertGreaterThan(host.tabChanges, before)

    let bar = try tabBar(of: applet)

    XCTAssertEqual(bar.descendants(ofType: AppletMarkerView.self).map(\.kind), [.chip])

    applet.authorityDidChange(.none)

    XCTAssertTrue(applet.publishedTabs.all.allSatisfy { $0.markers.isEmpty })
    XCTAssertTrue(bar.descendants(ofType: AppletMarkerView.self).isEmpty)
  }

  /// Catches a bar close that resolves its index only when the close runs. A tab closes before the
  /// queued close runs, so the clicked tab shifts down one place. The clicked tab closes, and its
  /// neighbor stays.
  func testABarCloseClosesTheClickedTabAfterTheTabsShift() async throws {
    let (applet, engine, _, _) = makeApplet()

    for _ in 0..<3 { applet.openResolvedTab() }

    let bar = try tabBar(of: applet)
    bar.onClose?(applet.publishedTabs.all[1].id)

    let first = await applet.closeTab(at: 0)
    XCTAssertEqual(first, .closed)

    var turns = 0

    while applet.tabCount > 2, turns < 1000 {
      await Task.yield()
      turns += 1
    }

    XCTAssertEqual(applet.tabCount, 2)
    XCTAssertEqual(engine.sessions.map(\.closed), [true, true, false, false])
  }

  /// Catches a bar close that names the tab its item showed before a tab was inserted ahead of it.
  /// The item stays in its place and shows the inserted tab. Its close control closes that tab, by
  /// ID, and the tab that moved down stays open.
  func testABarCloseAfterAnInsertClosesTheTabNowInTheItemsPlace() async throws {
    let (applet, engine, _, _) = makeApplet()
    let ids = openTabs(applet, engine, count: 3)

    _ = applet.selectTab(id: ids[1])
    applet.openResolvedTab()

    let inserted = applet.publishedTabs.all[2].id
    let bar = try tabBar(of: applet)

    bar.layoutSubtreeIfNeeded()

    XCTAssertNotEqual(inserted, ids[2])
    XCTAssertEqual(applet.publishedTabs.all.map(\.id), [ids[0], ids[1], inserted, ids[2]])

    let item = try XCTUnwrap(bar.tabItem(at: 2))
    let button = try XCTUnwrap(item.subviews.compactMap { $0 as? NSButton }.first)

    button.performClick(nil)

    var turns = 0

    while applet.tabCount > 3, turns < 1000 {
      await Task.yield()
      turns += 1
    }

    XCTAssertEqual(applet.publishedTabs.all.map(\.id), [ids[0], ids[1], ids[2]])
    XCTAssertEqual(engine.sessions.map(\.closed), [false, false, false, true])
  }

  /// Catches a new tab that reuses the first tab's session, so both would share one tty. Each tab
  /// gets its own session, and only the selected one is shown and visible.
  func testEachTabIsItsOwnSessionAndOnlyTheSelectedOneShows() {
    let (applet, engine, _, _) = makeApplet()

    applet.openResolvedTab()

    XCTAssertEqual(engine.sessions.count, 2)
    XCTAssertFalse(engine.sessions[0] === engine.sessions[1])
    XCTAssertTrue(engine.sessions[0].view.isHidden)
    XCTAssertFalse(engine.sessions[1].view.isHidden)
    XCTAssertFalse(engine.sessions[0].visible)
    XCTAssertTrue(engine.sessions[1].visible)
    XCTAssertEqual(applet.tabCount, 2)
    XCTAssertEqual(applet.selectedTabIndex, 1)

    applet.selectTab(at: 0)

    XCTAssertFalse(engine.sessions[0].view.isHidden)
    XCTAssertTrue(engine.sessions[1].view.isHidden)
    XCTAssertTrue(engine.sessions[0].visible)
    XCTAssertFalse(engine.sessions[1].visible)
  }

  /// Catches a tab switch whose work grows with the tab count. A switch touches the tab that was
  /// shown and the one that shows now, and no other session. A close or reopen of a tab touches no
  /// other tab's session either. It cannot prove the cost of the walk over the tab list itself.
  func testASwitchTouchesOnlyTheTabsThatChangeVisibility() async {
    let (applet, engine, _, _) = makeApplet()

    for _ in 0..<4 { applet.openResolvedTab() }

    applet.selectTab(at: 2)
    for session in engine.sessions { session.focusAndVisibilityCalls = 0 }

    applet.selectTab(at: 4)

    XCTAssertEqual(
      engine.sessions.map { $0.focusAndVisibilityCalls > 0 }, [false, false, true, false, true])
    XCTAssertEqual(engine.sessions.map(\.visible), [false, false, false, false, true])
    XCTAssertEqual(engine.sessions.map(\.view.isHidden), [true, true, true, true, false])

    for session in engine.sessions { session.focusAndVisibilityCalls = 0 }

    let closed = await applet.closeTab(at: 0)
    XCTAssertEqual(closed, .closed)

    XCTAssertEqual(engine.sessions[1...].map { $0.focusAndVisibilityCalls }, [0, 0, 0, 0])
    XCTAssertTrue(engine.sessions[4].visible)
    XCTAssertEqual(applet.selectedTabIndex, 3)
  }

  /// Catches a terminal that draws under the tab bar. The bar is 28 points. A 300 point applet gives
  /// 272 to the terminal while there are two tabs and all 300 with one. A hidden tab's terminal
  /// keeps the pane's size too, so its program never draws at a stale width. The command gutter
  /// takes 8 points at the left.
  func testTheTerminalFillsWhatTheBarLeaves() async throws {
    let (applet, engine, _, _) = makeApplet()

    func frame(of session: FakeSession) -> NSRect {
      session.view.convert(session.view.bounds, to: applet.view)
    }

    applet.view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
    XCTAssertEqual(frame(of: engine.sessions[0]), NSRect(x: 8, y: 0, width: 392, height: 300))

    applet.openResolvedTab()
    XCTAssertEqual(frame(of: engine.sessions[1]), NSRect(x: 8, y: 28, width: 392, height: 272))
    XCTAssertEqual(frame(of: engine.sessions[0]), NSRect(x: 8, y: 28, width: 392, height: 272))

    applet.view.frame = NSRect(x: 0, y: 0, width: 500, height: 200)
    XCTAssertEqual(frame(of: engine.sessions[1]), NSRect(x: 8, y: 28, width: 492, height: 172))
    XCTAssertEqual(frame(of: engine.sessions[0]), NSRect(x: 8, y: 28, width: 492, height: 172))

    let closed = await applet.closeCurrentTab()
    XCTAssertEqual(closed, .closed)
    XCTAssertEqual(frame(of: engine.sessions[0]), NSRect(x: 8, y: 0, width: 492, height: 200))
  }

  /// Catches a new tab that starts elsewhere than the tab it was opened from, or lands at the end.
  /// With tabs in /a and /b and the first selected, the new tab starts in /a and sits between them.
  func testANewTabStartsInTheSelectedTabsDirectoryAndSitsRightAfterIt() async throws {
    let (applet, engine, _, first) = makeApplet()
    first.onEvent?(.workingDirectoryChanged("/a"))
    applet.openTab()
    await applet.settleStarts()
    engine.sessions[1].onEvent?(.workingDirectoryChanged("/b"))
    applet.selectTab(at: 0)

    applet.openTab()
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions[2].launch.workingDirectory.path, "/a")
    XCTAssertNil(engine.sessions[2].launch.program)
    engine.sessions[2].onEvent?(.workingDirectoryChanged("/c"))

    let description = try TerminalDescription.decode(applet.describe())
    XCTAssertEqual(description.tabs.map(\.workingDirectory), ["/a", "/c", "/b"])
    XCTAssertEqual(description.selectedTab, 1)
  }

  /// Catches program mode that opens a second tab. The one tab is the one program.
  func testProgramModeRunsOneProgramAndOpensNoTab() throws {
    let engine = FakeEngine()
    let applet = try TerminalApplet(
      engine: engine, program: "vim -u NONE -N 'my file'", directories: .testing())
    retained.append(applet)
    applet.start(origin: .user)

    XCTAssertFalse(applet.canOpenTab)
    applet.openResolvedTab()

    XCTAssertEqual(engine.sessions.count, 1)
    XCTAssertEqual(applet.tabCount, 1)
    XCTAssertEqual(engine.sessions[0].launch.program, ["vim", "-u", "NONE", "-N", "my file"])
    XCTAssertEqual(engine.sessions[0].launch.environment, identity)
    XCTAssertEqual(applet.title, "vim")
  }

  /// Catches a description that loses the program or the mode. It stays data: building the applet
  /// and describing it starts nothing beyond the one session the caller asked for.
  func testProgramDescriptionKeepsTheModeAndTheCommand() throws {
    let engine = FakeEngine()
    let applet = try TerminalApplet(
      engine: engine, program: "./deploy.sh --dry-run", directories: .testing())

    let description = try TerminalDescription.decode(applet.describe())

    XCTAssertEqual(description.mode, .program)
    XCTAssertEqual(description.command, "./deploy.sh --dry-run")
    XCTAssertEqual(description.tabs.count, 1)
    XCTAssertTrue(engine.sessions.isEmpty)
  }

  /// Catches a command line that reaches a shell. Each of these would run something other than one
  /// program, or nothing at all, so the applet refuses it before any session starts.
  func testProgramLinesThatAreNotOneProgramAreRefusedBeforeAnythingStarts() {
    let engine = FakeEngine()
    let lines = ["", "   ", "ls | less", "echo 'oops", "rm -rf ~", "echo $HOME", "a; b", "x \\"]

    for line in lines {
      XCTAssertThrowsError(
        try TerminalApplet(engine: engine, program: line, directories: .testing()), "\(line)"
      ) {
        XCTAssertTrue($0 is ShellWordsError, "\(line) threw \($0)")
      }
    }

    XCTAssertTrue(engine.sessions.isEmpty)
  }

  /// Catches `program:` that builds its launch some way other than the program launch, which would
  /// drop the ssh fallback TERM. The rule itself is owned by the ShellWords and integration tests.
  func testProgramModeSshGetsAFallbackTerm() throws {
    let engine = FakeEngine()

    for (line, expected) in [
      ("ssh -F /dev/null host", "xterm-256color"),
      ("/usr/bin/ssh host", "xterm-256color"),
      ("ssh-keygen -l", nil),
      ("mosh host", nil),
    ] as [(String, String?)] {
      let applet = try TerminalApplet(engine: engine, program: line, directories: .testing())
      retained.append(applet)
      applet.start(origin: .user)

      XCTAssertEqual(engine.sessions.last?.launch.environment["TERM"], expected, line)
    }
  }

  /// Catches a tab close that ends a program without asking. An idle tab closes at once. A tab
  /// running something asks, naming the tab by its title, and stays open when the user declines.
  func testClosingATabRunningSomethingAsksAndAnIdleTabDoesNot() async {
    let (applet, engine, host, _) = makeApplet()
    applet.openResolvedTab()
    engine.sessions[1].onEvent?(.titleChanged("vim notes.txt"))

    let idleClosed = await applet.closeCurrentTab()
    XCTAssertEqual(idleClosed, .closed)
    XCTAssertTrue(host.confirmations.isEmpty, "an idle prompt asked first")
    XCTAssertTrue(engine.sessions[1].closed)
    XCTAssertEqual(applet.tabCount, 1)

    applet.openResolvedTab()
    engine.sessions[2].onEvent?(.titleChanged("vim notes.txt"))
    engine.sessions[2].isRunningSomething = true
    host.answer = false

    let declined = await applet.closeCurrentTab()
    XCTAssertEqual(declined, .declined)
    XCTAssertEqual(host.confirmations.count, 1)
    XCTAssertTrue(
      host.confirmations.first?.detail.contains("\u{201C}vim notes.txt\u{201D}") ?? false)
    XCTAssertEqual(applet.tabCount, 2)
    XCTAssertFalse(engine.sessions[2].closed)

    host.answer = true
    let accepted = await applet.closeCurrentTab()
    XCTAssertEqual(accepted, .closed)
    XCTAssertEqual(host.confirmations.count, 2)
    XCTAssertEqual(applet.tabCount, 1)
    XCTAssertTrue(engine.sessions[2].closed)
  }

  /// Catches a second Cmd-W that stacks on an open tab question, and a decline that closes the pane
  /// once the tab count drops to one while the question is open. The second request is refused and
  /// says so. The answer is declined, so neither the tab nor the pane goes.
  func testADeclinedQuestionKeepsTheTabEvenWhenTheCountDropsToOne() async {
    let (applet, engine, host, _) = makeApplet()
    applet.openResolvedTab()
    engine.sessions[1].isRunningSomething = true
    host.holdsQuestions = true

    let first = Task { await applet.closeCurrentTab() }
    var questions = host.questions.stream.makeAsyncIterator()
    await questions.next()
    XCTAssertNotNil(host.pendingAnswer)

    let second = await applet.closeCurrentTab()
    XCTAssertEqual(second, .questionPending)
    XCTAssertEqual(host.confirmations.count, 1)
    XCTAssertEqual(host.posts.map(\.text), [AppletTabClosing.questionPendingNotice])

    engine.sessions[0].onEvent?(.exited)
    XCTAssertEqual(applet.tabCount, 1)

    host.pendingAnswer?.resume(returning: false)
    let answer = await first.value

    XCTAssertEqual(answer, .declined)
    XCTAssertEqual(applet.tabCount, 1)
    XCTAssertFalse(host.exited)
  }

  /// Catches a tab list rebuilt on each read. The applet keeps one store and updates it in place, so
  /// a tab's accessibility element is the same object after a title change and a selection change.
  /// Positions and element frames follow an insert and a remove.
  func testATabKeepsItsElementThroughATitleChangeAndASelectionChange() async throws {
    let (applet, engine, _, _) = makeApplet()
    let ids = openTabs(applet, engine, count: 3)
    let bar = try tabBar(of: applet)
    let element = try XCTUnwrap(bar.element(at: 1))
    let entry = applet.publishedTabs.entry(at: 1)

    engine.sessions[1].onEvent?(.titleChanged("vim again"))
    _ = applet.selectTab(id: ids[2])
    _ = applet.selectTab(id: ids[1])

    XCTAssertTrue(bar.element(at: 1) === element, "the tab's element was rebuilt")
    XCTAssertTrue(applet.publishedTabs.entry(at: 1) === entry)
    XCTAssertEqual(applet.publishedTabs.entry(at: 1)?.title, "vim again")

    applet.openResolvedTab()
    _ = applet.selectTab(id: ids[1])
    let closed = await applet.closeTabs(ids: [ids[0]])

    XCTAssertEqual(closed, .closed)
    XCTAssertEqual(applet.publishedTabs.position(of: ids[1]), 0)
    XCTAssertTrue(bar.element(at: 0) === element, "the element did not follow its tab")

    for position in 0..<applet.publishedTabs.count {
      let each = try XCTUnwrap(bar.element(at: position))

      XCTAssertEqual(each.accessibilityIdentifier(), "tab-\(position)")
      XCTAssertEqual(each.accessibilityFrame(), bar.screenFrame(ofTab: position))
      XCTAssertEqual(applet.publishedTabs.entry(at: position)?.position, position)
    }
  }

  /// Catches a directory a tab reports that the palette cannot search. The tab list reads the
  /// directory live, so the detail follows the shell's report and a new report replaces it.
  func testATabListCarriesTheWorkingDirectoryTheShellLastReported() {
    let (applet, engine, _, _) = makeApplet()
    let id = applet.publishedTabs.first.id

    engine.sessions[0].onEvent?(.workingDirectoryChanged("/synthetic/first"))
    XCTAssertEqual(applet.publishedTabs.details(of: id), ["/synthetic/first"])
    XCTAssertEqual(applet.publishedTabs.first.details, ["/synthetic/first"])

    engine.sessions[0].onEvent?(.workingDirectoryChanged("/synthetic/second"))
    XCTAssertEqual(applet.publishedTabs.details(of: id), ["/synthetic/second"])
  }

  /// Catches a bar list that keeps a closed pane's applet alive. A caller holds the list, as the
  /// bar does. The applet goes when its owner lets it go, and the list then holds no tabs.
  func testTheBarsListDoesNotKeepTheApplet() {
    var list: AppletTabList?
    weak var watched: TerminalApplet?

    autoreleasepool {
      let engine = FakeEngine()
      let applet = TerminalApplet(
        engine: engine, directories: .testing(home: NSHomeDirectory()))

      applet.start(origin: .user)
      watched = applet
      list = applet.publishedTabs
      applet.close()
    }

    XCTAssertNil(watched, "the tab list kept the applet alive")
    XCTAssertEqual(list?.count, 0)
  }

  /// Opens tabs until there are `count`, each titled by its index, and returns their IDs.
  private func openTabs(_ applet: TerminalApplet, _ engine: FakeEngine, count: Int)
    -> [AppletTabID]
  {
    while applet.tabCount < count { applet.openResolvedTab() }

    for (index, session) in engine.sessions.enumerated() {
      session.onEvent?(.titleChanged("tab \(index)"))
    }

    return applet.publishedTabs.all.map(\.id)
  }

  /// Catches a set close that asks once per tab, or one that hides a tab's reason. Two of four tabs
  /// run something. One question names both by title, and declining it closes no tab at all.
  func testASetCloseAsksOneQuestionListingEachTabsReason() async {
    let (applet, engine, host, _) = makeApplet()
    let ids = openTabs(applet, engine, count: 4)
    engine.sessions[1].isRunningSomething = true
    engine.sessions[3].isRunningSomething = true
    host.answer = false

    let declined = await applet.closeTabs(ids: [ids[1], ids[2], ids[3]])

    XCTAssertEqual(declined, .declined)
    XCTAssertEqual(applet.tabCount, 4)
    XCTAssertEqual(host.confirmations.count, 1)

    let detail = host.confirmations.first?.detail ?? ""

    XCTAssertEqual(host.confirmations.first?.title, "Close 3 tabs?")
    XCTAssertTrue(detail.contains("\u{201C}tab 1\u{201D} is running something"), detail)
    XCTAssertTrue(detail.contains("\u{201C}tab 3\u{201D} is running something"), detail)
    XCTAssertFalse(detail.contains("tab 2"), detail)
    XCTAssertTrue(engine.sessions.allSatisfy { !$0.closed })

    host.answer = true

    let accepted = await applet.closeTabs(ids: [ids[1], ids[2], ids[3]])

    XCTAssertEqual(accepted, .closed)
    XCTAssertEqual(applet.publishedTabs.all.map(\.id), [ids[0]])
    XCTAssertEqual(host.confirmations.count, 2)
  }

  /// Catches a set of idle tabs that asks, and a set that holds every tab. An idle set closes at
  /// once. A set that holds every tab is the pane's to close, so nothing closes and nothing asks.
  func testAnIdleSetClosesAtOnceAndAFullSetIsAPaneClose() async {
    let (applet, engine, host, _) = makeApplet()
    let ids = openTabs(applet, engine, count: 3)

    let everything = await applet.closeTabs(ids: ids)

    XCTAssertEqual(everything, .nothingToClose)
    XCTAssertEqual(applet.tabCount, 3)

    let idle = await applet.closeTabs(ids: [ids[0], ids[2]])

    XCTAssertEqual(idle, .closed)
    XCTAssertTrue(host.confirmations.isEmpty)
    XCTAssertEqual(applet.publishedTabs.all.map(\.id), [ids[1]])
  }

  /// Catches a set close that names a closed tab. IDs the applet no longer has are skipped, and a
  /// set of only such IDs closes nothing and is not a pane close.
  func testAGoneTabInTheSetIsSkipped() async {
    let (applet, engine, _, _) = makeApplet()
    let ids = openTabs(applet, engine, count: 3)

    let gone = await applet.closeTabs(ids: [.make()])

    XCTAssertEqual(gone, .declined)

    let mixed = await applet.closeTabs(ids: [.make(), ids[0]])

    XCTAssertEqual(mixed, .closed)
    XCTAssertEqual(applet.publishedTabs.all.map(\.id), [ids[1], ids[2]])
  }

  /// Catches a close from a background tab's menu that leaves a different tab selected than the
  /// close button does. The button closes a tab and keeps the selection on the tab that was
  /// selected, and Close Tab by ID does the same for a background tab.
  func testClosingABackgroundTabKeepsTheSelectedTab() async {
    let (applet, engine, _, _) = makeApplet()
    let ids = openTabs(applet, engine, count: 4)

    applet.selectTab(at: 2)

    let result = await applet.closeTabs(ids: [ids[0]])

    XCTAssertEqual(result, .closed)
    XCTAssertEqual(applet.publishedTabs.selected, ids[2])

    let right = await applet.closeTabs(ids: [ids[3]])

    XCTAssertEqual(right, .closed)
    XCTAssertEqual(applet.publishedTabs.selected, ids[2])
  }

  /// Catches a set that takes the selected tab without a successor. Close Other Tabs from a
  /// background tab leaves the menu's tab selected, the one tab left. Close Tabs to the Right with
  /// the selection to the right of the menu's tab leaves the menu's tab selected too.
  func testASelectedTabInTheSetHandsTheSelectionToASurvivor() async {
    let (applet, engine, _, _) = makeApplet()
    var ids = openTabs(applet, engine, count: 4)

    let others = await applet.closeTabs(ids: [ids[0], ids[2], ids[3]])

    XCTAssertEqual(others, .closed)
    XCTAssertEqual(applet.publishedTabs.selected, ids[1])
    XCTAssertEqual(applet.publishedTabs.all.map(\.id), [ids[1]])

    ids = openTabs(applet, engine, count: 4)
    applet.selectTab(at: 3)

    let right = await applet.closeTabs(ids: [ids[2], ids[3]])

    XCTAssertEqual(right, .closed)
    XCTAssertEqual(applet.publishedTabs.selected, ids[1])
  }

  /// Catches a set close that records closed tabs in an order a reopen cannot undo. The tabs close
  /// from the right, so reopening the newest first puts each back at its own place.
  func testASetCloseReopensInPlace() async {
    let (applet, engine, host, _) = makeApplet()
    let ids = openTabs(applet, engine, count: 4)

    _ = await applet.closeTabs(ids: [ids[1], ids[2], ids[3]])

    XCTAssertEqual(applet.closedTabStamps.count, 3)
    XCTAssertTrue(host.confirmations.isEmpty)

    for stamp in applet.closedTabStamps {
      _ = applet.reopenTab(stamp: stamp, startingIn: .none, select: true)
    }

    XCTAssertEqual(applet.tabCount, 4)
    XCTAssertEqual(
      applet.publishedTabs.all.dropFirst().map(\.title), ["Terminal", "Terminal", "Terminal"])
  }

  /// Catches a bar whose right-click never reaches the host. The applet forwards the bar's request
  /// to its host with the tab's ID, and hands back the host's menu.
  func testTheBarsMenuRequestReachesTheHostByTabID() throws {
    let (applet, engine, host, _) = makeApplet()
    let ids = openTabs(applet, engine, count: 2)
    let menu = NSMenu()

    host.tabMenus[ids[1]] = menu

    let bar = try tabBar(of: applet)

    XCTAssertTrue(bar.onMenu?(ids[1]) === menu)
    XCTAssertNil(bar.onMenu?(ids[0]))
    XCTAssertEqual(host.menuRequests, [ids[1], ids[0]])
  }

  /// Catches an agreed question that closes a tab which became the only one. There is no tab to
  /// close then, so the host's pane close asks again before ending the work.
  func testAnAgreedQuestionOnTheOnlyTabLeftAnswersNothingToClose() async {
    let (applet, engine, host, _) = makeApplet()
    applet.openResolvedTab()
    engine.sessions[1].isRunningSomething = true
    host.holdsQuestions = true

    let task = Task { await applet.closeCurrentTab() }
    var questions = host.questions.stream.makeAsyncIterator()
    await questions.next()
    engine.sessions[0].onEvent?(.exited)

    host.pendingAnswer?.resume(returning: true)

    let answer = await task.value
    XCTAssertEqual(answer, .nothingToClose)
    XCTAssertEqual(applet.tabCount, 1)
    XCTAssertFalse(engine.sessions[1].closed)
  }

  /// Catches a close question that stays up after the tabs it names exit on their own. The question
  /// ends with the last named tab, and a tab it does not name changes nothing. The caller learns
  /// that nothing was left to close.
  func testACloseQuestionEndsWhenEveryTabItNamesIsGone() async throws {
    let (applet, engine, host, _) = makeApplet()
    let ids = openTabs(applet, engine, count: 4)
    engine.sessions[1].isRunningSomething = true
    engine.sessions[2].isRunningSomething = true
    host.holdsQuestions = true

    let task = Task { await applet.closeTabs(ids: [ids[1], ids[2]]) }
    var questions = host.questions.stream.makeAsyncIterator()
    await questions.next()

    let lifetime = try XCTUnwrap(host.confirmLifetimes.first ?? nil, "the question has no lifetime")

    engine.sessions[3].onEvent?(.exited)
    XCTAssertFalse(lifetime.hasEnded, "a tab the question does not name ended it")

    engine.sessions[1].onEvent?(.exited)
    XCTAssertFalse(lifetime.hasEnded, "one of two named tabs ended it")

    engine.sessions[2].onEvent?(.exited)
    XCTAssertTrue(lifetime.hasEnded, "the question outlived every tab it names")

    let answer = await task.value

    XCTAssertEqual(answer, .nothingToClose)
    XCTAssertEqual(applet.tabCount, 1)
  }

  /// Catches a clipboard question that stays up after the tab that asked is gone. The request is
  /// denied, whether the tab exits or the whole pane closes.
  func testAClipboardQuestionEndsWithItsTab() async throws {
    let (applet, engine, host, _) = makeApplet()
    applet.openResolvedTab()
    host.holdsQuestions = true

    let answers = Answers()
    let request = TerminalClipboardRequest(kind: .read, text: "x") { answers.append($0) }
    engine.sessions[1].onEvent?(.clipboardRequest(request))

    var questions = host.questions.stream.makeAsyncIterator()
    await questions.next()

    let lifetime = try XCTUnwrap(host.confirmLifetimes.first ?? nil, "the question has no lifetime")

    XCTAssertFalse(lifetime.hasEnded)

    engine.sessions[1].onEvent?(.exited)

    XCTAssertTrue(lifetime.hasEnded, "the question outlived its tab")

    await settle { answers.all.count == 1 }

    XCTAssertEqual(answers.all, [false])

    let second = TerminalClipboardRequest(kind: .write, text: "y") { answers.append($0) }
    engine.sessions[0].onEvent?(.clipboardRequest(second))
    await questions.next()

    let paneLifetime = try XCTUnwrap(host.confirmLifetimes.last ?? nil)

    applet.close()

    XCTAssertTrue(paneLifetime.hasEnded, "the question outlived its pane")
  }

  /// Catches a controlled session's permission question that stays up after its tab is gone.
  func testAPermissionQuestionEndsWithItsTab() async throws {
    let (applet, engine, host, _) = makeApplet()
    applet.openResolvedTab()

    let answers = Answers()
    let request = TerminalClipboardRequest(kind: .write, text: "w", offersSession: true) {
      answers.append($0)
    }

    engine.sessions[1].onEvent?(.clipboardRequest(request))

    await settle { host.permissions.count == 1 }

    let lifetime = try XCTUnwrap(
      host.permissionLifetimes.first ?? nil, "the question has no lifetime")

    XCTAssertFalse(lifetime.hasEnded)

    engine.sessions[1].onEvent?(.exited)

    XCTAssertTrue(lifetime.hasEnded, "the question outlived its tab")
  }

  /// Catches the last tab closing as a tab. It is a pane close, which the host owns, so the applet
  /// refuses and leaves its session running, whatever that session is doing.
  func testTheLastTabIsNeverClosedAsATab() async {
    let (applet, _, host, session) = makeApplet()
    session.isRunningSomething = true

    let closed = await applet.closeCurrentTab()

    XCTAssertEqual(closed, .nothingToClose)
    XCTAssertTrue(host.confirmations.isEmpty)
    XCTAssertFalse(session.closed)
    XCTAssertEqual(applet.tabCount, 1)
  }

  /// Catches a pane that reads as idle while a background tab runs something, which would let a
  /// later close skip its dialog. The pane is running when any tab is, and the labels name them.
  func testAPaneIsRunningSomethingWhenAnyTabIs() {
    let (applet, engine, _, first) = makeApplet()
    first.onEvent?(.titleChanged("vim"))
    applet.openResolvedTab()
    XCTAssertFalse(applet.isRunningSomething)

    first.isRunningSomething = true

    XCTAssertEqual(applet.selectedTabIndex, 1)
    XCTAssertTrue(applet.isRunningSomething)
    XCTAssertEqual(applet.runningTabLabels, ["vim"])

    first.isRunningSomething = false
    engine.sessions[1].isRunningSomething = true
    engine.sessions[1].hasExited = true
    XCTAssertFalse(applet.isRunningSomething, "an exited tab still counts")
  }

  /// Catches status bar segments that follow the last event instead of the selected tab. Tab one
  /// is in /var/tmp with a failed command. Tab two starts in the same directory with no failure. A
  /// background tab's new directory still reaches the host, which saves the layout. It does not
  /// change the segments.
  func testSegmentsReflectTheSelectedTab() {
    let (applet, engine, host, first) = makeApplet()
    first.onEvent?(.workingDirectoryChanged("/var/tmp"))
    first.finishCommand(exitCode: 2)

    applet.openResolvedTab(in: "/var/tmp")
    XCTAssertEqual(applet.segments, [AppletSegment(symbolName: "folder", text: "tmp")])

    engine.sessions[1].onEvent?(.workingDirectoryChanged("/Users/x/proj"))
    XCTAssertEqual(applet.segments, [AppletSegment(symbolName: "folder", text: "proj")])

    let changes = host.changes
    first.onEvent?(.workingDirectoryChanged("/etc"))
    XCTAssertEqual(applet.segments, [AppletSegment(symbolName: "folder", text: "proj")])
    XCTAssertGreaterThan(host.changes, changes, "a background directory change was never saved")

    applet.selectTab(at: 0)
    XCTAssertEqual(
      applet.segments,
      [
        AppletSegment(symbolName: "folder", text: "etc"),
        AppletSegment(symbolName: "xmark.circle", text: "2", style: .error),
      ])
    XCTAssertGreaterThan(host.changes, changes)
  }

  /// Catches a pane that closes when one of several shells exits, or stays open when the last one
  /// does.
  func testAShellExitClosesItsTabAndOnlyTheLastClosesThePane() {
    let (applet, engine, host, first) = makeApplet()
    applet.openResolvedTab()
    applet.selectTab(at: 0)

    engine.sessions[1].hasExited = true
    engine.sessions[1].onEvent?(.exited)

    XCTAssertFalse(host.exited)
    XCTAssertEqual(applet.tabCount, 1)
    XCTAssertTrue(engine.sessions[1].closed)

    first.hasExited = true
    first.onEvent?(.exited)

    XCTAssertTrue(host.exited)
  }

  /// Catches a pane close that leaves a background tab's shell running.
  func testClosingTheAppletClosesEveryTab() {
    let (applet, engine, _, _) = makeApplet()
    applet.openResolvedTab()
    applet.openResolvedTab()

    applet.close()

    XCTAssertEqual(engine.sessions.count, 3)
    XCTAssertTrue(engine.sessions.allSatisfy { $0.closed })
  }

  /// Catches a description that drops tabs or the selection. Restoring starts a fresh shell in each
  /// tab's directory, runs no program, and selects the same tab.
  func testDescriptionKeepsEveryTabAndRestoresThem() async throws {
    let (applet, engine, _, first) = makeApplet()
    first.onEvent?(.workingDirectoryChanged("/one"))
    applet.openResolvedTab()
    engine.sessions[1].onEvent?(.workingDirectoryChanged("/two"))
    applet.openResolvedTab()
    engine.sessions[2].onEvent?(.workingDirectoryChanged("/three"))
    applet.selectTab(at: 1)

    let description = applet.describe()
    let restored = try TerminalApplet(
      engine: engine, restoring: description, directories: .testing())
    retained.append(restored)
    restored.start(origin: .user)
    await restored.settleStarts()

    XCTAssertEqual(engine.sessions.count, 6)
    let started = restored.tabs.compactMap { ($0.session as? FakeSession)?.launch }

    XCTAssertEqual(started.map { $0.workingDirectory.path }, ["/one", "/two", "/three"])
    XCTAssertTrue(started.allSatisfy { $0.program == nil })
    XCTAssertEqual(restored.tabCount, 3)
    XCTAssertEqual(restored.selectedTabIndex, 1)
  }

  // MARK: Published tabs

  /// Catches a tab list that omits background tabs, or whose directory comes from the selected tab.
  /// Each tab reports its own title and the directory its own shell reported.
  func testEveryTabPublishesItsOwnTitleAndDirectory() {
    let (applet, engine, _, first) = makeApplet()
    first.onEvent?(.titleChanged("vim notes"))
    first.onEvent?(.workingDirectoryChanged("/a"))
    applet.openResolvedTab()
    engine.sessions[1].onEvent?(.workingDirectoryChanged("/b"))

    let list = applet.publishedTabs

    XCTAssertEqual(list.all.map(\.title), ["vim notes", "Terminal"])
    XCTAssertEqual(list.all.map(\.details), [["/a"], ["/b"]])
    XCTAssertEqual(list.selected, list.rest[0].id)
    XCTAssertEqual(Set(list.all.map(\.id)).count, 2)
  }

  /// Catches a change signal that fires only for the selected tab, as the title signal does. A
  /// program in a background tab that retitles itself must still reach the palette.
  func testABackgroundTabsTitleAndDirectoryChangesSignal() {
    let (applet, engine, host, first) = makeApplet()
    applet.openResolvedTab()
    host.tabChanges = 0
    host.changes = 0

    first.onEvent?(.titleChanged("htop"))
    XCTAssertEqual(host.tabChanges, 1)

    first.onEvent?(.workingDirectoryChanged("/var"))
    XCTAssertEqual(host.tabChanges, 2)

    XCTAssertEqual(applet.publishedTabs.first.title, "htop")
    XCTAssertEqual(engine.sessions.count, 2)
  }

  /// Catches opening, selecting, or closing a tab that leaves the palette's list stale.
  func testOpeningSelectingAndClosingATabSignal() async {
    let (applet, _, host, _) = makeApplet()
    host.tabChanges = 0

    applet.openResolvedTab()
    XCTAssertEqual(host.tabChanges, 1)

    applet.selectTab(at: 0)
    XCTAssertEqual(host.tabChanges, 2)

    _ = await applet.closeCurrentTab()
    XCTAssertEqual(host.tabChanges, 3)
    XCTAssertEqual(applet.publishedTabs.all.count, 1)
  }

  /// Catches selection by ID that falls back to an index, which would pick another tab after a
  /// tab before it closed. A closed tab's ID selects nothing.
  func testSelectingByIDFollowsTheTabAndAClosedIDIsGone() async {
    let (applet, _, _, _) = makeApplet()
    applet.openResolvedTab()
    applet.openResolvedTab()

    let ids = applet.publishedTabs.all.map(\.id)
    XCTAssertEqual(ids.count, 3)

    XCTAssertTrue(applet.selectTab(id: ids[0]))
    XCTAssertEqual(applet.publishedTabs.selected, ids[0])

    XCTAssertTrue(applet.selectTab(id: ids[2]))
    XCTAssertEqual(applet.publishedTabs.selected, ids[2])

    _ = await applet.closeCurrentTab()
    XCTAssertFalse(applet.selectTab(id: ids[2]), "a closed tab's ID resolved")
    XCTAssertEqual(applet.publishedTabs.all.map(\.id), [ids[0], ids[1]])
  }

  /// Catches tab IDs that survive a save. A restored tab is a new tab, so the ID of the tab it was
  /// saved from resolves to nothing.
  func testARestoredTabGetsANewID() throws {
    let (applet, engine, _, _) = makeApplet()
    let old = applet.publishedTabs.first.id

    let restored = try TerminalApplet(
      engine: engine, restoring: applet.describe(), directories: .testing())
    retained.append(restored)

    XCTAssertNotEqual(restored.publishedTabs.first.id, old)
    XCTAssertFalse(restored.selectTab(id: old))
  }
}

extension NSView {
  fileprivate func descendants<T: NSView>(ofType type: T.Type) -> [T] {
    subviews.flatMap { ($0 as? T).map { [$0] } ?? [] }
      + subviews.flatMap { $0.descendants(ofType: type) }
  }
}
