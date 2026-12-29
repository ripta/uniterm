import AppletFixtures
import AppletKit
import ControllerPackage
import Darwin
import ExecTestSupport
import Foundation
import ProcessInspection
import ProcessTestSupport
import SourceAccess
import SourceTestSupport
import StatusKit
import XCTest

@testable import ExecDriver

/// Runs a real driver process against a real hosted fixture, through the real pipes, wire, and
/// shared dispatch. The driver is a perl script with one mode for each behavior, good or bad.
///
/// These prove what crosses the process boundary: hellos, commands, events, stderr, exits, and
/// every bound. They cannot prove the window's chrome or its launch approval. The window's tests
/// prove those.
@MainActor
final class ExecDriverChannelTests: XCTestCase {
  private var center: StatusCenter!
  private var applet: SlidesFixture!
  private var dispatcher: ControlDispatcher!
  private var ended: [ExecDriverChannel.End] = []
  private var channels: [ExecDriverChannel] = []
  private var scratch: URL!

  override func setUp() async throws {
    center = StatusCenter()
    applet = SlidesFixture()
    dispatcher = ControlDispatcher()
    ended = []
    scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
      "exec-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    for channel in channels { channel.close() }

    channels = []
    try? FileManager.default.removeItem(at: scratch)
  }

  private func start(
    _ mode: String, type: String = SlidesFixture.typeID, schema: String = "0.0",
    _ rest: [String] = [],
    directory: String? = nil, keys: [String] = [], values: [String: String] = [:],
    killGrace: DispatchTimeInterval = .seconds(2), host: ExecDriverChannel.HostHandler? = nil,
    reads: ExecDriverChannel.PathOpener? = nil,
    currentReads: @escaping @MainActor () -> CommandReads = { .none },
    hosting other: (any AppletCommandHandling)? = nil
  ) throws -> ExecDriverChannel {
    let declaration = try ExecDeclaration(
      arguments: ExecTestDriver.arguments(mode, type: type, schema: schema, rest),
      directory: directory, environmentKeys: keys)
    let environment = try XCTUnwrap(ExecEnvironment.current())
    let launch = try ExecLaunch(
      declaration: declaration, environment: values, home: environment.home)

    let channel = ExecDriverChannel(
      launch: launch, environment: environment, applet: other ?? applet,
      paneIdentity: Self.paneIdentity, run: 1, budget: ExecTestBudget.source,
      dispatcher: dispatcher,
      authority: { nil },
      producer: { [weak self] _ in self?.center.issueProducer(kind: .applet, name: "driver") },
      killGrace: killGrace, host: host, reads: reads, currentReads: currentReads,
      onEnd: { [weak self] end in self?.ended.append(end) })

    channels.append(channel)
    try channel.start()

    return channel
  }

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line,
    _ condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(timeout)

