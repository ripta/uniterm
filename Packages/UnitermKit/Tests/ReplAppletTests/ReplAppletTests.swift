import AppKit
import AppletKit
import AppletTestSupport
import Darwin
import DefaultsTestSupport
import DirectoryTestSupport
import Preferences
import ProcessInspection
import ScriptTestSupport
import ScriptWire
import StatusKit
import Theme
import XCTest

@testable import ReplApplet
@testable import ScriptHost
@testable import TerminalSurface
@testable import WindowKit

/// A terminal view that takes the keyboard and counts the keys that reach it.
@MainActor
final class ReplKeyRecordingView: NSView {
  private(set) var keyDowns = 0

  override var acceptsFirstResponder: Bool { true }

  override func keyDown(with event: NSEvent) {
    keyDowns += 1
  }
}

@MainActor
final class ReplFakeSession: TerminalSession {
  let view: NSView = ReplKeyRecordingView()
  var onEvent: (@MainActor (TerminalEvent) -> Void)?
  var title = ""
  var workingDirectory: String?
  var gridSize = TerminalGridSize(columns: 80, rows: 24)

  var onContextMenu: (@MainActor (NSEvent) -> Bool)?

  /// What libghostty reports for any program with no prompt marks: always running. The REPL must
  /// never read it.
  var isRunningSomething = true
  var hasExited = false
  var closed = false
  let launch: TerminalLaunch

  init(launch: TerminalLaunch) { self.launch = launch }

  func send(text: String) {}
  var acceptsInput = true
  func perform(_ action: TerminalAction) {}
  func resize(to size: CGSize) {}
  func setFocused(_ focused: Bool) {}
  func setVisible(_ visible: Bool) {}

  var clipboardPolicies: [TerminalClipboardPolicy] = []
  var clipboardPolicy: TerminalClipboardPolicy { clipboardPolicies.last ?? .interactive }
  func setClipboardPolicy(_ policy: TerminalClipboardPolicy) { clipboardPolicies.append(policy) }

  func scrollbackText() -> String? { nil }

  /// What `captureFrame` gives, and how many times it was asked.
  var frameResult: Result<TerminalFrame, TerminalFrameFailure> = .failure(.empty)
  var frameRequests = 0

  func captureFrame(
    completion: @escaping @MainActor (Result<TerminalFrame, TerminalFrameFailure>) -> Void
  ) {
    frameRequests += 1
    completion(frameResult)
  }

  func close() { closed = true }
}

@MainActor
final class ReplFakeEngine: TerminalEngine {
  var sessions: [ReplFakeSession] = []
  var anySessionRunningSomething = false

  /// The area each session was started for, in order.
  var areas: [TerminalArea] = []

  func makeSession(
    launch: TerminalLaunch, clipboardPolicy: TerminalClipboardPolicy, area: TerminalArea
  ) throws -> any TerminalSession {
    let session = ReplFakeSession(launch: launch)
    session.clipboardPolicies = [clipboardPolicy]
    sessions.append(session)
    areas.append(area)

    return session
  }

  func apply(palette: ThemePalette) throws {}
}