    while !condition() {
      guard Date() < deadline else {
        XCTFail("timed out waiting until \(what)", file: file, line: line)
        return
      }

      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private func command(_ name: String, _ arguments: String) -> String {
    #"{"name":"\#(name)","arguments":\#(arguments)}"#
  }

  private static let paneIdentity = "p:own-pane"

  private var historyTexts: [String] { center.history.map(\.text) }

  /// Catches a fixed command line that is dropped, reordered, or run after the declaration's
  /// arguments. A verified script driver starts as the command line the descriptor fixes: the
  /// interpreter, its flags, and the script, and then only the declaration's arguments. The driver
  /// says hello only if perl was given its flag and its script before the mode.
  func testAFixedCommandComesBeforeTheDeclarationsArguments() async throws {
    let declaration = try ExecDeclaration(
      package: "/synthetic/package",
      arguments: Array(ExecTestDriver.arguments("drain", type: SlidesFixture.typeID).dropFirst(2)),
      directory: nil, environmentKeys: [])
    let environment = try XCTUnwrap(ExecEnvironment.current())
    let launch = try ExecLaunch(
      declaration: declaration, environment: [:], home: environment.home)

    XCTAssertEqual(launch.arguments.first, "drain")

    let channel = ExecDriverChannel(
      launch: launch, command: [ExecTestDriver.perl, "-w", ExecTestDriver.script],
      environment: environment, applet: applet, paneIdentity: Self.paneIdentity, run: 1,
      budget: ExecTestBudget.source,
      dispatcher: dispatcher, authority: { nil },
      producer: { [weak self] _ in self?.center.issueProducer(kind: .applet, name: "driver") },
      onEnd: { [weak self] end in self?.ended.append(end) })

    channels.append(channel)
    try channel.start()

    await waitUntil("the driver says hello") { channel.isConnected }
  }

  /// Catches a driver whose commands never reach the applet, events that never reach the driver,
  /// or a reply that never comes back. The driver answers the user's Next with a show-slide.
  func testTheDriversStdoutDrivesTheAppletAndItsStdinGetsEvents() async throws {
    let channel = try start(
      "script",
      [
        command("set-deck", #"{"titles":["One","Two","Three"]}"#),
        command("show-slide", #"{"index":1}"#),
      ])

    await waitUntil("the second slide shows") { applet.index == 1 }

    XCTAssertEqual(channel.phase, .connected)
    XCTAssertEqual(applet.titles, ["One", "Two", "Three"])

    applet.button.performClick(nil)

    await waitUntil("the driver advances") { applet.index == 2 }
    await waitUntil("the driver logs the replies and events") {
      historyTexts.contains("got reply") && historyTexts.contains("got event advance-requested")
        && historyTexts.contains("got event slide-shown")
    }
  }

  /// Catches a hello that leaves out the driver's pane identity, which leaves a driver with no way
  /// to name its own pane. The driver logs what the hello carried and then commands its pane by
  /// it, so the identity the channel sent is the one it accepts.
  func testTheHelloCarriesThePaneIdentityTheDriverCommandsItsPaneBy() async throws {
    _ = try start("script", [command("set-deck", #"{"titles":["One"]}"#)])

    await waitUntil("the deck shows") { applet.titles == ["One"] }
  }

  /// Catches a command to the driver's own pane that names another applet or schema version than
  /// the driver's hello did. It is refused by name, and the applet is left alone.
  func testAnOwnPaneCommandThatDiffersFromTheHelloIsRefusedByName() async throws {
    let wrongApplet =
      #"{"type":"command","pane-id":"@own","applet":"fixture-notes","schema":[0,0],"name":"set-deck","arguments":{"titles":["no"]}}"#
    let wrongSchema =
      #"{"type":"command","pane-id":"@own","applet":"\#(SlidesFixture.typeID)","schema":[0,1],"name":"set-deck","arguments":{"titles":["no"]}}"#

    _ = try start("script", [wrongApplet, wrongSchema])

    await waitUntil("both refusals reach the driver") {
      historyTexts.filter { $0 == "got error unsupported-applet" }.count == 1
        && historyTexts.filter { $0 == "got error unsupported-version" }.count == 1
    }

    XCTAssertEqual(applet.titles, [])
  }

  /// Catches a tab identity that still names a tab after it is gone, or one the driver was never
  /// given. A bare channel resolves no tab, as a window does for a tab that closed or that it never
  /// issued, so the command fails as a place that is not open and the applet is left alone.
  func testACommandNamingATabThatIsNotOpenFailsAsNotFound() async throws {
    let gone =
      #"{"type":"command","pane-id":"@own","tab-id":"t:closed","applet":"\#(SlidesFixture.typeID)","schema":[0,0],"name":"set-deck","arguments":{"titles":["no"]}}"#

    _ = try start("script", [gone])

    await waitUntil("the refusal reaches the driver") {
      historyTexts.contains("got error not-found")
    }

    XCTAssertEqual(applet.titles, [])
  }

  /// Catches a command that names a pane the driver was never given being run on its own pane.
  /// Another pane's identity goes to the window, which a bare channel does not have, so the driver
  /// gets a refusal, and its own applet is untouched.
  func testACommandToAnotherPaneNeverReachesTheDriversOwnApplet() async throws {
    let other =
      #"{"type":"command","pane-id":"p:another","applet":"\#(SlidesFixture.typeID)","schema":[0,0],"name":"set-deck","arguments":{"titles":["no"]}}"#

    _ = try start("script", [other])

    await waitUntil("the refusal reaches the driver") {
      historyTexts.contains("got error refused")
    }

    XCTAssertEqual(applet.titles, [])
  }

  /// Catches stderr that takes a turn on the status bar, that gets a level from its words, or a
  /// flood that the history keeps unbounded or that stalls the main thread.
  func testStderrIsBoundedInfoInTheHistoryOnly() async throws {
    _ = try start("stderr-flood")

    let started = Date()
    var turns = 0

    await waitUntil("the flood ends", timeout: 30) {
      turns += 1
      return historyTexts.contains("flood done")
    }

    XCTAssertGreaterThan(turns, 1, "the main thread got turns during the flood")
    XCTAssertLessThan(Date().timeIntervalSince(started), 30)
    XCTAssertNil(center.display, "stderr took a turn on the status bar")
    XCTAssertTrue(center.history.allSatisfy { $0.level == .info })
    XCTAssertLessThanOrEqual(center.history.count, StatusPolicy.standard.otherHistoryLimit)
    XCTAssertTrue(historyTexts.contains { $0.contains("did not fit and were dropped") })
  }

  /// Catches a partial stderr line that never shows. The driver writes "loading" with no newline
  /// and goes quiet while it stays connected, so only the channel's later drain can show it.
  func testAPartialStderrLineShowsOnceTheDriverGoesQuiet() async throws {
    let channel = try start("partial-stderr")

    await waitUntil("the partial line reaches the history") { historyTexts.contains("loading") }

    XCTAssertEqual(channel.phase, .connected, "the channel ended: \(ended)")
  }

  /// Catches a driver exit that goes unreported, or one reported at a level guessed from text.
  func testAnExitIsATypedWarningAndEndsTheChannel() async throws {
    let channel = try start("exit", ["3"])

    await waitUntil("the driver exits") { !ended.isEmpty }

    XCTAssertEqual(ended, [.exited(3 << 8)])
    XCTAssertEqual(channel.phase, .ended(.exited(3 << 8)))
    XCTAssertEqual(center.display?.message.level, .warning)
    XCTAssertEqual(center.display?.message.text, "The driver exited with status 3.")
  }

  /// Catches a mismatch in either direction that lets a command run: a driver that names another
  /// protocol or schema version, one that refuses the app's hello, and one that sends a command
  /// before its hello. Each driver sends a set-deck that must never land.
  func testEveryHelloMismatchEndsTheChannelWithNoCommandRun() async throws {
    let cases: [(String, String, [String], String)] = [
      ("hello-protocol", "0.0", ["1"], "exec protocol 1"),
      ("hello-protocol", "0.0", ["2"], "exec protocol 2"),
      ("hello-protocol", "0.0", ["3"], "exec protocol 3"),
      ("hello-protocol", "0.0", ["4"], "exec protocol 4"),
      (
        "hello-protocol", "0.0", ["4"], "Rebuild the driver against this uniterm, or update uniterm"
      ),
      ("stale-hello", "0.0", ["4"], "exec protocol 4"),
      ("hello-schema", "0.0", ["2.0"], "schema version 2.0"),
      ("hello-schema", "0.0", ["1.0"], "schema version 1.0"),
      ("hello-schema", "0.0", ["0.1"], "schema version 0.1"),
      ("refuse", "0.0", [], "needs exec protocol 9"),
      ("command-first", "0.0", [], "before its hello"),
      ("script", "0.0", [], "written for a fixture-chart"),
    ]

    for (mode, schema, rest, needle) in cases {
      ended = []
      applet = SlidesFixture()

      let type = mode == "script" ? ChartFixture.typeID : SlidesFixture.typeID
      _ = try start(mode, type: type, schema: schema, rest)

      await waitUntil("\(mode) ends") { !ended.isEmpty }
      try? await Task.sleep(for: .milliseconds(200))

      XCTAssertEqual(applet.titles, [], "\(mode) ran a command")
      XCTAssertTrue(
        ended.first?.description.contains(needle) == true, "\(mode): \(ended)")
      XCTAssertEqual(center.display?.message.level, .warning, mode)
    }
  }

  /// Catches a pending reply that blocks the replies behind it, or one matched to the wrong
  /// request. The driver sends a wait, a command that answers at once, and the command that ends
  /// the wait. The replies must arrive as 2, 1, 3, each under its own ID.
  func testAPendingReplyArrivesOutOfOrderUnderItsOwnID() async throws {
    let notes = NotesFixture()

    _ = try start("pending-order", type: NotesFixture.typeID, hosting: notes)

    await waitUntil("the driver reports the order") {
      historyTexts.contains("reply order: 2 1 3")
    }

    XCTAssertEqual(notes.text, "go")
  }

  /// Catches a capability refusal that reaches a driver as anything but its own code string, or one
  /// that runs the command. A driver sends a command whose capability the pane lacks and one whose
  /// capability it has, and reads each answer under its own ID. The refusal's code on the wire is
  /// `unsupported-capability`, and the command never reached the applet.
  func testADriverSeesUnsupportedCapabilityAsACodeStringUnderItsOwnID() async throws {
    let lacking = PoweredFixture(capabilities: AppletCapabilitySet([]))

    _ = try start(
      "report-codes", type: PoweredFixture.typeID, ["gated", "free"], hosting: lacking)

    await waitUntil("the driver reports both answers") {
      historyTexts.contains("answer 1: unsupported-capability")
        && historyTexts.contains("answer 2: ok")
    }

    XCTAssertEqual(lacking.performed, 1, "only the command with no capability reached the applet")
  }

  /// Catches an app that takes a driver written for a later minor, or refuses one written for an
  /// earlier minor. This tests the major and minor rule that applies from a declared-stable schema
  /// 1.0. The pane claims 1.2, so a driver at 1.1 connects.
  func testADeclaredStableSchemaTakesADriverWrittenForAnEarlierMinor() async throws {
    let notes = NotesFixture()

    notes.schemaVersion = AppletSchemaVersion(1, 2)

    let channel = try start(
      "script", type: NotesFixture.typeID, schema: "1.1",
      [command("set-notes", #"{"text":"minor"}"#)], hosting: notes)

    await waitUntil("the notes change") { notes.text == "minor" }

    XCTAssertEqual(channel.phase, .connected)
  }

  /// Catches an event or a field that a later minor added reaching a driver written for an earlier
  /// one, which could not know to ignore it. This tests the rule for a declared-stable schema. The
  /// pane claims 1.1. A driver at 1.0 gets `notes-shown`
  /// without its `empty` field, and never gets `notes-cleared`. The set-notes after the clear is the
  /// barrier, since it shows the driver kept receiving events past the dropped one.
  func testAnEventAndAFieldANewerMinorAddedNeverReachAnOlderDriver() async throws {
    let notes = NotesFixture()

    notes.schemaVersion = AppletSchemaVersion(1, 1)

    _ = try start(
      "script", type: NotesFixture.typeID, schema: "1.0",
      [
        command("set-notes", #"{"text":"abc"}"#), command("clear", "{}"),
        command("set-notes", #"{"text":"z"}"#),
      ], hosting: notes)

    await waitUntil("the last notes show") { notes.text == "z" }
    await waitUntil("the driver saw three notes events") {
      historyTexts.filter { $0 == "got event notes-shown" }.count >= 3
    }

    XCTAssertFalse(historyTexts.contains("got event notes-cleared"))
    XCTAssertTrue(historyTexts.contains(#"event data: {"length":3}"#), "\(historyTexts)")
    XCTAssertFalse(historyTexts.contains { $0.contains("empty") })
  }

  /// Proves the gate above is not a blanket drop. A driver at 1.1 gets the later minor's event and
  /// its field.
  func testADriverAtTheCurrentMinorGetsTheLaterMinorsEventAndFields() async throws {
    let notes = NotesFixture()

    notes.schemaVersion = AppletSchemaVersion(1, 1)

    _ = try start(
      "script", type: NotesFixture.typeID, schema: "1.1",
      [command("set-notes", #"{"text":"abc"}"#), command("clear", "{}")], hosting: notes)

    await waitUntil("the driver sees the cleared event and its fields") {
      historyTexts.contains("got event notes-cleared")
        && historyTexts.contains { $0.hasPrefix("event data:") && $0.contains("previous-length") }
    }

    XCTAssertTrue(historyTexts.contains(#"event data: {"length":0,"previous-length":3}"#))
    XCTAssertTrue(historyTexts.contains(#"event data: {"empty":false,"length":3}"#))
  }

  /// Catches a malformed line, a partial line at the end, or a line past the frame bound that
  /// leaves the channel open or that runs anything.
  func testBadFramesCloseTheChannelVisibly() async throws {
    let cases = [
      ("malformed", "not a message"), ("partial", "middle of a line"),
      ("long-line", "longer than"),
    ]

    for (mode, needle) in cases {
      ended = []
      _ = try start(mode)

      await waitUntil("\(mode) fails") { !ended.isEmpty }

      guard case .failed(let reason)? = ended.first else {
        XCTFail("\(mode) ended as \(ended)")
        continue
      }

      XCTAssertTrue(reason.contains(needle), "\(mode): \(reason)")
    }
  }

  /// Catches a driver whose message holds a key or a type this build does not know, which an
  /// ignoring decoder would run under the meaning it had. The driver's command must never land, and
  /// the text must name the key or type and say to rebuild the driver or update uniterm.
  func testAnUnknownKeyOrTypeEndsTheChannelByNameWithNoCommandRun() async throws {
    let cases = [
      ("unknown-key", "the key \"tab\" in a \"command\" message"),
      ("unknown-type", "the message type \"retire-me\""),
    ]

    for (mode, needle) in cases {
      ended = []
      applet = SlidesFixture()

      _ = try start(mode)

      await waitUntil("\(mode) fails") { !ended.isEmpty }
      try? await Task.sleep(for: .milliseconds(200))

      XCTAssertEqual(applet.titles, [], "\(mode) ran a command")

      guard case .failed(let reason)? = ended.first else {
        XCTFail("\(mode) ended as \(ended)")
        continue
      }

      XCTAssertTrue(reason.contains(needle), "\(mode): \(reason)")
      XCTAssertTrue(reason.contains("Rebuild the driver against this uniterm"), reason)
    }
  }

  /// Catches a clipboard write that ends the driver for its size. A write at the bound, every byte
  /// escaped to six, still fits one frame and reaches the window. A write one byte longer is
  /// refused as that call alone, before the window sees it, and the driver's next command runs.
  func testAnOversizeClipboardWriteIsRefusedAloneAndOneAtTheBoundArrives() async throws {
    var writes: [Int] = []
    let bound = ExecProtocol.maxClipboardBytes

    let channel = try start(
      "clipboard-sizes", [String(bound), String(bound + 1)],
      host: { request, reply in
        if case .clipboardWrite(let text) = request { writes.append(text.utf8.count) }

        reply(.success(.object([:])))
      })

    await waitUntil("the channel ends or answers both writes and the command after them") {
      !ended.isEmpty
        || (historyTexts.contains("got error bad-argument")
          && historyTexts.count(where: { $0 == "got reply" }) == 2)
    }

    XCTAssertEqual(channel.phase, .connected, "the channel ended: \(ended)")
    XCTAssertEqual(writes, [bound])
    XCTAssertTrue(historyTexts.contains("got error bad-argument"), "\(historyTexts)")
    XCTAssertTrue(
      historyTexts.contains { $0.hasPrefix("error message:") && $0.contains("\(bound) bytes") },
      "\(historyTexts)")
  }

  /// Catches a flood of small commands from a driver that never reads its replies, growing a
  /// queue without bound or holding the main thread. It must fail visibly once a bound is passed.
  func testEndlessSmallFramesStayBoundedAndFail() async throws {
    _ = try start("flood")

    var turns = 0

    await waitUntil("the flood fails", timeout: 60) {
      turns += 1
      return !ended.isEmpty
    }

    XCTAssertGreaterThan(turns, 1)
    XCTAssertLessThanOrEqual(dispatcher.queuedCount, dispatcher.maximumQueued)

    guard case .failed(let reason)? = ended.first else {
      return XCTFail("the flood ended as \(ended)")
    }

    XCTAssertTrue(reason.contains("MiB"), reason)
  }

  /// Emits up to `count` of the stall test's events to `channel` while it stays connected. Returns
  /// the main thread's median time per emit across chunks of 1,000.
  ///
  /// A median keeps one runner pause from counting. A pause lands in a single chunk, while a stall
  /// that slows every emit moves every chunk.
  /// Emits 1,000 events through `fixture` and returns the cost per emit, or nil when the channel
  /// was no longer connected for the first one.
  private func emitChunk(through fixture: SlidesFixture, while channel: ExecDriverChannel)
    -> TimeInterval?
  {
    let title = String(repeating: "t", count: 200)
    let started = Date()
    var emitted = 0

    for _ in 0..<1_000 where channel.isConnected {
      fixture.events.emit("slide-shown", .object(["index": .number(1), "title": .string(title)]))
      emitted += 1
    }

    return emitted > 0 ? Date().timeIntervalSince(started) / Double(emitted) : nil
  }

  private func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()

    return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
  }

  /// Catches events to a driver that never reads stdin blocking or slowing the main thread, or
  /// piling up past the retained bound instead of failing.
  ///
  /// Each driver hosts its own applet, so an emit reaches one driver only. The test emits 1,000
  /// events to the reading driver and then 1,000 to the stalled one, ten times over, and compares
  /// the two chunks of each pair. A runner whose speed shifts slows both chunks of a pair alike, so
  /// only the stall itself can fail it. The median of the ten ratios keeps one runner pause from
  /// counting.
  ///
  /// Each driver gets 10,000 measured events, about 2.6 MB, under the 4 MiB retained bound. A
  /// reader that falls behind on a loaded runner therefore cannot get the reading driver cut off.
  /// The stalled driver is measured while its writes back up but before it fails, since an emit
  /// after the failure returns at once and would hide a slow path. More events then pass the
  /// bound, unmeasured, so the stalled channel fails.
  func testAStalledStdinFailsWithoutBlockingTheEmitter() async throws {
    let stalledApplet = SlidesFixture()
    let healthy = try start("drain")
    let channel = try start("stall", hosting: stalledApplet)

    await waitUntil("both drivers' hellos finish") { healthy.isConnected && channel.isConnected }

    var ratios: [Double] = []

    for _ in 0..<10 {
      guard let reading = emitChunk(through: applet, while: healthy),
        let stalled = emitChunk(through: stalledApplet, while: channel)
      else { break }

      ratios.append(stalled / reading)
    }

    XCTAssertTrue(healthy.isConnected, "a driver that reads every event was cut off")
    XCTAssertTrue(channel.isConnected, "the stalled driver failed before its writes were measured")
    XCTAssertEqual(ratios.count, 10, "not every pair was measured")
    XCTAssertLessThan(
      median(ratios), 2,
      "an emit to a stalled driver cost \(median(ratios)) times one to a reading driver: \(ratios)")

    healthy.close()

    for _ in 0..<30 { _ = emitChunk(through: stalledApplet, while: channel) }

    func failure() -> String? {
      for end in ended {
        if case .failed(let reason) = end { return reason }
      }

      return nil
    }

    await waitUntil("the stall fails") { failure() != nil }

    guard let reason = failure() else { return XCTFail("ended as \(ended)") }

    XCTAssertTrue(reason.contains("stopped reading its input"), reason)
  }

  /// Catches a close that waits for the child, or a child that outlives the close because it
  /// ignores SIGTERM.
  func testCloseReturnsAtOnceAndEndsAChildThatIgnoresTerm() async throws {
    let channel = try start("ignore-term", killGrace: .milliseconds(300))

    await waitUntil("the hellos finish") { channel.isConnected }

    let pid = try XCTUnwrap(channel.pid)
    let started = Date()

    applet.close()

    XCTAssertLessThan(Date().timeIntervalSince(started), 0.1, "close waited for the child")
    XCTAssertEqual(ended, [.closed])
    XCTAssertNil(center.display, "a close the user made is not reported")

    await waitUntil("the child is gone") { kill(pid, 0) != 0 }
  }

  /// Catches a close whose SIGKILL never reaches the driver's group because the leader exited on
  /// SIGTERM first. A background child that ignores SIGTERM would then outlive the driver and
  /// hold its stdout open, so the reader threads and pipes would leak too.
  func testCloseEndsABackgroundChildThatIgnoresTerm() async throws {
    let file = scratch.appendingPathComponent("grandchild")
    let channel = try start("grandchild", [file.path], killGrace: .milliseconds(300))

    await waitUntil("the driver connects and names its child") {
      channel.isConnected && FileManager.default.fileExists(atPath: file.path)
    }

    let text = try String(contentsOf: file, encoding: .utf8)
    let child = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))

    let background = try XCTUnwrap(ProcessRecord(pid: child), "the background child is not running")

    XCTAssertEqual(
      ProcessInspection.parent(of: child)?.pid, channel.pid,
      "the pid the driver wrote is not its own child")

    channel.close()

    await waitUntil("the background child is gone", timeout: 5) { kill(child, 0) != 0 }

    ProcessSender.signal(SIGKILL, background, expecting: .token)
  }

  /// Catches a paused driver that the transport ends as if it had exited.
  ///
  /// Darwin's `waitid` reports a stopped child even to a wait for exits alone. A transport that
  /// believes that report sends the driver's group SIGKILL.
  ///
  /// The test pauses a connected driver with SIGSTOP and resumes it with SIGCONT. The driver stays
  /// connected and still answers the user's Next. It signals the driver through the sender, on the
  /// token path, with the identity it recorded while the channel was connected. The transport
  /// holds the driver unreaped while it runs, and this driver never exits on its own. SIGCONT goes
  /// out only while the driver still reads as stopped, since a driver that was ended may already be
  /// reaped.
  func testAStoppedDriverStaysConnectedAndAnswersOnceContinued() async throws {
    let channel = try start(
      "script",
      [
        command("set-deck", #"{"titles":["One","Two","Three"]}"#),
        command("show-slide", #"{"index":1}"#),
      ])

    await waitUntil("the second slide shows") { applet.index == 1 }

    let pid = try XCTUnwrap(channel.pid)
    let driver = try XCTUnwrap(ProcessRecord(pid: pid), "the connected driver has no start time")

    XCTAssertTrue(ProcessSender.signal(SIGSTOP, driver, expecting: .token))
    await waitUntil("the driver stops or ends") {
      ProcessSender.isStopped(pid) || !ended.isEmpty
    }

    guard ended.isEmpty, ProcessSender.isStopped(pid) else {
      return XCTFail("the driver did not stay paused, so the pause ended it. Ends seen: \(ended)")
    }

    XCTAssertTrue(ProcessSender.signal(SIGCONT, driver, expecting: .token))

    applet.button.performClick(nil)

    await waitUntil("the driver advances or ends") { applet.index == 2 || !ended.isEmpty }

    XCTAssertEqual(ended, [], "the pause ended the driver")
    XCTAssertEqual(applet.index, 2)
    XCTAssertEqual(channel.phase, .connected)
  }

  // MARK: Suspend and resume

  /// Catches a suspend that stops only the driver and leaves a program it started running, one that
  /// leaves the group frozen after a resume, and a state that follows uniterm's record instead of
  /// the process. The driver's background child shares its group, so one stop freezes both.
  func testSuspendStopsTheWholeGroupAndResumeContinuesIt() async throws {
    let file = scratch.appendingPathComponent("grandchild")
    let channel = try start("grandchild", [file.path])

    await waitUntil("the driver connects and names its child") {
      channel.isConnected && FileManager.default.fileExists(atPath: file.path)
    }

    let text = try String(contentsOf: file, encoding: .utf8)
    let child = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    let pid = try XCTUnwrap(channel.pid)

    var reports: [SuspensionState] = []

    channel.onSuspensionChange = { reports.append($0) }

    channel.suspend()

    await waitUntil("the driver and its child read as stopped") {
      channel.suspension.isSuspendedByUniterm && ProcessSender.isStopped(pid)
        && ProcessSender.isStopped(child)
    }

    XCTAssertEqual(channel.phase, .connected, "the suspension ended the driver")
    XCTAssertEqual(ended, [])

    channel.resume()

    await waitUntil("the driver and its child run again") {
      !channel.suspension.isSuspended && !ProcessSender.isStopped(pid)
        && !ProcessSender.isStopped(child)
    }

    XCTAssertFalse(channel.suspension.canResume)
    XCTAssertEqual(reports.last?.isSuspended, false)
    XCTAssertEqual(reports.contains { $0.isSuspendedByUniterm }, true)
  }

  /// Catches a stop from outside that is not shown, one that Resume All would continue, and an
  /// outside continue that leaves uniterm's record behind. The driver is stopped and continued by
  /// another process, as a `kill -STOP` would.
  func testAStopFromOutsideShowsAsSuspendedButNotAsUnitermsAndResumeContinuesIt() async throws {
    let channel = try start("drain")

    await waitUntil("the driver connects") { channel.isConnected }

    let pid = try XCTUnwrap(channel.pid)

    XCTAssertEqual(kill(pid, SIGSTOP), 0)

    await waitUntil("the stop shows") { channel.suspension.isSuspended }

    XCTAssertFalse(channel.suspension.isSuspendedByUniterm)
    XCTAssertTrue(channel.suspension.canResume)

    channel.resume()

    await waitUntil("the driver runs again") { !channel.suspension.isSuspended }

    channel.suspend()

    await waitUntil("uniterm's stop shows") { channel.suspension.isSuspendedByUniterm }

    XCTAssertEqual(kill(pid, SIGCONT), 0)

    await waitUntil("the outside continue shows") { !channel.suspension.isSuspended }

    XCTAssertFalse(channel.suspension.madeByUniterm, "an outside continue left uniterm's record")
  }

  /// Catches a call that is lost, or a reply that is dropped, by a suspension. The driver sent a call
  /// that waits before it was stopped. The call still runs while the driver is stopped, and the
  /// driver reads its reply once it continues.
  func testACallSentBeforeTheSuspendStillRunsAndItsReplyArrivesOnResume() async throws {
    let notes = NotesFixture()
    let channel = try start("wait-reply", type: NotesFixture.typeID, hosting: notes)

    await waitUntil("the driver's call waits") { notes.waitingCount == 1 }

    channel.suspend()

    await waitUntil("the driver reads as stopped") { channel.suspension.isSuspendedByUniterm }

    dispatcher.submit(
      AppletCommandSubmission(
        appletType: NotesFixture.typeID, schemaVersion: NotesFixture.schema.version,
        name: "set-notes", arguments: .object(["text": .string("go")])),
      to: notes, authority: { nil }, reply: { _ in })

    await waitUntil("the waiting call runs") { notes.waitingCount == 0 }

    // Cost: this 200 ms wait proves a negative. A stopped driver reads nothing, and no event marks the
    // reply it never read. Only a real stopped process shows that, so no cheaper layer can.
    try await Task.sleep(for: .milliseconds(200))

    XCTAssertFalse(
      historyTexts.contains("waited reply"), "a stopped driver read its reply")

    channel.resume()

    await waitUntil("the driver reads its reply") { historyTexts.contains("waited reply") }
  }

  /// Catches a close that leaves a stopped driver frozen. A stopped process ignores SIGTERM until
  /// it is continued, and the kill grace here is long, so only the SIGCONT that follows the SIGTERM
  /// can end it in time.
  func testClosingAStoppedDriverContinuesItSoItCanShutDown() async throws {
    let channel = try start("silent", killGrace: .seconds(60))

    await waitUntil("the driver is running") { channel.pid != nil }

    let pid = try XCTUnwrap(channel.pid)

    XCTAssertEqual(kill(pid, SIGSTOP), 0)

    await waitUntil("the driver reads as stopped") { ProcessSender.isStopped(pid) }

    channel.close()

    await waitUntil("the stopped driver ends on SIGTERM", timeout: 5) { kill(pid, 0) != 0 }
  }

  /// Catches a suspend of a driver that has not finished its hellos. A driver still inside its
  /// declaration is left running, so it is never held past its limit.
  func testSuspendLeavesADriverThatHasNotDeclaredItself() async throws {
    let channel = try start("silent")

    XCTAssertFalse(channel.isConnected)

    channel.suspend()

    XCTAssertFalse(channel.suspension.canResume)

    let pid = try XCTUnwrap(channel.pid)

    XCTAssertFalse(ProcessSender.isStopped(pid))
  }

  /// Catches a channel whose applet closed before it started, and that spawns a child anyway or
  /// never reports its end, so the pane would show a driver running that nothing reaps.
  func testAChannelForAClosedAppletSpawnsNothingAndEnds() throws {
    applet.close()

    let channel = try start("silent")

    XCTAssertEqual(ended, [.closed])
    XCTAssertEqual(channel.phase, .ended(.closed))
    XCTAssertNil(channel.pid, "a child was spawned for an applet that had closed")
  }

  /// Catches a child that inherits uniterm's environment or directory, or misses a declared value.
  func testTheChildGetsOnlyTheDeclaredEnvironmentAndDirectory() async throws {
    let declared = scratch.appendingPathComponent("work", isDirectory: true)
    try FileManager.default.createDirectory(at: declared, withIntermediateDirectories: true)

    for directory in [declared.path, nil] {
      let output = scratch.appendingPathComponent("env-\(directory == nil ? "home" : "dir")")

      let channel = try start(
        "env", [output.path], directory: directory, keys: ["SYNTHETIC_TOKEN"],
        values: ["SYNTHETIC_TOKEN": "value"])

      await waitUntil("the driver writes its environment") {
        FileManager.default.fileExists(atPath: output.path) && channel.isConnected
      }

      try? await Task.sleep(for: .milliseconds(200))

      let lines = try String(contentsOf: output, encoding: .utf8).split(separator: "\n")
      let fields = Dictionary(
        uniqueKeysWithValues: lines.map { line in
          let parts = line.split(separator: "=", maxSplits: 1)
          return (String(parts[0]), parts.count > 1 ? String(parts[1]) : "")
        })
      let environment = try XCTUnwrap(ExecEnvironment.current())
      let expected = directory ?? environment.home

      XCTAssertEqual(
        Set(fields.keys), ["cwd", "HOME", "USER", "LOGNAME", "TMPDIR", "PATH", "SYNTHETIC_TOKEN"])
      XCTAssertEqual(
        URL(fileURLWithPath: fields["cwd"] ?? "").resolvingSymlinksInPath().path,
        URL(fileURLWithPath: expected).resolvingSymlinksInPath().path)
      XCTAssertEqual(fields["PATH"], "/usr/bin:/bin:/usr/sbin:/sbin")
      XCTAssertEqual(fields["SYNTHETIC_TOKEN"], "value")
      XCTAssertEqual(fields["HOME"], environment.home)

      channel.close()
    }
  }

  // MARK: Commands

  private static let declaration =
    #"{"type":"declare-commands","commands":[{"name":"rerun","title":"Rerun","keys":["shift-cmd-r"]},{"name":"step","title":"Step"}]}"#

  /// Catches a declaration answered before the host has, or one whose reply is lost. The reply
  /// waits for the host's answer, the host reads the list with its keys in canonical form, and the
  /// driver hears yes before the first invocation, which carries the pane and the input as the
  /// driver reads them.
  func testADeclarationWaitsForTheHostAndTheDriverHearsYesBeforeAnInvocation() async throws {
    var asked: [[DeclaredCommand]] = []
    var answer: ControlDispatcher.Reply?

    let channel = try start(
      "script", [Self.declaration],
      host: { request, reply in
        guard case .declareCommands(let commands) = request else {
          return reply(.failure(AppletCommandError(.refused, "not under test")))
        }

        asked.append(commands)
        answer = reply
      })

    await waitUntil("the host is asked") { !asked.isEmpty }

    XCTAssertEqual(asked.first?.map(\.name), ["rerun", "step"])
    XCTAssertEqual(asked.first?.first?.keys.map(\.spelling), ["cmd-shift-r"])
    XCTAssertFalse(historyTexts.contains("got reply"), "the reply came before the answer")

    answer?(.success(.object([:])))

    XCTAssertTrue(
      channel.pushInvocation(
        command: "rerun", pane: Self.paneIdentity,
        input: .key(try ControllerKey(spelling: "cmd-shift-r"))))
    XCTAssertTrue(
      channel.pushInvocation(command: "step", pane: "p:another-pane", input: .palette))

    await waitUntil("the driver hears both invocations and logs their inputs") {
      historyTexts.count { $0.hasPrefix("invocation input:") } == 2
    }

    let texts = historyTexts
    let yes = try XCTUnwrap(texts.firstIndex(of: "got reply"))

    XCTAssertLessThan(yes, try XCTUnwrap(texts.firstIndex(of: "got invocation rerun")))
    XCTAssertTrue(
      texts.contains(#"invocation input: {"key":"cmd-shift-r","kind":"key"}"#), "\(texts)")
    XCTAssertTrue(texts.contains(#"invocation input: {"kind":"palette"}"#), "\(texts)")
    XCTAssertEqual(
      texts.filter { $0.hasPrefix("invocation own pane:") },
      ["invocation own pane: yes", "invocation own pane: no"])
  }

  /// Catches a list that breaks a rule and ends the run, or reaches the host. The driver gets
  /// `bad-argument` with the reason, the host is never asked, and the same run may send a list that
  /// keeps the rules.
  func testABadListIsAnsweredBadArgumentAndTheNextDeclarationStillReachesTheHost() async throws {
    var asked: [[DeclaredCommand]] = []

    let channel = try start(
      "declare",
      [
        #"{"commands":[{"name":"a","title":"A"},{"name":"a","title":"B"}]}"#,
        #"{"commands":[{"name":"a","title":"A"}]}"#,
      ],
      host: { request, reply in
        if case .declareCommands(let commands) = request { asked.append(commands) }
      })

    await waitUntil("the host is asked about the second list") { !asked.isEmpty }

    // The driver logs the refusal before it sends the second list. Its stderr is a pipe of its own,
    // so the line can still arrive after the host is asked.
    await waitUntil("the refusal's reason arrives") {
      historyTexts.contains { $0.hasPrefix("error message:") }
    }

    XCTAssertEqual(asked.map { $0.map(\.name) }, [["a"]])
    XCTAssertTrue(historyTexts.contains("got error bad-argument"), "\(historyTexts)")
    XCTAssertTrue(
      historyTexts.contains { $0.hasPrefix("error message:") && $0.contains("declared twice") },
      "\(historyTexts)")
    XCTAssertEqual(channel.phase, .connected)
  }

  /// Catches an error the host gives that reaches the driver under another code. A denied or ended
  /// declaration is `refused`, and a full panel is `busy`. The driver reads the host's own text.
  func testTheHostsRefusalReachesTheDriverWithItsCodeAndText() async throws {
    var codes: [AppletCommandError.Code] = [.refused, .busy]

    _ = try start(
      "declare", [Self.declaration, Self.declaration],
      host: { request, reply in
        guard case .declareCommands = request else { return }

        reply(.failure(AppletCommandError(codes.removeFirst(), "the host says so")))
      })

    await waitUntil("both errors and their messages reach the driver") {
      historyTexts.contains("got error refused") && historyTexts.contains("got error busy")
        && historyTexts.count { $0.hasPrefix("error message:") } == 2
    }

    XCTAssertEqual(
      historyTexts.filter { $0 == "error message: the host says so" }.count, 2,
      "\(historyTexts)")
  }

  /// Catches a revocation that ends the channel, or one the driver is never told of. The frame
  /// tells the driver its commands ended and why. The channel goes on, so the applet's events still
  /// reach the driver.
  func testEndingTheCommandsTellsTheDriverAndTheChannelGoesOn() async throws {
    var answer: ControlDispatcher.Reply?

    let channel = try start(
      "script", [command("set-deck", #"{"titles":["One","Two"]}"#), Self.declaration],
      host: { request, reply in
        if case .declareCommands = request { answer = reply }
      })

    await waitUntil("the host is asked") { answer != nil }

    answer?(.success(.object([:])))
    channel.endCommands(because: .revoked)

    await waitUntil("the driver hears the end") {
      historyTexts.contains("commands state: ended revoked")
    }

    XCTAssertEqual(channel.phase, .connected)

    applet.button.performClick(nil)

    await waitUntil("the driver still hears the applet's events") {
      historyTexts.contains("got event advance-requested")
    }
  }

  /// Catches a revocation that leaves invocations in the queue for the driver to read later. The
  /// driver stops reading once its declaration is answered, and the events pile up in the pipe and
  /// then in the queue. Two invocations wait behind them. A revocation drops both. The driver then
  /// reads on, and it hears every event and the end of its commands, and never an invocation.
  ///
  /// The transport's own tests prove the order of what stays and the frame being written. This
  /// proves the channel asks for the drop.
  func testEndingTheCommandsDropsTheInvocationsThatWaitBehindAStalledReader() async throws {
    let release = scratch.appendingPathComponent("release")
    let received = scratch.appendingPathComponent("received")
    var answer: ControlDispatcher.Reply?

    let channel = try start(
      "declare",
      [
        #"{"commands":[{"name":"rerun","title":"Rerun"}]}"#, "record:\(received.path)",
        "wait:\(release.path)",
      ],
      host: { request, reply in
        if case .declareCommands = request { answer = reply }
      })

    await waitUntil("the host is asked") { answer != nil }

    answer?(.success(.object([:])))

    await waitUntil("the driver hears yes and stops reading") {
      historyTexts.contains("got reply")
    }

    let title = String(repeating: "t", count: 200)

    for _ in 0..<400 {
      applet.events.emit("slide-shown", .object(["index": .number(1), "title": .string(title)]))
    }

    XCTAssertTrue(
      channel.pushInvocation(command: "rerun", pane: Self.paneIdentity, input: .palette))
    XCTAssertTrue(
      channel.pushInvocation(command: "rerun", pane: Self.paneIdentity, input: .palette))

    channel.endCommands(because: .revoked)

    XCTAssertTrue(FileManager.default.createFile(atPath: release.path, contents: Data()))

    // The history cannot prove this. The app keeps 64 lines of stderr between two drains and drops
    // the rest, and the driver logs two lines for each event.
    var frames: [Substring] = []

    await waitUntil("the driver hears the end of its commands") {
      let text = (try? String(contentsOf: received, encoding: .utf8)) ?? ""

      frames = text.split(separator: "\n")

      return frames.contains { $0.contains(#""type":"commands""#) && $0.contains("revoked") }
    }

    XCTAssertEqual(channel.phase, .connected)
    XCTAssertEqual(
      frames.filter { $0.contains(#""type":"event""#) }.count, 400, "the driver missed an event")
    XCTAssertFalse(
      frames.contains { $0.contains(#""type":"invocation""#) }, "the driver heard an invocation")
  }

  /// Catches a run's end that still writes what waits in the queue. The driver ignores SIGTERM and
  /// stops reading, so events and two invocations pile up behind it. The channel closes, and only
  /// then does the driver read on. What it got holds no invocation, since a closed channel writes
  /// no frame that it had not already begun. It holds events, so the driver did read.
  func testTheEndOfARunWritesNoInvocationThatWaitsInTheQueue() async throws {
    let release = scratch.appendingPathComponent("release")
    let received = scratch.appendingPathComponent("received")

    let channel = try start("record-after", [release.path, received.path], killGrace: .seconds(60))

    await waitUntil("the driver connects") { channel.phase == .connected }

    let title = String(repeating: "t", count: 200)

    for _ in 0..<400 {
      applet.events.emit("slide-shown", .object(["index": .number(1), "title": .string(title)]))
    }

    XCTAssertTrue(
      channel.pushInvocation(command: "rerun", pane: Self.paneIdentity, input: .palette))
    XCTAssertTrue(
      channel.pushInvocation(command: "rerun", pane: Self.paneIdentity, input: .palette))

    channel.close()

    XCTAssertTrue(FileManager.default.createFile(atPath: release.path, contents: Data()))

    await waitUntil("the driver has read to the end of its input") {
      FileManager.default.fileExists(atPath: received.path)
    }

    let frames = try String(contentsOf: received, encoding: .utf8)

    XCTAssertTrue(frames.contains(#""type":"event""#), "the driver read no event")
    XCTAssertFalse(frames.contains(#""type":"invocation""#), "the driver heard an invocation")
  }

  /// Catches an invocation that is queued for a channel that cannot take it. A channel that ended
  /// sends nothing and says so.
  func testAnInvocationIsRefusedOnAChannelThatEnded() async throws {
    let channel = try start("script", [command("set-deck", #"{"titles":["One"]}"#)])

    await waitUntil("the deck shows") { applet.titles == ["One"] }

    channel.close()

    XCTAssertFalse(
      channel.pushInvocation(command: "rerun", pane: Self.paneIdentity, input: .palette))
  }

  // MARK: Read requests

  private static func readRequest(_ directories: String) -> String {
    #"request:{"type":"request-read","directories":\#(directories)}"#
  }

  /// Catches a request that reaches the host unresolved, or whose reply loses the resolved
  /// directories. A relative directory goes under the folder the driver started in before the host
  /// sees it, and the driver reads back what the host granted. The reply waits for the host.
  func testAReadRequestReachesTheHostResolvedAndTheDriverReadsTheGrant() async throws {
    var asked: [ReadScope] = []
    var answer: ControlDispatcher.Reply?

    _ = try start(
      "declare", [Self.readRequest(#"["./trip","/Elsewhere/photos"]"#)], directory: scratch.path,
      host: { request, reply in
        guard case .requestRead(let scope) = request else { return }

        asked.append(scope)
        answer = reply
      })

    await waitUntil("the host is asked") { !asked.isEmpty }

    XCTAssertEqual(
      asked.first?.directories, ["/Elsewhere/photos", scratch.path + "/trip"].sorted())
    XCTAssertFalse(
      historyTexts.contains { $0.hasPrefix("read directories") }, "the reply came before the answer"
    )

    let granted = try XCTUnwrap(asked.first).directories

    answer?(.success(.object(["directories": .array(granted.map { .string($0) })])))

    await waitUntil("the driver reads the grant") {
      historyTexts.contains("read directories: " + granted.joined(separator: ","))
    }
  }

  /// Catches a list that breaks a rule and ends the run, or reaches the host. The driver gets
  /// `bad-argument` with the reason, the host is never asked, and the same run may send a list that
  /// keeps the rules. A `..` is refused by the read scope with its own reason.
  func testABadReadListIsAnsweredBadArgumentAndTheNextRequestStillReachesTheHost() async throws {
    var asked: [ReadScope] = []

    let channel = try start(
      "declare",
      [
        Self.readRequest("[]"), Self.readRequest(#"["../up"]"#), Self.readRequest(#"["/a","/a"]"#),
        Self.readRequest(#"["/a"]"#),
      ],
      host: { request, _ in
        if case .requestRead(let scope) = request { asked.append(scope) }
      })

    await waitUntil("the host is asked about the last list") { !asked.isEmpty }

    // Stderr is a pipe of its own, so the refusals can arrive after the host is asked.
    await waitUntil("the reasons of all three refusals arrive") {
      historyTexts.count { $0.hasPrefix("error message:") } == 3
    }

    XCTAssertEqual(asked.map(\.directories), [["/a"]])
    XCTAssertEqual(
      historyTexts.filter { $0 == "got error bad-argument" }.count, 3, "\(historyTexts)")
    XCTAssertEqual(channel.phase, .connected)
  }

  private func pathsFixtureDriver(
    _ rest: [String], reads: ExecDriverChannel.PathOpener?
  ) throws -> PathsFixture {
    let paths = PathsFixture()

    _ = try start(
      "declare", type: PathsFixture.typeID, rest, directory: scratch.path, reads: reads,
      hosting: paths)

    return paths
  }

  /// Catches a path command to the driver's own pane that skips the opener, or one that opens a
  /// relative path nobody resolved. The opener sees the path resolved against the folder the driver
  /// started in, with each argument's name. The applet reads what the opener opened and never sees the path. A command that names no
  /// path never asks the opener.
  func testAnOwnPaneCommandThatNamesAPathGoesThroughTheOpener() async throws {
    try Data("inside".utf8).write(to: scratch.appendingPathComponent("a.txt"))

    let scope = try ReadScope(directories: [scratch.resolvingSymlinksInPath().path])
    var seen: [[String]] = []

    let paths = try pathsFixtureDriver(
      [
        #"command:{"name":"seen","arguments":{}}"#,
        #"command:{"name":"read-file","arguments":{"path":"./a.txt"}}"#,
      ],
      reads: { named in
        seen.append(named.map { "\($0.name)=\($0.path)" })

        var opened: [String: Result<OpenedPath, ScopedOpenError>] = [:]

        for (name, path) in named {
          opened[name] = scopedOpen(path, in: scope)
        }

        return CommandReads(opened: opened, access: { ReadAccess(scope: scope) })
      })

    await waitUntil("the driver hears the read") { historyTexts.contains("clipboard text: inside") }

    XCTAssertEqual(seen, [["path=" + scratch.path + "/a.txt"]])
    XCTAssertEqual(paths.lastArguments, ["path": .null])
  }

  /// Catches a driver with no opener that reads a path anyway. The command is refused with the
  /// one answer every unreadable path gets.
  func testAnOwnPaneCommandThatNamesAPathIsRefusedWithNoOpener() async throws {
    try Data("inside".utf8).write(to: scratch.appendingPathComponent("a.txt"))

    let paths = try pathsFixtureDriver(
      [#"command:{"name":"read-file","arguments":{"path":"/a.txt"}}"#], reads: nil)

    await waitUntil("the driver is refused with a reason") {
      historyTexts.contains("got error refused")
        && historyTexts.contains { $0.hasPrefix("error message:") }
    }

    XCTAssertEqual(paths.lastArguments, [:])
    XCTAssertTrue(
      historyTexts.contains("error message: uniterm cannot read that path for you"),
      "\(historyTexts)")
  }

  /// Catches a command with no path, and an event, that are built with the empty access though the
  /// window holds a grant for the driver. The channel asks the window's closure each time. A
  /// command that names no path carries the access it gives, and so does the sink the applet builds
  /// its events with. A channel that is no longer connected tells nothing.
  func testACommandWithNoPathAndTheEventSinkCarryTheAccessTheWindowGives() async throws {
    let scope = try ReadScope(directories: [scratch.resolvingSymlinksInPath().path])
    let held = ReadAccess(scope: scope)
    let paths = PathsFixture()

    let channel = try start(
      "declare", type: PathsFixture.typeID, [#"command:{"name":"seen","arguments":{}}"#],
      directory: scratch.path,
      currentReads: { CommandReads(access: { held }) }, hosting: paths)

    await waitUntil("the command is delivered") { paths.accesses.count == 1 }

    XCTAssertEqual(paths.lastAccess, held)
    XCTAssertEqual(channel.readAccess, held)
    XCTAssertEqual(paths.events.access, held)

    channel.close()

    XCTAssertEqual(channel.readAccess, .none, "an ended channel told the scope")
  }

  /// Catches a revocation the driver is never told of. The frame names the end and why, and the
  /// channel goes on.
  func testEndingTheReadTellsTheDriverAndTheChannelGoesOn() async throws {
    let channel = try start("script", [])

    await waitUntil("the channel connects") { channel.isConnected }

    channel.endRead(because: .revoked)

    await waitUntil("the driver hears the end") {
      historyTexts.contains("read state: ended revoked")
    }

    XCTAssertTrue(channel.isConnected)
  }
}