/// The REPL applet over a fake terminal engine and a real script host. A raw peer plays the helper,
/// so each test controls exactly what the helper reports and when it dies. These prove the pane's
/// behavior: what it launches, what it keeps, when it asks before closing, and what it does when
/// the helper dies. They cannot prove a real helper or a real terminal, which `ScriptReplTests` and
/// the UI tests cover.
@MainActor
final class ReplAppletTests: XCTestCase {
  private var directory: URL!
  private var host: ScriptHost!
  private var engine: ReplFakeEngine!
  private var applets: [ReplApplet] = []
  private var peers: [FramedSocket] = []
  private let testDefaults = TestDefaults(prefix: "uniterm-repl-test")
  private var windows: WindowSet?
  private let killed = Killed()
  private var extraHosts: [(host: ScriptHost, directory: URL)] = []

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ut-\(UUID().uuidString.prefix(8))", isDirectory: true)

    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    let killed = killed
    let reaper = ProcessReaper(
      delay: .milliseconds(20), isRunning: { _ in true }, kill: { killed.add($0.pid) })

    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { _ in .noWindow }, reaper: reaper)
    host.start()

    TestSessionRoot.record(in: host)

    engine = ReplFakeEngine()
  }

  override func tearDown() async throws {
    for controller in windows?.controllers ?? [] {
      controller.window?.close()
    }

    for applet in applets {
      applet.close()
    }

    for peer in peers {
      peer.shutdownAndClose()
    }

    host.stop()
    try? FileManager.default.removeItem(at: directory)

    for extra in extraHosts {
      extra.host.stop()
      try? FileManager.default.removeItem(at: extra.directory)
    }

    testDefaults.discard()
  }

  private var services: ReplServices {
    ReplServices(
      helper: { URL(fileURLWithPath: "/synthetic/uniterm") },
      openChannel: { [host] history in
        guard let host else { return .refused(.scriptingOff) }

        let opening = host.admitRepl(history: history)

        if case .channel(let channel) = opening {
          TestSessionRoot.set(on: channel)
        }

        return opening
      })
  }

  /// Catches a REPL whose tab never carries the chip the host names for it, or keeps it after the
  /// host drops it. The one tab shows the chip only while the host's value names it, and the host
  /// hears of the change.
  func testTheReplPublishesTheChipOnlyWhileTheHostNamesItsTab() {
    let host = RecordingHost()
    let applet = makeApplet(host: host)
    let tab = applet.publishedTabs.first.id
    let before = host.tabChanges

    XCTAssertTrue(applet.publishedTabs.first.markers.isEmpty)

    applet.authorityDidChange(PaneAuthority(controlling: [tab: ["repl (PID 7)"]]))

    XCTAssertEqual(applet.publishedTabs.first.markers[.chip]?.controllers, ["repl (PID 7)"])
    XCTAssertGreaterThan(host.tabChanges, before)

    applet.authorityDidChange(.none)

    XCTAssertTrue(applet.publishedTabs.first.markers.isEmpty)
  }

  /// Catches a REPL that offers the terminal's command menu, though it marks no commands.
  func testTheReplOffersNoCommandMenu() {
    let applet = makeApplet()

    XCTAssertNil(engine.sessions[0].onContextMenu, "\(applet.publishedTabs.first.title)")
  }

  /// Catches a helper that starts on a grid its pane does not have. A restart matters most, since the
  /// ended strip still covers part of the pane when the fresh helper starts.
  func testAHelperStartsAtTheSizeItsViewGets() async throws {
    let applet = ReplApplet(
      engine: engine, services: services, directories: .testing(home: "/synthetic/home"))
    applets.append(applet)
    applet.view.frame = NSRect(x: 0, y: 0, width: 500, height: 300)

    applet.start(origin: .user)
    engine.sessions[0].onEvent?(.exited)
    XCTAssertTrue(applet.isEnded)
    applet.restart()

    let pane = CGSize(width: 500, height: 300)

    XCTAssertEqual(engine.areas.map(\.size), [pane, pane])
    XCTAssertEqual(engine.sessions.last?.view.frame.size, pane)
  }

  private func makeApplet(
    history: ReplHistory = ReplHistory(), host appletHost: RecordingHost? = nil
  ) -> ReplApplet {
    let applet = ReplApplet(
      engine: engine, services: services, history: history,
      directories: .testing(home: "/synthetic/home"))

    applet.host = appletHost
    applet.start(origin: .user)
    applets.append(applet)

    return applet
  }

  /// Plays the helper for the session's launch: connects to the address it names, presents the
  /// token it carries, and reads the history the app sends back.
  private func attach(_ session: ReplFakeSession) async throws -> (
    peer: FramedSocket, history: [String]
  ) {
    let launch = session.launch
    let address = try XCTUnwrap(launch.program?.last)
    let hex = try XCTUnwrap(launch.environment[ScriptProtocol.replTokenVariable])
    let token = try XCTUnwrap(Self.decode(hex))

    // Every helper this plays is the test process, and the app lets a process attach once. A
    // real restart starts another process.
    host.processSessions = [:]

    for extra in extraHosts { extra.host.processSessions = [:] }

    let peer = try Self.connect(address)

    try peer.send(ScriptHelperMessage.hello(version: ScriptProtocol.version).frame())
    _ = try peer.readFrame(limit: ScriptAppMessage.bodyLimit(type:))
    try peer.send(ScriptHelperMessage.attach(token: token).frame())

    // The host answers on the main actor, so the reads run off it.
    let lines = try await Task.detached {
      var lines: [String] = []

      while true {
        let frame = try peer.readFrame(limit: ScriptAppMessage.bodyLimit(type:))

        guard
          case .history(let more, let final) = try ScriptAppMessage.decode(
            type: frame.type, body: frame.body)
        else { throw WireError.badValue("not a history") }

        lines += more

        if final { return lines }
      }
    }.value

    peers.append(peer)

    return (peer, lines)
  }

  private static func connect(_ address: String) throws -> FramedSocket {
    let socket = try UnixSocket.connect(path: address)
    var timeout = timeval(tv_sec: 10, tv_usec: 0)

    _ = setsockopt(
      socket.rawDescriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout,
      socklen_t(MemoryLayout<timeval>.size))

    return socket
  }

  private static func decode(_ hex: String) -> Data? {
    var data = Data()
    var index = hex.startIndex

    while index < hex.endIndex {
      let next = hex.index(index, offsetBy: 2)

      guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }

      data.append(byte)
      index = next
    }

    return data
  }

  private func waitUntil(
    timeout: Duration = .seconds(20), _ condition: @MainActor () -> Bool
  ) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout

    while clock.now < deadline {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(20))
    }

    return condition()
  }

  // MARK: Capture

  private func hostInWindow(_ applet: ReplApplet) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.contentView = applet.view
    addTeardownBlock { window.close() }
    applet.view.layoutSubtreeIfNeeded()
  }

  private func solidFrame(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> TerminalFrame {
    let context = CGContext(
      data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

    context.setFillColor(
      red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))

    return TerminalFrame(image: context.makeImage()!)
  }

  /// Catches a REPL that draws its terminal blank, or one whose tab and pane differ. The REPL has
  /// one tab that is the whole pane. Both targets ask the session for its frame and put it where the
  /// terminal sits, over the pane's view.
  func testTheReplCapturesItsTerminalAsOneImageForTabAndPane() throws {
    let applet = makeApplet()
    let session = try XCTUnwrap(engine.sessions.first)

    hostInWindow(applet)
    session.frameResult = .success(solidFrame(255, 0, 0))

    let tab = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .tab, scale: 2))).get()
    let pane = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .pane, scale: 2))).get()

    XCTAssertEqual(session.frameRequests, 2)
    XCTAssertEqual(tab.image.width, 800)
    XCTAssertEqual(tab.image.height, 600)
    XCTAssertEqual(
      CapturePixels(tab.image).differences(from: CapturePixels(pane.image)), 0,
      "the tab and the pane are one image")
    XCTAssertTrue(CapturePixels(pane.image).isNear(400, 300, [255, 0, 0], tolerance: 3))
  }

  /// Catches a REPL that refuses its own pane to a program, or accepts a tab it does not have. It
  /// counts as one tab for every caller, with or without a source tab, and a tab ID that is not its
  /// own has no content.
  func testTheReplIsOneTabForEveryCaller() throws {
    let applet = makeApplet()
    let session = try XCTUnwrap(engine.sessions.first)

    hostInWindow(applet)
    session.frameResult = .success(solidFrame(255, 0, 0))

    let tab = applet.publishedTabs.first.id
    let external = CaptureCaller(identity: AppletCaller(grant: "connection 9"))
    let inside = CaptureCaller(identity: AppletCaller(grant: "connection 9"), sourceTab: tab)

    XCTAssertEqual(applet.tabScope(of: external), [tab])
    XCTAssertEqual(applet.tabScope(of: .user), [tab])

    for caller in [external, inside] {
      XCTAssertNotNil(
        try captureNow(applet, CaptureRequest(target: .pane, caller: caller, scale: 2))?.get())
    }

    let foreign = CaptureRequest(target: .tab, tab: .make(), scale: 2)

    XCTAssertEqual(captureNow(applet, foreign)?.errorValue?.reason, .unknownTab)
  }

  /// Catches a failure that the REPL reports as a blank image, and a capture that asks libghostty
  /// for a frame it has no session to draw. A session with no size is `no-content`. A REPL with no
  /// helper shows its message, and the capture shows it too.
  func testTheReplReportsAFrameFailureAndCapturesTheMessageWithNoHelper() throws {
    let applet = makeApplet()
    let session = try XCTUnwrap(engine.sessions.first)

    hostInWindow(applet)
    session.frameResult = .failure(.empty)

    XCTAssertEqual(
      captureNow(applet, CaptureRequest(target: .tab, scale: 2))?.errorValue?.reason, .noContent)

    let ended = ReplApplet(
      engine: engine,
      services: ReplServices(helper: { nil }, openChannel: { _ in .refused(.scriptingOff) }),
      directories: .testing(home: "/synthetic/home"))

    applets.append(ended)
    ended.start(origin: .user)
    hostInWindow(ended)

    let before = session.frameRequests
    let image = try XCTUnwrap(captureNow(ended, CaptureRequest(target: .pane, scale: 2))).get()

    XCTAssertEqual(image.image.width, 800)
    XCTAssertEqual(engine.sessions.count, 1, "no session started for the ended pane")
    XCTAssertEqual(session.frameRequests, before)
  }

  // MARK: Suspension

  private func controlKey(_ letter: String, repeating: Bool = false) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.control], timestamp: 0,
        windowNumber: 0, context: nil,
        characters: letter == "z" ? "\u{1a}" : "\u{03}", charactersIgnoringModifiers: letter,
        isARepeat: repeating, keyCode: letter == "z" ? 6 : 8))
  }

  /// Catches a Ctrl-Z that reaches the terminal, which would send the helper a stray byte on
  /// resume, and a held key's repeat that does. The pane takes the key and the repeat before the
  /// terminal sees either, and a Ctrl-C still goes through to the terminal as it does today.
  func testCtrlZNeverReachesTheTerminalNeitherDoesItsRepeat() async throws {
    let applet = makeApplet()
    let session = try XCTUnwrap(engine.sessions.first)
    let terminal = try XCTUnwrap(session.view as? ReplKeyRecordingView)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.contentView = applet.view
    addTeardownBlock { window.close() }

    XCTAssertTrue(window.makeFirstResponder(terminal))

    XCTAssertTrue(applet.view.performKeyEquivalent(with: try controlKey("z")))
    XCTAssertTrue(applet.view.performKeyEquivalent(with: try controlKey("z", repeating: true)))
    XCTAssertEqual(terminal.keyDowns, 0)

    XCTAssertFalse(
      applet.view.performKeyEquivalent(with: try controlKey("c")),
      "Ctrl-C no longer reaches the terminal")
  }

  /// Catches a pane that keeps taking input while suspended, one that hides that page code runs,
  /// and one that stays frozen after the helper runs again. The state the helper's channel reports
  /// drives the pane.
  func testASuspendedPaneTakesNoInputAndSaysPageCodeKeepsRunning() async throws {
    let applet = makeApplet()
    let session = try XCTUnwrap(engine.sessions.first)
    var stopped = SuspensionState()

    stopped.observe(stopped: true)

    XCTAssertTrue(session.acceptsInput)

    applet.suspensionChanged(stopped)

    XCTAssertFalse(session.acceptsInput, "a suspended pane still sends keys to the helper")
    XCTAssertEqual(applet.segments.map(\.text), ["Suspended"])

    let strip = try XCTUnwrap(
      applet.view.subviews.first { $0.accessibilityIdentifier() == "repl-suspended" })

    XCTAssertFalse(strip.isHidden)

    let message = try XCTUnwrap(
      strip.subviews.compactMap { $0 as? NSTextField }.first?.stringValue)

    XCTAssertTrue(message.contains(SuspensionWording.pageCodeNote), message)
    XCTAssertTrue(message.contains("Ctrl-Z"), message)

    stopped.observe(stopped: false)
    applet.suspensionChanged(stopped)

    XCTAssertTrue(session.acceptsInput)
    XCTAssertTrue(strip.isHidden)
    XCTAssertEqual(applet.segments.count, 0)
  }

  /// Catches a Ctrl-Z that signals a helper sharing the app's own process group, which would stop
  /// the app with it. The attached peer here is the test process, so the guard must refuse, the pane
  /// must say so, and it must neither claim a suspension nor stop taking input.
  func testCtrlZOnAHelperThatSharesTheAppsGroupStopsNothing() async throws {
    let recording = RecordingHost()
    let applet = makeApplet(host: recording)
    let session = try XCTUnwrap(engine.sessions.first)

    _ = try await attach(session)

    let attached = await waitUntil { applet.controllerSuspension != nil }

    XCTAssertTrue(attached)

    applet.suspendKeyPressed(isRepeat: false)

    XCTAssertEqual(applet.controllerSuspension?.canResume, false)
    XCTAssertTrue(session.acceptsInput)
    XCTAssertEqual(recording.posts.map(\.text).filter { $0.contains("cannot suspend") }.count, 1)
    XCTAssertEqual(recording.posts.first?.level, .warning, "a refused suspend was silent")
  }

  // MARK: Launch

  /// Catches a launch that carries anything beyond the token, that starts in the pane's directory
  /// instead of home, or that reaches an address other than this instance's own. The environment is
  /// the terminal's identity variables and the token.
  func testALaunchCarriesHomeTheInstanceAddressAndTheTokenOnly() throws {
    let applet = makeApplet()
    let launch = try XCTUnwrap(engine.sessions.first?.launch)

    XCTAssertEqual(launch.workingDirectory.path, "/synthetic/home")
    XCTAssertEqual(launch.fallbackDirectory.path, "/synthetic/home")
    XCTAssertEqual(
      launch.program, ["/synthetic/uniterm", "repl", "--socket", host.instanceAddress])

    let extra = Set(launch.environment.keys).subtracting(
      TerminalIdentity.environment(version: TerminalIdentity.bundleVersion).keys)

    XCTAssertEqual(extra, [ScriptProtocol.replTokenVariable])
    XCTAssertEqual(launch.environment[ScriptProtocol.replTokenVariable]?.count, 64)
    XCTAssertNil(applet.currentDirectory)
  }

  /// Catches the applet reading the trace flag itself instead of taking it from its services. The
  /// app reads it once, in `main`, from its startup snapshot, and a launch carries it only when the
  /// services say so. It cannot show that the app reads the right snapshot key.
  func testALaunchPassesTheTraceFlagOnlyWhenTheServicesAskForIt() throws {
    var traced = services
    traced.traceSigint = true

    _ = makeApplet(services: traced)
    _ = makeApplet(services: services)

    let programs = engine.sessions.compactMap { $0.launch.program }

    XCTAssertEqual(programs.count, 2)
    XCTAssertTrue(programs[0].contains("--trace-sigint"))
    XCTAssertFalse(programs[1].contains("--trace-sigint"))
  }

  /// Catches two panes sharing a token, which would let one helper take the other's pane. Each
  /// pane has its own channel, token, and session.
  func testEachPaneHasItsOwnTokenAndSession() throws {
    _ = makeApplet()
    _ = makeApplet()

    let tokens = engine.sessions.compactMap {
      $0.launch.environment[ScriptProtocol.replTokenVariable]
    }

    XCTAssertEqual(tokens.count, 2)
    XCTAssertEqual(Set(tokens).count, 2)
  }

  // MARK: Running state

  /// Catches a close that asks about a REPL sitting at its prompt. The pty reports a program with no
  /// prompt marks as always running, and the REPL must follow the helper's own report instead.
  func testAnIdlePromptIsNotRunningSomethingWhateverThePtyReports() async throws {
    let applet = makeApplet()
    let session = try XCTUnwrap(engine.sessions.first)

    XCTAssertTrue(session.isRunningSomething)
    XCTAssertFalse(applet.isRunningSomething)
    XCTAssertTrue(applet.runningLabels.isEmpty)

    let (peer, _) = try await attach(session)

    try peer.send(ScriptHelperMessage.replEvaluating(true).frame())

    let running = await waitUntil { applet.isRunningSomething }

    XCTAssertTrue(running)
    XCTAssertEqual(applet.runningLabels, ["REPL"])

    try peer.send(ScriptHelperMessage.replEvaluating(false).frame())

    let idle = await waitUntil { !applet.isRunningSomething }

    XCTAssertTrue(idle)
  }

  // MARK: History

  /// Catches a saved layout that waits on the helper, or that misses a line. The helper reports
  /// each line and then never answers anything again. The description holds every line at once.
  func testHistoryIsKeptAsLinesAreEnteredAndSavingNeverContactsTheHelper() async throws {
    let recorder = RecordingHost()
    let applet = makeApplet(host: recorder)
    let (peer, _) = try await attach(try XCTUnwrap(engine.sessions.first))

    for line in ["(+ 1 2)", "", "(def x 1)", "(def x 1)", "(print x)"] {
      try peer.send(ScriptHelperMessage.replLine(line).frame())
    }

    let kept = await waitUntil { applet.historyLines.count == 3 }

    XCTAssertTrue(kept)
    XCTAssertEqual(applet.historyLines, ["(+ 1 2)", "(def x 1)", "(print x)"])
    XCTAssertGreaterThan(recorder.changes, 0, "the window was not told the description changed")

    let saved = try ReplDescription.decode(applet.describe())

    XCTAssertEqual(saved.history, ["(+ 1 2)", "(def x 1)", "(print x)"])
  }

  // MARK: Clipboard questions

  /// Catches a controlled REPL's clipboard question with no scope. Each request then asks on its
  /// own, so a denial never holds and one program can fill the Pending Requests panel. Requests
  /// of one kind under one control generation share a scope, and another kind or generation
  /// gets another.
  func testControlledClipboardQuestionsShareAScopePerKindAndGeneration() async throws {
    let recorder = RecordingHost()
    let applet = makeApplet(host: recorder)
    let session = try XCTUnwrap(engine.sessions.first)

    applet.controlDidChange(PaneControl(access: .remoteControlled, driver: .none, generation: 5))

    let ask: (TerminalClipboardRequest.Kind) -> Void = { kind in
      session.onEvent?(
        .clipboardRequest(
          TerminalClipboardRequest(kind: kind, text: "synthetic", offersSession: true) { _ in }))
    }

    ask(.read)
    ask(.read)
    ask(.write)

    _ = await waitUntil(timeout: .seconds(5)) { recorder.permissions.count == 3 }

    applet.controlDidChange(PaneControl(access: .remoteControlled, driver: .none, generation: 6))
    ask(.read)

    _ = await waitUntil(timeout: .seconds(5)) { recorder.permissions.count == 4 }

    let scopes = recorder.permissions.map(\.scope)

    guard scopes.count == 4 else { return XCTFail("asked \(scopes.count) questions, not 4") }

    XCTAssertNotNil(scopes[0], "a controlled question has no scope")
    XCTAssertEqual(scopes[0], scopes[1], "two reads in one generation asked apart")
    XCTAssertNotEqual(scopes[0], scopes[2], "a read and a write share a denial")
    XCTAssertNotEqual(scopes[0], scopes[3], "a denial outlived its control generation")
  }

  // MARK: Helper death

  /// Catches a pane that stays open after its helper ends by itself, as with Ctrl-D or
  /// `(os/exit 0)`. The connection closes with no reason, and the pane asks to close, the way a
  /// shell's pane does. It shows no ended message on the way.
  func testAHelperThatEndsByItselfClosesThePane() async throws {
    let recorder = RecordingHost()
    let applet = makeApplet(host: recorder)
    let (peer, _) = try await attach(try XCTUnwrap(engine.sessions.first))

    peer.shutdownAndClose()

    let closed = await waitUntil { recorder.exited }

    XCTAssertTrue(closed, "the pane stayed with \(String(describing: applet.endedMessage))")
    XCTAssertNil(applet.endedMessage)
  }

  /// Catches the same, when the pty's exit reaches the pane before the connection closes. The
  /// pane waits for the connection to say whether a reason follows, and none does.
  func testAPtyExitThenAConnectionClosedWithNoReasonClosesThePane() async throws {
    let recorder = RecordingHost()
    let applet = makeApplet(host: recorder)
    let session = try XCTUnwrap(engine.sessions.first)
    let (peer, _) = try await attach(session)

    session.onEvent?(.exited)

    XCTAssertNil(applet.endedMessage, "the pane showed a message before the reason could arrive")
    XCTAssertFalse(recorder.exited)

    peer.shutdownAndClose()

    let closed = await waitUntil { recorder.exited }

    XCTAssertTrue(closed, "the pane stayed with \(String(describing: applet.endedMessage))")
  }

  /// Catches a pane that closes when uniterm itself ends its helper, one that loses its history,
  /// and one that restarts on its own. The memory cap is one such end. The pane stays open with
  /// the reason, restarts only when the user asks, and the new helper is sent the history.
  func testWhenUnitermEndsTheHelperThePaneStaysAndRestartKeepsTheHistory() async throws {
    let recorder = RecordingHost()
    let services = try makeLimitedHost(knobs: Knobs(), budget: 1 << 40)
    let applet = makeApplet(services: services, host: recorder)
    let first = try XCTUnwrap(engine.sessions.first)
    let (peer, _) = try await attach(first)

    try peer.send(ScriptHelperMessage.replLine("(+ 1 2)").frame())

    let kept = await waitUntil { applet.historyLines == ["(+ 1 2)"] }

    XCTAssertTrue(kept)

    try peer.send(ScriptHelperMessage.memoryLimit.frame())
    peer.shutdownAndClose()

    let ended = await waitUntil { applet.endedMessage != nil }

    XCTAssertTrue(ended)
    XCTAssertFalse(recorder.exited, "the pane asked to close when uniterm ended its helper")
    XCTAssertEqual(applet.segments.first?.text, "Ended")

    first.onEvent?(.exited)

    XCTAssertFalse(recorder.exited, "the pty's later exit closed the pane")

    // The only path that starts a helper is `restart`, and it is synchronous. A turn of the main
    // actor is enough for a restart that something scheduled.
    await Task.yield()

    XCTAssertEqual(engine.sessions.count, 1, "the REPL restarted without the user")
    XCTAssertEqual(applet.historyLines, ["(+ 1 2)"])

    applet.restart()

    XCTAssertEqual(engine.sessions.count, 2)
    XCTAssertTrue(first.closed)
    XCTAssertNil(applet.endedMessage)

    let (_, history) = try await attach(engine.sessions[1])

    XCTAssertEqual(history, ["(+ 1 2)"])
    XCTAssertNotEqual(
      first.launch.environment[ScriptProtocol.replTokenVariable],
      engine.sessions[1].launch.environment[ScriptProtocol.replTokenVariable])
  }

  /// Catches a pane that closes when the session itself exits, the path a helper that dies before
  /// it connects takes. The message is shown and the history stays.
  func testASessionThatExitsLeavesTheMessageAndNoAutomaticRestart() async throws {
    let recorder = RecordingHost()
    let applet = makeApplet(history: ReplHistory(restoring: ["(+ 1 2)"]), host: recorder)
    let session = try XCTUnwrap(engine.sessions.first)

    session.onEvent?(.exited)

    XCTAssertEqual(applet.endedMessage, "The REPL ended.")
    XCTAssertFalse(recorder.exited)
    XCTAssertEqual(applet.historyLines, ["(+ 1 2)"])
    XCTAssertFalse(session.closed, "the helper's last output must stay on screen")

    await Task.yield()

    XCTAssertEqual(engine.sessions.count, 1)

    applet.restart()

    XCTAssertEqual(engine.sessions.count, 2)
    XCTAssertTrue(session.closed)
  }

  /// Catches a restart that tears down a REPL that is running.
  func testRestartDoesNothingWhileTheHelperRuns() {
    let applet = makeApplet()

    applet.restart()

    XCTAssertEqual(engine.sessions.count, 1)
    XCTAssertFalse(engine.sessions[0].closed)
  }

  /// Catches a pane that has nothing to say when scripting is off or the helper is missing. Each
  /// is a message with a restart, and nothing crashes.
  func testAMissingHelperOrNoScriptingIsAMessageWithARestart() {
    let missing = ReplApplet(
      engine: engine,
      services: ReplServices(helper: { nil }, openChannel: { _ in .refused(.scriptingOff) }),
      directories: .testing(home: "/synthetic/home"))

    missing.start(origin: .user)
    applets.append(missing)

    XCTAssertTrue(
      missing.endedMessage?.contains("missing") == true,
      "\(String(describing: missing.endedMessage))")

    let off = ReplApplet(
      engine: engine,
      services: ReplServices(
        helper: { URL(fileURLWithPath: "/synthetic/uniterm") },
        openChannel: { _ in .refused(.scriptingOff) }),
      directories: .testing(home: "/synthetic/home"))

    off.start(origin: .user)
    applets.append(off)

    XCTAssertTrue(off.endedMessage?.contains("Scripting is not running") == true)
    XCTAssertTrue(engine.sessions.isEmpty)
  }

  /// Catches a close that leaves the helper alive. Closing the pane closes the session and the
  /// connection, and a helper still there after the delay is killed.
  func testClosingThePaneEndsTheHelper() async throws {
    let applet = makeApplet()
    let session = try XCTUnwrap(engine.sessions.first)
    let (peer, _) = try await attach(session)

    applet.close()

    XCTAssertTrue(session.closed)
    XCTAssertThrowsError(try peer.readFrame(limit: ScriptAppMessage.bodyLimit(type:))) {
      XCTAssertEqual($0 as? WireError, .closed)
    }

    let reaped = await waitUntil { self.killed.all == [getpid()] }

    XCTAssertTrue(reaped)
  }

  // MARK: Inspection

  /// Catches a pane that publishes nothing the panel shows nowhere else: the helper's phase, its
  /// process, and what it was started with. The values change with the helper, and the history is
  /// published as its size. A tab ID answers nothing, and two reads of an unchanged pane are equal.
  func testTheReplPublishesItsPhaseHelperProcessAndCapabilities() async throws {
    let recorder = RecordingHost()
    let applet = makeApplet(host: recorder)
    let first = try XCTUnwrap(engine.sessions.first)

    defer { withExtendedLifetime(recorder) {} }

    func fields() -> [String: AppletInspectionField.Value] {
      var found: [String: AppletInspectionField.Value] = [:]

      for section in applet.inspectionSections() {
        for field in section.fields { found[field.id] = field.value }
      }

      return found
    }

    XCTAssertEqual(fields()["phase"], .text("running"))
    XCTAssertEqual(fields()["pid"], AppletInspectionField.Value.none)
    XCTAssertEqual(fields()["capabilities"], .json(.array([])))
    XCTAssertEqual(fields()["evaluating"], .flag(false))
    XCTAssertEqual(applet.inspectionSections(), applet.inspectionSections())

    first.onEvent?(
      .processStarted(
        TerminalProcessIdentity(pid: 4321, started: 8_000_002, sessionGeneration: 1)))

    XCTAssertEqual(fields()["pid"], .text("4321"))
    XCTAssertEqual(fields()["started"], .text("8000002"))

    applet.restart(withCapabilities: ["net", "fs-read"])

    XCTAssertEqual(
      fields()["capabilities"], .json(.array([.string("fs-read"), .string("net")])))

    XCTAssertEqual(applet.inspectionSections(of: applet.publishedTabs.selected), [])
    XCTAssertEqual(applet.inspectionSections(of: AppletTabID(epoch: 0, serial: 0)), [])
  }

  // MARK: Capabilities

  /// Catches a capability restart that widens the running helper, keeps its channel, or leaks the
  /// chosen capabilities past that one helper. The restart ends the old helper's session and
  /// connection, and starts a fresh helper on a new token with exactly the chosen flags. Nothing is
  /// saved, and the next restart and a restored pane start with none.
  func testACapabilityRestartStartsAFreshHelperWithOnlyTheChosenCapabilities() async throws {
    let recorder = RecordingHost()
    let applet = makeApplet(host: recorder)
    let first = try XCTUnwrap(engine.sessions.first)
    let (oldPeer, _) = try await attach(first)
    let login = TerminalProcessIdentity(
      pid: getpid(), started: testRoot.started, sessionGeneration: 1)

    first.onEvent?(.processStarted(login))
    XCTAssertEqual(applet.helperCapabilities, [])

    applet.restart(withCapabilities: ["fs-read", "net"])

    XCTAssertTrue(first.closed)
    XCTAssertEqual(
      recorder.endedSessions.map(\.pid), [getpid()], "the old helper's session never ended")
    XCTAssertThrowsError(try oldPeer.readFrame(limit: ScriptAppMessage.bodyLimit(type:))) {
      XCTAssertEqual($0 as? WireError, .closed)
    }

    XCTAssertEqual(engine.sessions.count, 2)

    let second = engine.sessions[1].launch

    XCTAssertEqual(
      second.program,
      [
        "/synthetic/uniterm", "repl", "--allow", "fs-read", "--allow", "net", "--socket",
        host.instanceAddress,
      ])
    XCTAssertNotEqual(
      second.environment[ScriptProtocol.replTokenVariable],
      first.launch.environment[ScriptProtocol.replTokenVariable])
    XCTAssertEqual(applet.helperCapabilities, ["fs-read", "net"])

    _ = try await attach(engine.sessions[1])

    let saved = applet.describe()

    XCTAssertEqual(try ReplDescription.decode(saved).history, [])
    XCTAssertFalse(String(describing: saved.payload).contains("fs-read"))

    applet.restart(withCapabilities: [])

    XCTAssertFalse(try XCTUnwrap(engine.sessions.last?.launch.program).contains("--allow"))
    XCTAssertEqual(applet.helperCapabilities, [])

    let restored = try ReplApplet(
      engine: engine, services: services, restoring: saved,
      directories: .testing(home: "/synthetic/home"))

    applets.append(restored)
    restored.start(origin: .restore)

    XCTAssertFalse(try XCTUnwrap(engine.sessions.last?.launch.program).contains("--allow"))
  }

  private var testRoot: ProcessIdentity { TestSessionRoot.identity }

  // MARK: Restore

  /// Catches a restore that runs a saved line, or carries the history anywhere but the channel. A
  /// restored pane starts a fresh helper. The history reaches it only as text to recall, after the
  /// token binds, and nothing in the launch holds it.
  func testARestoredPaneStartsAFreshHelperAndSendsTheHistoryOnlyOverTheChannel() async throws {
    let saved = try ReplDescription(history: ["(spit \"/tmp/x\" \"y\")", "(os/exit 1)"])
      .appletDescription()
    let applet = try ReplApplet(
      engine: engine, services: services, restoring: saved,
      directories: .testing(home: "/synthetic/home"))

    applets.append(applet)
    applet.start(origin: .restore)

    let session = try XCTUnwrap(engine.sessions.first)
    let launch = session.launch
    let carried = (launch.program ?? []) + Array(launch.environment.values)

    XCTAssertFalse(carried.contains { $0.contains("spit") || $0.contains("os/exit") })

    let (_, history) = try await attach(session)

    XCTAssertEqual(history, ["(spit \"/tmp/x\" \"y\")", "(os/exit 1)"])
  }

  /// Catches a description from a newer build restoring as a REPL, and one that is not a REPL.
  func testARestoreRefusesADescriptionItCannotRead() {
    let newer = AppletDescription(type: "repl", version: 99, payload: .null)

    XCTAssertThrowsError(
      try ReplApplet(
        engine: engine, services: services, restoring: newer, directories: .testing()))
  }

  // MARK: Window

  private func makeWindows() throws -> (WindowSet, MainWindowController) {
    let store = SettingsStore(defaults: testDefaults.defaults)
    let appearance = AppearanceController(store: store)
    let services = services
    let engine = engine!

    let set = WindowSet(
      makeController: { [weak self] identifier, directory in
        let controller = try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingIn: directory,
          appletTypes: [ReplApplet.typeDeclaration],
          restorers: .testing { description in
            try ReplApplet(
              engine: engine, services: services, restoring: description,
              directories: .testing(home: "/synthetic/home"))
          },
          directories: .testing(),
          makeApplet: { _, _ in
            let applet = ReplApplet(
              engine: engine, services: services, directories: .testing(home: "/synthetic/home"))
            self?.applets.append(applet)

            return applet
          })

        controller.confirmer = { _, _ in
          self?.asked += 1

          return false
        }

        return controller
      })

    windows = set

    let controller = try set.open()
    controller.window?.contentView?.layoutSubtreeIfNeeded()

    return (set, controller)
  }

  private var asked = 0

  /// Catches a window that starts a pane before it lays it out. The terminal would then start on a
  /// grid of the engine's choice. The window's first pane and a split each start at the size their
  /// view has afterward, and at the window's own scale.
  func testAWindowStartsEachPaneAtItsLaidOutSize() throws {
    let (_, controller) = try makeWindows()
    let scale = try XCTUnwrap(controller.window).backingScaleFactor

    let first = try XCTUnwrap(engine.sessions.first)
    XCTAssertFalse(engine.areas[0].isEmpty)
    XCTAssertEqual(engine.areas[0], TerminalArea(size: first.view.frame.size, scale: scale))

    _ = try XCTUnwrap(controller.openPane(.repl, axis: .row, from: controller.focusedPane))

    XCTAssertEqual(engine.sessions.count, 2)
    let second = try XCTUnwrap(engine.sessions.last)
    XCTAssertFalse(engine.areas[1].isEmpty)
    XCTAssertLessThan(engine.areas[1].size.width, engine.areas[0].size.width)
    XCTAssertEqual(engine.areas[1], TerminalArea(size: second.view.frame.size, scale: scale))
  }

  /// Catches a script that can type into a REPL. The refusal is the property the REPL declares,
  /// proved against a real REPL applet in a real window set, and nothing is written. The script
  /// acts for the REPL pane itself, which the user made remote-controlled, so only the input
  /// rule can refuse it.
  func testAScriptsSendToARealReplPaneIsRefused() async throws {
    let (set, controller) = try makeWindows()
    let pane = try XCTUnwrap(controller.openPane(.repl, axis: .row, from: controller.focusedPane))
    let reference = ScriptPaneReference(window: controller.scriptWindowID, pane: pane.rawValue)
    let scripting = WindowScripting(windows: set, directories: .testing())

    controller.enableRemoteControl(pane)

    let caller = ScriptCaller(connection: 1, window: controller.scriptWindowID, pane: pane)

    XCTAssertTrue(controller.paneArea.applet(for: pane) is ReplApplet)
    XCTAssertTrue((controller.paneArea.applet(for: pane) as Any) is any InputOwning)

    do {
      _ = try scripting.prepareSend(
        to: .place(set.placeIdentities.pane(pane, in: reference.window)), caller: caller)
      XCTFail("a send to a REPL pane was prepared")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .refused)
      XCTAssertTrue(error.text.contains("owns this pane's input"), error.text)
    }
  }

  /// Catches a close that asks about an idle REPL, and an undo that loses the history. The pane
  /// closes with no question. Undo reopens it from its description, with a fresh helper that is
  /// sent the history. A REPL evaluating a form does ask, and the user's refusal keeps it open.
  func testClosingAnIdleReplDoesNotAskAndUndoBringsTheHistoryBack() async throws {
    let (_, controller) = try makeWindows()
    let pane = try XCTUnwrap(controller.openPane(.repl, axis: .row, from: controller.focusedPane))
    let applet = try XCTUnwrap(controller.paneArea.applet(for: pane) as? ReplApplet)
    let session = try XCTUnwrap(engine.sessions.last)
    let (peer, _) = try await attach(session)

    try peer.send(ScriptHelperMessage.replLine("(+ 1 2)").frame())

    let kept = await waitUntil { applet.historyLines == ["(+ 1 2)"] }

    XCTAssertTrue(kept)

    controller.dispatch(.close)

    XCTAssertEqual(asked, 0, "closing an idle REPL asked")
    XCTAssertFalse(controller.paneIDs.contains(pane))
    XCTAssertTrue(session.closed)

    await controller.reopenClosed()

    let reopened = try XCTUnwrap(
      controller.paneArea.applet(for: controller.focusedPane) as? ReplApplet)

    XCTAssertEqual(reopened.historyLines, ["(+ 1 2)"])

    let fresh = try XCTUnwrap(engine.sessions.last)

    XCTAssertTrue(fresh !== session)

    let (again, history) = try await attach(fresh)

    XCTAssertEqual(history, ["(+ 1 2)"])

    try again.send(ScriptHelperMessage.replEvaluating(true).frame())

    let running = await waitUntil { reopened.isRunningSomething }

    XCTAssertTrue(running)

    controller.dispatch(.close)
    await controller.pendingGuard?.value

    XCTAssertEqual(asked, 1, "closing a REPL that evaluates did not ask")
    XCTAssertTrue(controller.paneIDs.count == 2, "the user refused, so the pane stays")
  }
}

final class Killed: @unchecked Sendable {
  private let lock = NSLock()
  private var pids: [pid_t] = []

  func add(_ pid: pid_t) {
    lock.lock()
    pids.append(pid)
    lock.unlock()
  }

  var all: [pid_t] {
    lock.lock()
    defer { lock.unlock() }

    return pids
  }
}

// MARK: Limits

/// A footprint and a clock a test sets by hand.
private final class Knobs: @unchecked Sendable {
  private let lock = NSLock()
  private var storedFootprint = 0
  private var storedNow = ContinuousClock.Instant.now

  var footprint: Int {
    get { lock.withLock { storedFootprint } }
    set { lock.withLock { storedFootprint = newValue } }
  }

  var now: ContinuousClock.Instant { lock.withLock { storedNow } }

  func advance(by amount: Duration) {
    lock.withLock { storedNow = storedNow + amount }
  }
}

extension ReplAppletTests {
  /// A host with a small budget and a hand-set footprint, whose timer never fires.
  private func makeLimitedHost(knobs: Knobs, budget: Int) throws -> ReplServices {
    let local = FileManager.default.temporaryDirectory
      .appendingPathComponent("ut-\(UUID().uuidString.prefix(8))", isDirectory: true)

    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)

    let killed = killed
    let limited = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: local),
      issueProducer: { _ in .noWindow },
      reaper: ProcessReaper(
        delay: .milliseconds(20), isRunning: { _ in true }, kill: { killed.add($0.pid) }),
      replLimits: ReplLimits(
        helperCap: 1 << 30, killMargin: 1 << 28, budget: budget, sampleInterval: .seconds(3600),
        pongGrace: .seconds(3600)),
      replProbes: ReplProbes(footprint: { _ in knobs.footprint }, now: { knobs.now }))

    limited.start()

    TestSessionRoot.record(in: limited)

    extraHosts.append((limited, local))

    return ReplServices(
      helper: { URL(fileURLWithPath: "/synthetic/uniterm") },
      openChannel: { [limited] history in
        let opening = limited.admitRepl(history: history)

        if case .channel(let channel) = opening {
          TestSessionRoot.set(on: channel)
        }

        return opening
      })
  }

  private func makeApplet(services: ReplServices, host recorder: RecordingHost? = nil) -> ReplApplet
  {
    let applet = ReplApplet(
      engine: engine, services: services, directories: .testing(home: "/synthetic/home"))

    applet.host = recorder
    applet.start(origin: .user)
    applets.append(applet)

    return applet
  }

  /// Catches a new REPL that starts while the others hold more than the budget, a pane that gives
  /// no reason, a retry that runs on its own, a warning that repeats, and a running REPL that is
  /// ended for the total. The refused pane says why and offers Restart. The history holds one
  /// warning. A restored pane over the budget never retries, and the REPL that runs is untouched.
  func testANewReplOverTheBudgetSaysWhyOffersARetryAndWarnsOnce() async throws {
    let knobs = Knobs()
    let services = try makeLimitedHost(knobs: knobs, budget: 1000)
    let recorder = RecordingHost()

    let running = makeApplet(services: services)
    let session = try XCTUnwrap(engine.sessions.first)
    let (_, _) = try await attach(session)
    let local = try XCTUnwrap(extraHosts.last?.host)

    knobs.footprint = 5000

    await local.sampleRepls()

    let refused = makeApplet(services: services, host: recorder)

    XCTAssertEqual(engine.sessions.count, 1, "a REPL started over the budget")

    let message = try XCTUnwrap(refused.endedMessage)

    XCTAssertTrue(message.contains("did not start"), message)
    XCTAssertTrue(message.contains("Restart"), message)
    XCTAssertEqual(recorder.sent.count, 1)
    XCTAssertEqual(recorder.sent.first?.level, .warning)

    refused.restart()

    XCTAssertEqual(engine.sessions.count, 1, "a retry started a REPL while still over")
    XCTAssertEqual(recorder.sent.count, 1, "the warning repeated")
    XCTAssertNil(running.endedMessage, "a running REPL was ended for the total")
    XCTAssertEqual(killed.all, [])

    knobs.footprint = 10

    await local.sampleRepls()

    refused.restart()

    XCTAssertEqual(engine.sessions.count, 2)
    XCTAssertNil(refused.endedMessage)
  }

  /// Catches a warning for every refused pane. Three panes are refused in one episode, and the
  /// history holds one warning. Once the total is back under the budget the episode is over, and
  /// a pane refused in a later one warns again.
  func testSeveralPanesRefusedInOneEpisodeGiveOneWarning() async throws {
    let knobs = Knobs()
    let services = try makeLimitedHost(knobs: knobs, budget: 1000)
    let recorder = RecordingHost()

    _ = makeApplet(services: services)

    let (_, _) = try await attach(try XCTUnwrap(engine.sessions.first))
    let local = try XCTUnwrap(extraHosts.last?.host)

    knobs.footprint = 5000

    let refused = (0..<3).map { _ in makeApplet(services: services, host: recorder) }

    XCTAssertTrue(refused.allSatisfy { $0.endedMessage != nil })
    XCTAssertEqual(recorder.sent.count, 1)

    knobs.footprint = 10

    await local.sampleRepls()

    knobs.footprint = 5000

    _ = makeApplet(services: services, host: recorder)

    XCTAssertEqual(recorder.sent.count, 2, "a new episode did not warn")
  }

  /// Catches a restored pane that retries a refused start by itself. The pane starts once, is
  /// refused, and stays refused with no timer behind it, however long it waits.
  func testARestoredPaneOverTheBudgetNeverRetriesOnItsOwn() async throws {
    let knobs = Knobs()
    let services = try makeLimitedHost(knobs: knobs, budget: 1000)

    _ = makeApplet(services: services)

    let (_, _) = try await attach(try XCTUnwrap(engine.sessions.first))
    let local = try XCTUnwrap(extraHosts.last?.host)

    knobs.footprint = 5000

    await local.sampleRepls()

    let description = try ReplDescription(history: ["(+ 1 2)"]).appletDescription()
    let restored = try ReplApplet(
      engine: engine, services: services, restoring: description,
      directories: .testing(home: "/synthetic/home"))

    restored.start(origin: .restore)
    applets.append(restored)

    XCTAssertNotNil(restored.endedMessage)

    knobs.footprint = 10

    await local.sampleRepls()
    await Task.yield()

    XCTAssertEqual(engine.sessions.count, 1, "a restored pane retried on its own")
    XCTAssertEqual(restored.historyLines, ["(+ 1 2)"])
  }

  /// Catches a Ctrl-C key that is read wrongly. Only Control and C, as a fresh press, counts.
  func testOnlyAFreshControlCPressIsTheInterruptKey() throws {
    func event(
      _ characters: String, _ flags: NSEvent.ModifierFlags, repeating: Bool = false
    ) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: repeating, keyCode: 8))
    }

    XCTAssertTrue(ReplApplet.isInterruptKey(try event("c", .control)))
    XCTAssertFalse(ReplApplet.isInterruptKey(try event("c", [])))
    XCTAssertFalse(ReplApplet.isInterruptKey(try event("c", [.control, .shift])))
    XCTAssertFalse(ReplApplet.isInterruptKey(try event("c", [.control, .command])))
    XCTAssertFalse(ReplApplet.isInterruptKey(try event("c", [.control, .option])))
    XCTAssertFalse(ReplApplet.isInterruptKey(try event("d", .control)))
    XCTAssertFalse(ReplApplet.isInterruptKey(try event("c", .control, repeating: true)))
  }

  /// Catches a Ctrl-C in the pane that never reaches the helper over the control channel. The
  /// first press while a form runs sends the stop request, and a press with nothing running sends
  /// none. A second press after the gap, with the form still running, ends the helper and the pane
  /// says why, keeps its history, and offers Restart.
  func testCtrlCInThePaneSendsAStopAndASecondEndsAStuckHelper() async throws {
    let knobs = Knobs()
    let services = try makeLimitedHost(knobs: knobs, budget: 1 << 40)
    let applet = makeApplet(services: services)
    let (peer, _) = try await attach(try XCTUnwrap(engine.sessions.first))

    try peer.send(ScriptHelperMessage.replLine("(while true)").frame())
    try peer.send(ScriptHelperMessage.replEvaluating(false).frame())

    let recorded = await waitUntil { applet.historyLines == ["(while true)"] }

    XCTAssertTrue(recorded)

    applet.interruptKeyPressed()

    let idleFrames = await Task.detached {
      var timeout = timeval(tv_sec: 0, tv_usec: 300_000)

      _ = setsockopt(
        peer.rawDescriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout,
        socklen_t(MemoryLayout<timeval>.size))

      return (try? peer.readFrame(limit: ScriptAppMessage.bodyLimit(type:))) == nil
    }.value

    XCTAssertTrue(idleFrames, "a press with nothing running sent a message")

    try peer.send(ScriptHelperMessage.replEvaluating(true).frame())

    let running = await waitUntil { applet.isRunningSomething }

    XCTAssertTrue(running)

    applet.interruptKeyPressed()

    let stop = try await Task.detached {
      var timeout = timeval(tv_sec: 10, tv_usec: 0)

      _ = setsockopt(
        peer.rawDescriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout,
        socklen_t(MemoryLayout<timeval>.size))

      let frame = try peer.readFrame(limit: ScriptAppMessage.bodyLimit(type:))

      return try ScriptAppMessage.decode(type: frame.type, body: frame.body)
    }.value

    XCTAssertEqual(stop, .stop)
    XCTAssertNil(applet.endedMessage)

    knobs.advance(by: .seconds(1))
    applet.interruptKeyPressed()

    let message = try XCTUnwrap(applet.endedMessage)

    XCTAssertTrue(message.contains("Ctrl-C twice"), message)
    XCTAssertEqual(applet.historyLines, ["(while true)"])
    XCTAssertEqual(killed.all.first, getpid())
  }

  /// Catches a helper that ran out of memory being shown as a lost connection. The helper's notice
  /// arrives first, and the pane names the cap and offers Restart.
  func testAMemoryLimitNoticeGivesThePaneItsReason() async throws {
    let knobs = Knobs()
    let services = try makeLimitedHost(knobs: knobs, budget: 1 << 40)
    let applet = makeApplet(services: services)
    let (peer, _) = try await attach(try XCTUnwrap(engine.sessions.first))

    try peer.send(ScriptHelperMessage.memoryLimit.frame())
    peer.shutdownAndClose()

    let ended = await waitUntil { applet.endedMessage != nil }

    XCTAssertTrue(ended)

    let message = try XCTUnwrap(applet.endedMessage)

    XCTAssertTrue(message.contains("1 GiB"), message)
    XCTAssertTrue(message.contains("Restart"), message)
  }

  /// Catches the pty's exit reaching the pane before the helper's memory notice, which would drop
  /// the reason or close the pane. The pane waits, then names the cap and stays. It cannot prove
  /// the order a real helper's two reports arrive in, since the test sets the order.
  func testAMemoryLimitNoticeAfterThePtyExitedStillGivesThePaneItsReason() async throws {
    let knobs = Knobs()
    let recorder = RecordingHost()
    let services = try makeLimitedHost(knobs: knobs, budget: 1 << 40)
    let applet = makeApplet(services: services, host: recorder)
    let session = try XCTUnwrap(engine.sessions.first)
    let (peer, _) = try await attach(session)

    session.onEvent?(.exited)

    XCTAssertNil(applet.endedMessage, "the pane showed a message before the reason could arrive")

    try peer.send(ScriptHelperMessage.memoryLimit.frame())
    peer.shutdownAndClose()

    let named = await waitUntil { applet.endedMessage?.contains("1 GiB") == true }

    XCTAssertTrue(named, "the pane showed \(String(describing: applet.endedMessage))")
    XCTAssertTrue(try XCTUnwrap(applet.endedMessage).contains("Restart"))
    XCTAssertFalse(recorder.exited)
  }
}
