import AppKit
import AppletFixtures
import AppletKit
import ControllerPackage
import ExecDriver
import ExecTestSupport
import HelperHost
import ImageTestSupport
import ImageViewerModel
import LookupTestSupport
import PaneModel
import ScriptHost
import ScriptTestSupport
import ScriptWire
import SourceAccess
import SourceTestSupport
import XCTest
import os

@testable import BrowserApplet
@testable import ImageViewerApplet
@testable import WindowKit

/// An exec driver's request to have paths read, from the window's side. A real driver process sits
/// in a pane that holds the paths fixture, with the real Pending Requests store and the real scoped
/// open. The driver asks, the test answers the panel, and the driver's own log shows what reached
/// it.
///
/// These prove what the user's answer makes readable, what ends it, and what each refusal says.
/// They cannot prove the panel's look or the badge's menu on screen. The UI test drives those.
@MainActor
final class ExecDriverReadTests: XCTestCase {
  private var base: URL!

  override func setUp() async throws {
    base = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-driverread-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()

    for name in ["scope/trip", "outside"] {
      try FileManager.default.createDirectory(
        at: base.appendingPathComponent(name), withIntermediateDirectories: true)
    }

    try Data("inside".utf8).write(to: base.appendingPathComponent("scope/a.txt"))
    try Data("in the trip".utf8).write(to: base.appendingPathComponent("scope/trip/b.txt"))
    try Data("secret".utf8).write(to: base.appendingPathComponent("outside/s.txt"))

    let folder = base!

    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
  }

  private var scopePath: String { base.path + "/scope" }

  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()
    fixture.windows.scopedOpener = WindowScripting.scopedOpener(over: liveLookupPool())
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line,
    detail: @autoclosure () -> String = "", _ condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(timeout)

    while !condition() {
      guard Date() < deadline else {
        return XCTFail("timed out waiting until \(what). \(detail())", file: file, line: line)
      }

      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private func history(_ controller: MainWindowController) -> [String] {
    controller.statusCenter.history.map(\.text)
  }

  private func request(_ directories: [String]) -> String {
    let list = directories.map { "\"\($0)\"" }.joined(separator: ",")

    return #"request:{"type":"request-read","directories":[\#(list)]}"#
  }

  private func read(_ path: String) -> String {
    #"command:{"name":"read-file","arguments":{"path":"\#(path)"}}"#
  }

  /// The same command, with the driver waiting for its answer before it goes on.
  private func settled(_ command: String) -> String {
    "settle:" + command.dropFirst("command:".count)
  }

  /// A driver attached to a paths fixture pane, started in the scope folder, so a relative path
  /// means a place in it.
  @MainActor
  private struct Anchor {
    let fixture: ExecPaneFixture
    let controller: MainWindowController
    let pane: NodeID

    var permissions: PermissionRequests { fixture.windows.permissionRequests }

    var attachment: ExecAttachment { controller.execAttachments[pane]! }

    var log: [String] { controller.statusCenter.history.map(\.text) }
  }

  private func startAnchor(
    _ rest: [String], mode: String = "declare", type: String = PathsFixture.typeID,
    applet: @escaping () -> any Applet = { PathsFixture() }, folders: SwitchedFolders? = nil
  ) async throws -> Anchor {
    let fixture = try makeFixture()

    if let folders {
      fixture.windows.folderResolver = folders.resolving
      fixture.windows.linkResolver = folders.resolving
    }

    fixture.nextApplet = applet

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let declaration = try ExecDeclaration(
      arguments: ExecTestDriver.arguments(mode, type: type, rest),
      directory: scopePath, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)
    await controller.settleRun(pane)

    return Anchor(fixture: fixture, controller: controller, pane: pane)
  }

  private func allow(_ anchor: Anchor) async throws {
    await waitUntil("the request reaches the panel") { !anchor.permissions.rows.isEmpty }

    anchor.permissions.decide(try XCTUnwrap(anchor.permissions.rows.first?.id), .allowForSession)

    await waitUntil("the driver hears yes") {
      anchor.log.contains { $0.hasPrefix("read directories:") }
    }
  }

  private func messages(_ anchor: Anchor) -> [String] {
    anchor.log.filter { $0.hasPrefix("error message:") }
  }

  /// Catches a grant that stands before the user answers, a row that misses what the user must read,
  /// and a launch approval that grants the scope. A path command sent while the request waits is
  /// refused as having no grant. The row offers the run answer and Deny, names the driver with its
  /// PID, lists the directory, and says the grant does not limit the driver's own reading.
  func testARequestWaitsInThePanelAndALaunchApprovalGrantsNothing() async throws {
    let anchor = try await startAnchor([read("a.txt"), request([scopePath + "/trip"])])

    await waitUntil("the request reaches the panel") { !anchor.permissions.rows.isEmpty }
    await waitUntil("the early command is refused") { !messages(anchor).isEmpty }

    let row = try XCTUnwrap(anchor.permissions.rows.first)
    let attachment = anchor.attachment

    XCTAssertEqual(row.title, "Read files and folders")
    XCTAssertEqual(row.offered, .runOnly)
    XCTAssertEqual(row.sessionTitle, "Allow for This Run")
    XCTAssertEqual(row.pid, attachment.channel?.pid)
    XCTAssertTrue(row.detail.contains("  " + scopePath + "/trip"), row.detail)
    XCTAssertTrue(
      row.detail.contains(
        "governs what uniterm opens and reports for the driver. It does not limit what the "
          + "driver itself can read"), row.detail)
    XCTAssertEqual(attachment.readState, .pending)
    XCTAssertNil(attachment.readGrant)
    XCTAssertFalse(anchor.controller.canRevokeController(anchor.pane))
    XCTAssertTrue(messages(anchor)[0].contains("holds no read grant"), "\(messages(anchor))")
    XCTAssertFalse(anchor.log.contains("clipboard text: inside"), "a path read before the answer")
  }

  /// Catches a row that lists past its bound, a list that hides how much it left out, a protected
  /// place the scope lies in or leaves out that the row never names, and a path that reorders the
  /// text around it.
  func testTheRowListsEightDirectoriesCountsTheRestAndNamesProtectedPlaces() throws {
    let home = NSHomeDirectory()
    let many = try ReadScope(directories: (0..<10).map { "/Volumes/d\($0)" } + [home])
    let text = DriverReadText.detail(driver: "perl (driver 1, PID 7)", scope: many, resolved: [:])

    XCTAssertTrue(text.contains("and 3 more directories"), text)
    XCTAssertTrue(text.contains("Leaves out:"), text)

    let one = try ReadScope(directories: (0..<9).map { "/Volumes/d\($0)" })
    let single = DriverReadText.detail(
      driver: "perl (driver 1, PID 7)", scope: one, resolved: [:])

    XCTAssertTrue(single.contains("  and 1 more directory"), single)

    let forged = try ReadScope(directories: ["/Volumes/\u{202E}gnp"])
    let escaped = DriverReadText.detail(
      driver: "perl (driver 1, PID 7)", scope: forged, resolved: [:])

    XCTAssertTrue(escaped.contains("\\u{202E}"), escaped)
    XCTAssertFalse(escaped.contains("\u{202E}"), "a bidi override reached the panel")
  }

  /// Catches a row whose first lines explain the grant while the folders it asks for lie below
  /// what the panel shows, that hides that there are more, or that does not say a listed link is
  /// followed when it moves.
  func testTheRowNamesTheFoldersBeforeItExplainsTheGrant() throws {
    let one = try ReadScope(directories: ["/Volumes/a"])
    let single = DriverReadText.detail(
      driver: "d", scope: one, resolved: ["/Volumes/a": "/Volumes/b"]
    ).components(separatedBy: "\n")

    XCTAssertEqual(Array(single[1...2]), ["  /Volumes/a", "    which leads to /Volumes/b"])

    let many = try ReadScope(directories: (0..<10).map { "/Volumes/d\($0)" })
    let text = DriverReadText.detail(driver: "d", scope: many, resolved: [:])
    let lines = text.components(separatedBy: "\n")

    XCTAssertEqual(Array(lines[1...2]), ["10 directories:", "  /Volumes/d0"])
    XCTAssertTrue(text.contains("If a link here moves during this run, uniterm follows it."), text)
  }

  /// Catches a reply written after the grant, a grant that never lets a path read, a scope check
  /// that lets a path outside read, and an outside path that tells missing from present. After
  /// Allow, the driver hears the resolved directories. A file in the scope reads, and a relative
  /// path resolves against its starting folder. A file beside the scope, an existing file outside
  /// it, and a missing one outside get the one error. A missing one inside keeps its cause.
  func testAllowLetsTheDriverReadInsideTheScopeAndEverythingOutsideFailsAlike() async throws {
    let anchor = try await startAnchor([
      request(["./trip"]), read("trip/b.txt"), read("a.txt"), read(base.path + "/outside/s.txt"),
      read(base.path + "/outside/none.txt"), read("trip/none.txt"),
    ])

    // The five commands are in flight together, and the bound of four would refuse the last.
    anchor.controller.maxDriverWalks = 8

    await waitUntil("the request reaches the panel") { !anchor.permissions.rows.isEmpty }

    // The driver starts where its folder leads, so a relative path names that place.
    let started = try XCTUnwrap(RealPath.of(scopePath).value)

    XCTAssertTrue(
      try XCTUnwrap(anchor.permissions.rows.first).detail.contains("  " + started + "/trip"))

    anchor.permissions.decide(try XCTUnwrap(anchor.permissions.rows.first?.id), .allowForSession)

    await waitUntil("every command is answered", detail: "\(anchor.log)") {
      messages(anchor).count == 4 && anchor.log.contains("clipboard text: in the trip")
    }

    XCTAssertTrue(anchor.log.contains("read directories: " + started + "/trip"), "\(anchor.log)")

    let unreadable = "error message: uniterm cannot read that path for you"

    XCTAssertEqual(
      messages(anchor).sorted(),
      [unreadable, unreadable, unreadable, "error message: nothing is at that path"].sorted(),
      "\(messages(anchor))")
    XCTAssertNotNil(anchor.attachment.readGrant)
  }

  /// Catches a second request that joins the first one's row or opens another, and one after the
  /// grant that widens it. The second, sent while the first waits, is refused at once and the panel
  /// keeps one row. A request after the answer is refused with the new-run text.
  func testASecondRequestIsRefusedWhileTheFirstWaitsAndAfterItIsAllowed() async throws {
    let anchor = try await startAnchor(
      [
        #"{"type":"request-read","directories":["/Volumes/one"]}"#,
        #"{"type":"request-read","directories":["/Volumes/two"]}"#,
      ], mode: "script")

    await waitUntil("the second is refused") { !messages(anchor).isEmpty }

    // The refusal comes while the first request's links resolve, before its row exists. The row is
    // the completion signal for the first request, so the count is read once it has appeared.
    await waitUntil("the first reaches the panel") { !anchor.permissions.rows.isEmpty }

    XCTAssertEqual(anchor.permissions.rows.count, 1)
    XCTAssertTrue(messages(anchor)[0].contains("already waits"), "\(messages(anchor))")
    XCTAssertTrue(try XCTUnwrap(anchor.permissions.rows.first).detail.contains("/Volumes/one"))

    anchor.permissions.decide(try XCTUnwrap(anchor.permissions.rows.first?.id), .allowForSession)

    await waitUntil("the first is granted") { anchor.attachment.readGrant != nil }

    XCTAssertEqual(anchor.attachment.readGrant?.scope.directories, ["/Volumes/one"])

    let later = try await startAnchor([request([scopePath]), request([scopePath + "/trip"])])

    try await allow(later)
    await waitUntil("the later request is refused") { !messages(later).isEmpty }

    XCTAssertTrue(messages(later)[0].contains("needs a new run"), "\(messages(later))")
    XCTAssertEqual(later.attachment.readGrant?.scope.directories, [scopePath])
  }

  /// Forces the window the flake fell into: a second request refused while the first still resolves
  /// its links, before the panel has any row. The run holds its one request from the moment it is
  /// sent, so the refusal is right, and a count of rows at that moment is zero. The first request's
  /// row appears later, and the panel ends with one.
  func testASecondRequestIsRefusedBeforeTheFirstHasARow() async throws {
    let anchor = try await startAnchor([], mode: "script")
    let scope = try ReadScope(approved: [scopePath + "/trip"])
    var replies: [Result<JSONValue, AppletCommandError>] = []

    func ask() {
      anchor.controller.driverRequestedRead(
        scope, attachment: anchor.attachment, run: anchor.attachment.run, pane: anchor.pane,
        drives: { true }, reply: { replies.append($0) })
    }

    ask()
    ask()

    XCTAssertEqual(replies.count, 1, "the second was not refused at once")

    guard case .failure(let refusal)? = replies.first else { return XCTFail("\(replies)") }

    XCTAssertTrue(refusal.message.contains("already waits"), refusal.message)
    XCTAssertEqual(anchor.permissions.rows.count, 0, "the row came before the links resolved")

    await waitUntil("the first reaches the panel") { !anchor.permissions.rows.isEmpty }

    XCTAssertEqual(anchor.permissions.rows.count, 1)
  }

  /// Catches a denial that lapses. A denied request holds for the run: the driver is refused twice,
  /// the panel opens no second row and offers no Ask Again, and a path command is refused for having
  /// no grant.
  func testADeniedRequestStaysDeniedForTheRunAndOffersNoAskAgain() async throws {
    let anchor = try await startAnchor([request([scopePath]), request([scopePath]), read("a.txt")])

    await waitUntil("the request reaches the panel") { !anchor.permissions.rows.isEmpty }

    anchor.permissions.decide(try XCTUnwrap(anchor.permissions.rows.first?.id), .deny)

    await waitUntil("the driver is refused three times") { messages(anchor).count == 3 }

    XCTAssertTrue(anchor.permissions.rows.isEmpty)
    XCTAssertEqual(anchor.attachment.readState, .denied)
    XCTAssertFalse(try XCTUnwrap(anchor.permissions.denials.first).canAskAgain)
    XCTAssertTrue(messages(anchor)[0].contains("denied"), "\(messages(anchor))")
    XCTAssertTrue(messages(anchor)[2].contains("holds no read grant"), "\(messages(anchor))")
    XCTAssertFalse(anchor.log.contains("clipboard text: inside"))
  }

  /// Catches a refused request that spends the run's one request. A list past the bounds and a
  /// malformed one are answered `bad-argument`, and the run's next request reaches the panel.
  func testARequestRefusedForItsListCanBeSentAgainInTheSameRun() async throws {
    let tooMany = (0..<33).map { "/Volumes/d\($0)" }
    let anchor = try await startAnchor([
      request(tooMany), #"request:{"type":"request-read","directories":"/a"}"#,
      request([scopePath]),
    ])

    await waitUntil("the request reaches the panel") { !anchor.permissions.rows.isEmpty }

    XCTAssertEqual(anchor.log.filter { $0 == "got error bad-argument" }.count, 2)
    XCTAssertEqual(anchor.attachment.readState, .pending)
  }

  /// Catches a full panel that spends the run's one request. The driver is told `busy`, the run
  /// holds no request, so the one it sends again may reach the panel once the user answers some.
  func testAFullPanelAnswersBusyAndTheRequestCanBeSentAgain() async throws {
    let gate = base.appendingPathComponent("gate")
    let anchor = try await startAnchor([
      "wait:\(gate.path)", request([scopePath]),
    ])

    await waitUntil("the driver runs") { anchor.attachment.channel?.isConnected == true }

    let requester = PermissionRequests.Requester.driver(
      window: anchor.controller.scriptWindowID, pane: anchor.pane.rawValue,
      run: anchor.attachment.run)

    for index in 0..<PermissionRequests.maxRowsPerRequester {
      _ = anchor.permissions.ask(
        PermissionRequests.Key(requester: requester, power: "filler-\(index)"),
        subject: "synthetic", title: "Read the clipboard", detail: "",
        sessionTitle: "Allow for This Run"
      ) { _ in }
    }

    try Data().write(to: gate)

    await waitUntil("the driver is told the panel is full") {
      anchor.log.contains("got error busy")
    }

    XCTAssertEqual(anchor.attachment.readState, DriverReadState.none)
    XCTAssertEqual(anchor.permissions.rows.count, PermissionRequests.maxRowsPerRequester)
  }

  /// Catches a revoke that leaves the badge, the grant, or the reads in place, one that tells the
  /// driver nothing, and a later path command that blames the path. The anchor offers Revoke for a
  /// driver whose only grant is the read. The driver is told, keeps its channel, and a path command
  /// after the revoke says the grant ended. A request after it is refused for the revoke.
  func testRevokingAtTheAnchorEndsTheGrantTellsTheDriverAndKeepsTheChannel() async throws {
    let gate = base.appendingPathComponent("later")
    let early = base.appendingPathComponent("early")
    let anchor = try await startAnchor([
      request([scopePath]), "wait:\(early.path)", read("a.txt"), "wait:\(gate.path)", read("a.txt"),
      request([scopePath]),
    ])

    try await allow(anchor)
    try Data().write(to: early)

    let applet = try XCTUnwrap(anchor.controller.paneArea.applet(for: anchor.pane) as? PathsFixture)

    await waitUntil("the first read is delivered") { !applet.lastArguments.isEmpty }

    let mark = try XCTUnwrap(anchor.controller.paneArea.paneView(for: anchor.pane)?.controlMark)

    XCTAssertEqual(mark.reads?.directories, [scopePath])
    XCTAssertEqual(mark.reads?.more, 0)
    XCTAssertTrue(mark.controllers.count == 1, "\(mark.controllers)")
    XCTAssertTrue(anchor.controller.canRevokeController(anchor.pane))

    let menu = try XCTUnwrap(anchor.controller.paneArea.paneView(for: anchor.pane)).controlMenu()
    let titles = menu.items.map(\.title)

    XCTAssertTrue(titles.contains { $0.hasPrefix("Files read for perl (driver") }, "\(titles)")
    XCTAssertTrue(titles.contains(scopePath), "\(titles)")
    XCTAssertEqual(menu.items.first { $0.title == "Revoke All Controllers" }?.isEnabled, true)

    anchor.controller.revokeController(anchor.pane)

    XCTAssertTrue(anchor.attachment.revoked)
    XCTAssertEqual(anchor.attachment.readState, .ended)
    XCTAssertNil(anchor.attachment.readGrant)
    XCTAssertFalse(anchor.controller.canRevokeController(anchor.pane))
    XCTAssertNil(anchor.controller.paneArea.paneView(for: anchor.pane)?.controlMark?.reads)

    try Data().write(to: gate)

    await waitUntil("the driver hears the end and both refusals", detail: "\(anchor.log)") {
      anchor.log.contains("read state: ended revoked") && messages(anchor).count == 2
    }

    XCTAssertTrue(messages(anchor).contains { $0.contains("grant ended") }, "\(messages(anchor))")
    XCTAssertTrue(messages(anchor).contains { $0.contains("You revoked") }, "\(messages(anchor))")
    XCTAssertFalse(
      messages(anchor).contains { $0.contains("cannot read that path") }, "\(messages(anchor))")
    XCTAssertEqual(anchor.attachment.channel?.isConnected, true)
    XCTAssertEqual(anchor.log.filter { $0.hasPrefix("got read") }.count, 1)
    XCTAssertEqual(anchor.log.filter { $0 == "clipboard text: inside" }.count, 1, "\(anchor.log)")
  }

  /// Catches a run's end that leaves the grant or its waiting request behind.
  func testTheEndOfARunTakesTheGrantAndTheWaitingRequest() async throws {
    let granted = try await startAnchor([request([scopePath])])

    try await allow(granted)
    granted.attachment.channel?.close()

    await waitUntil("the run ends") {
      if case .ended? = granted.controller.execAttachments[granted.pane]?.state { return true }
      return false
    }

    XCTAssertEqual(granted.attachment.readState, DriverReadState.none)
    XCTAssertNil(granted.attachment.readGrant)

    let waiting = try await startAnchor([request([scopePath])])

    await waitUntil("the request reaches the panel") { !waiting.permissions.rows.isEmpty }

    waiting.attachment.channel?.close()

    await waitUntil("the run ends") {
      if case .ended? = waiting.controller.execAttachments[waiting.pane]?.state { return true }
      return false
    }

    XCTAssertTrue(waiting.permissions.rows.isEmpty)
    XCTAssertEqual(waiting.attachment.readState, DriverReadState.none)
  }

  /// Catches a pane close that leaves the grant standing. The attachment goes with the pane, and
  /// what it still holds for a command that waits is nothing.
  func testClosingThePaneEndsTheGrantAtOnce() async throws {
    let anchor = try await startAnchor([request([scopePath])])

    try await allow(anchor)

    let attachment = anchor.attachment

    XCTAssertNotNil(attachment.readAccess.scope)

    anchor.controller.openPane(.terminalShell, axis: .row)
    anchor.controller.closePane(anchor.pane, appletEnded: false)

    XCTAssertNil(anchor.controller.execAttachments[anchor.pane])
    XCTAssertNil(attachment.readGrant)
    XCTAssertEqual(attachment.readAccess, .none)
  }

  /// Catches a queued read that still opens after the grant ends. The command waits in a dispatcher
  /// the test steps by hand, the user revokes, and the delivery fails the read with the one answer
  /// for an unreadable path. The applet never sees a file.
  func testAReadQueuedBeforeARevokeFailsAtDelivery() async throws {
    var turns: [@MainActor () -> Void] = []
    let gate = base.appendingPathComponent("go")
    let fixture = try makeFixture()

    fixture.nextApplet = { PathsFixture() }

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    controller.dispatcher = ControlDispatcher { turns.append($0) }

    let declaration = try ExecDeclaration(
      arguments: ExecTestDriver.arguments(
        "declare", type: PathsFixture.typeID,
        [request([scopePath]), "wait:\(gate.path)", read("a.txt")]),
      directory: scopePath, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    await waitUntil("the request reaches the panel") {
      !fixture.windows.permissionRequests.rows.isEmpty
    }

    fixture.windows.permissionRequests.decide(
      try XCTUnwrap(fixture.windows.permissionRequests.rows.first?.id), .allowForSession)

    await waitUntil("the grant stands") { controller.execAttachments[pane]?.readGrant != nil }
    turns.removeAll()

    try Data().write(to: gate)

    await waitUntil("the read waits in the queue") { controller.dispatcher.queuedCount == 1 }

    controller.revokeController(pane)

    let applet = try XCTUnwrap(controller.paneArea.applet(for: pane) as? PathsFixture)

    for body in turns { body() }

    await waitUntil("the driver hears the refusal") {
      history(controller).contains("got error refused")
    }

    XCTAssertEqual(applet.lastArguments, [:])
    XCTAssertFalse(history(controller).contains("clipboard text: inside"))
  }

  /// Catches walks that pile up without a bound. A driver run holds at most as many walks as the
  /// window allows. The ones past it fail as an unreadable path does, at once, and the ones running
  /// finish when they are released.
  func testAWalkBoundHoldsPerDriverRun() async throws {
    let fixture = try makeFixture()

    fixture.nextApplet = { PathsFixture() }

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let release = DispatchSemaphore(value: 0)

    let inScope = WindowScripting.scopedOpener(over: liveLookupPool())

    controller.maxDriverWalks = 2
    controller.scopedOpener = { path, scope in
      await held(by: release)

      return await inScope(path, scope)
    }

    let declaration = try ExecDeclaration(
      arguments: ExecTestDriver.arguments(
        "declare", type: PathsFixture.typeID,
        [request([scopePath]), read("a.txt"), read("a.txt"), read("a.txt")]),
      directory: scopePath, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    await waitUntil("the request reaches the panel") {
      !fixture.windows.permissionRequests.rows.isEmpty
    }

    fixture.windows.permissionRequests.decide(
      try XCTUnwrap(fixture.windows.permissionRequests.rows.first?.id), .allowForSession)

    await waitUntil("the third walk is refused") {
      history(controller).contains(
        "error message: That path could not be checked. Too many earlier paths are still being "
          + "looked up.")
    }

    XCTAssertEqual(history(controller).filter { $0 == "clipboard text: inside" }.count, 0)

    release.signal()
    release.signal()

    await waitUntil("the two running walks finish") {
      history(controller).filter { $0 == "clipboard text: inside" }.count == 2
    }

    XCTAssertEqual(controller.execAttachments[pane]?.walks.running, 0)
  }

  // MARK: A driver that lays out a group

  private func groupLayout() -> String {
    #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"fixture-paths","control":"remote-controlled"}]}"#
  }

  /// Catches a member command that skips the opener. A command to a member of the driver's group
  /// that names a path reads inside the scope, as the driver's own pane's does, and a path outside
  /// the scope fails with the one answer.
  func testAMemberCommandThatNamesAPathReadsInsideTheScope() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let readFile =
      #"{"leaf":1,"applet":"fixture-paths","schema":[0,0],"name":"read-file","arguments":{"path":"a.txt"}}"#
    let outside =
      #"{"leaf":1,"applet":"fixture-paths","schema":[0,0],"name":"read-file","arguments":{"path":"\#(base.path)/outside/s.txt"}}"#
    let ask =
      #"{"type":"request-read","await":true,"directories":["\#(scopePath)"]}"#

    controller.enableRemoteControl(pane)

    let declaration = try ExecDeclaration(
      arguments: ExecTestDriver.arguments(
        "layout", type: SlidesFixture.typeID, [groupLayout(), ask, readFile, outside]),
      directory: scopePath, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    let launches = fixture.windows.launchAuthority

    launches.decide(try XCTUnwrap(launches.requests.first?.id), .allowOnce)

    await waitUntil("the request reaches the panel") {
      !fixture.windows.permissionRequests.rows.isEmpty
    }

    fixture.windows.permissionRequests.decide(
      try XCTUnwrap(fixture.windows.permissionRequests.rows.first?.id), .allowForSession)

    await waitUntil(
      "the member reads and the outside path fails", detail: "\(history(controller))"
    ) {
      history(controller).contains("clipboard text: inside")
        && history(controller).contains("error message: uniterm cannot read that path for you")
    }
  }

  /// Catches a request that waits when Revoke lands and still grants, and one sent after the
  /// revoke that reaches the panel. The driver owns a group, so its member offers the revoke. The
  /// waiting request leaves the panel and is answered ended, and the next is refused for the
  /// revoke.
  func testARequestWaitingWhenRevokeLandsNeverGrants() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let ask =
      #"{"type":"request-read","await":true,"directories":["\#(scopePath)"]}"#

    controller.enableRemoteControl(pane)

    let declaration = try ExecDeclaration(
      arguments: ExecTestDriver.arguments(
        "layout", type: SlidesFixture.typeID, [groupLayout(), ask, ask]),
      directory: scopePath, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    let launches = fixture.windows.launchAuthority

    launches.decide(try XCTUnwrap(launches.requests.first?.id), .allowOnce)

    await waitUntil("the request waits beside the published layout") {
      controller.paneIDs.count == 2 && !fixture.windows.permissionRequests.rows.isEmpty
    }

    controller.revokeController(try XCTUnwrap(controller.paneIDs.last))

    await waitUntil("the driver hears both answers", detail: "\(history(controller))") {
      history(controller).filter { $0 == "got error refused" }.count == 2
    }

    let texts = history(controller).filter { $0.hasPrefix("error message:") }

    XCTAssertTrue(texts[0].contains("ended before you answered"), "\(texts)")
    XCTAssertTrue(texts[1].contains("revoked"), "\(texts)")
    XCTAssertTrue(fixture.windows.permissionRequests.rows.isEmpty)
    XCTAssertNil(controller.execAttachments[pane]?.readGrant)
    XCTAssertFalse(history(controller).contains { $0.hasPrefix("got read") })
  }

  // MARK: Read access in replies and events

  private var seen: String { #"command:{"name":"seen"}"# }

  private func paths(_ anchor: Anchor) throws -> PathsFixture {
    try XCTUnwrap(anchor.controller.paneArea.applet(for: anchor.pane) as? PathsFixture)
  }

  /// Catches a reply or an event built with the empty access while the driver holds a grant, and
  /// one built with the grant after it ended. Three commands reach the driver's own pane: one before
  /// the user answers, one under the grant, and one after a revoke. The first and the last are given
  /// the empty access, and the second the attachment's. The pane's events are built with the same
  /// access, and the driver keeps its channel.
  func testAnOwnPaneCommandAndTheEventsCarryTheAccessTheDriverHoldsNow() async throws {
    let gate = base.appendingPathComponent("later")
    let anchor = try await startAnchor([
      seen, request([scopePath]), seen, "wait:\(gate.path)", seen,
    ])
    let applet = try paths(anchor)

    await waitUntil("the first command is delivered") { applet.accesses.count == 1 }

    XCTAssertEqual(applet.accesses[0], .none, "a command sent before the answer held a scope")
    XCTAssertEqual(applet.events.access, .none)

    try await allow(anchor)
    await waitUntil("the second command is delivered") { applet.accesses.count == 2 }

    let held = anchor.attachment.readAccess

    XCTAssertEqual(applet.accesses[1], held)
    XCTAssertEqual(held.scope?.directories, [scopePath])
    XCTAssertEqual(applet.events.access, held)

    anchor.controller.revokeController(anchor.pane)

    XCTAssertEqual(applet.events.access, .none, "an event after the revoke carried the scope")

    try Data().write(to: gate)
    await waitUntil("the third command is delivered") { applet.accesses.count == 3 }

    XCTAssertEqual(applet.accesses[2], .none)
    XCTAssertEqual(anchor.attachment.channel?.isConnected, true)
  }

  /// Catches a driver that never asked, one denied, and one whose request waits being given more
  /// than the empty access at the own-pane site and on its events. Each is what it got before a
  /// driver could ask.
  func testADriverWithNoGrantIsGivenTheEmptyAccess() async throws {
    let never = try await startAnchor([seen])
    let neverApplet = try paths(never)

    await waitUntil("the command is delivered") { neverApplet.accesses.count == 1 }

    XCTAssertEqual(neverApplet.accesses, [.none])
    XCTAssertEqual(neverApplet.events.access, .none)

    let denied = try await startAnchor([request([scopePath]), seen])
    let deniedApplet = try paths(denied)

    await waitUntil("the request reaches the panel") { !denied.permissions.rows.isEmpty }

    XCTAssertEqual(deniedApplet.events.access, .none, "a request that waits held a scope")

    denied.permissions.decide(try XCTUnwrap(denied.permissions.rows.first?.id), .deny)
    await waitUntil("the command after the denial is delivered") {
      deniedApplet.accesses.count == 1
    }

    XCTAssertEqual(deniedApplet.accesses, [.none])
    XCTAssertEqual(deniedApplet.events.access, .none)
  }

  /// Catches a member command that skips the attachment's access. A command to a pane of the
  /// driver's group is given the empty access before the user answers and the attachment's after
  /// it. A revoked driver cannot command a member, so the end of the grant is the own pane's test.
  func testAMemberCommandCarriesTheAccessTheDriverHoldsNow() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let seenMember =
      #"{"leaf":1,"applet":"fixture-paths","schema":[0,0],"name":"seen","arguments":{}}"#
    let ask = #"{"type":"request-read","await":true,"directories":["\#(scopePath)"]}"#

    controller.enableRemoteControl(pane)

    let declaration = try ExecDeclaration(
      arguments: ExecTestDriver.arguments(
        "layout", type: SlidesFixture.typeID, [groupLayout(), seenMember, ask, seenMember]),
      directory: scopePath, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    let launches = fixture.windows.launchAuthority

    launches.decide(try XCTUnwrap(launches.requests.first?.id), .allowOnce)

    await waitUntil("the request waits beside the published layout") {
      controller.paneIDs.count == 2 && !fixture.windows.permissionRequests.rows.isEmpty
    }

    let member = try XCTUnwrap(
      controller.paneArea.applet(for: try XCTUnwrap(controller.paneIDs.last)) as? PathsFixture)

    await waitUntil("the first command is delivered") { member.accesses.count == 1 }

    XCTAssertEqual(member.accesses[0], .none)

    fixture.windows.permissionRequests.decide(
      try XCTUnwrap(fixture.windows.permissionRequests.rows.first?.id), .allowForSession)

    await waitUntil("the second command is delivered", detail: "\(history(controller))") {
      member.accesses.count == 2
    }

    let held = try XCTUnwrap(controller.execAttachments[pane]).readAccess

    XCTAssertEqual(member.accesses[1], held)
    XCTAssertEqual(held.scope?.directories, [scopePath])
  }

  /// Catches a scope written through a link that holds no path the pane reports. The directories'
  /// links resolve once, off the main thread, when the user is asked. A scope given as a link to the
  /// scope folder carries that real path in the access every reply and event is built with, so a
  /// path under the real folder is shown to the driver.
  ///
  /// This proves the resolved path reaches the access. It does not prove the thread the walk ran
  /// on, which the code fixes with a detached task.
  func testAScopeGivenThroughALinkResolvesToItsRealPathInTheAccess() async throws {
    let link = base.appendingPathComponent("link")

    try FileManager.default.createSymbolicLink(
      atPath: link.path, withDestinationPath: scopePath)

    let anchor = try await startAnchor([request([link.path]), seen])
    let applet = try paths(anchor)

    try await allow(anchor)
    await waitUntil("the command is delivered") { applet.accesses.count == 1 }

    let held = try XCTUnwrap(applet.lastAccess)

    let real = try XCTUnwrap(realpath(scopePath, nil).map { String(cString: $0) })

    XCTAssertEqual(held.resolvedDirectories, [link.path: real])
    XCTAssertEqual(held.scope?.directories, [link.path])
    XCTAssertTrue(held.mayShow(source: real + "/trip/b.txt"), "a path under the real folder")
    XCTAssertFalse(held.mayShow(source: base.path + "/outside/s.txt"))
    XCTAssertEqual(applet.events.access, held)
  }

  /// Catches a driver whose find is answered with the empty access whatever it holds. The find
  /// reply redacts a file pane's source, so a driver that holds the scope finds the pane that shows
  /// a file under it, as a controller with that scope does, and one that does not hold it never
  /// learns the file.
  func testAFindReplyIsBuiltWithTheDriversAccess() async throws {
    let find = #"request:{"type":"find","subject":"panes"}"#
    let file = scopePath + "/a.txt"
    let showing: () -> any Applet = {
      let applet = PathsFixture()

      applet.userFileSource = file

      return applet
    }
    let held = try await startAnchor([request([scopePath]), find], applet: showing)
    let unheld = try await startAnchor([find], applet: showing)

    try await allow(held)

    await waitUntil("both finds are answered") {
      held.log.contains { $0.hasPrefix("found:") } && unheld.log.contains { $0.hasPrefix("found:") }
    }

    let seeing = held.log.first { $0.hasPrefix("found:") } ?? ""
    let blind = unheld.log.first { $0.hasPrefix("found:") } ?? ""

    XCTAssertTrue(seeing.contains(#""title":"Paths fixture""#), seeing)
    XCTAssertTrue(blind.contains(#""title":"""#), blind)
    XCTAssertFalse(blind.contains("Paths fixture"), blind)
  }

  /// Catches a wait that answers after the grant it started under ended, in a real driver's own
  /// pane. A `wait-for-notes` sent under the grant waits in the dispatcher. A revoke fails it with
  /// the grant-ended error, the applet drops it, and the driver keeps its channel. A note set
  /// later answers only itself, so the wait is never answered with its result.
  func testAWaitStartedUnderTheGrantFailsAfterARevokeAndTheChannelStays() async throws {
    let gate = base.appendingPathComponent("later")
    let wait = #"command:{"name":"wait-for-notes","arguments":{"contains":"go"}}"#
    let set = #"command:{"name":"set-notes","arguments":{"text":"go"}}"#
    let anchor = try await startAnchor(
      [request([scopePath]), wait, "wait:\(gate.path)", set], type: NotesFixture.typeID,
      applet: { NotesFixture() })
    let notes = try XCTUnwrap(
      anchor.controller.paneArea.applet(for: anchor.pane) as? NotesFixture)

    try await allow(anchor)
    await waitUntil("the wait is held") { notes.waitingCount == 1 }

    anchor.controller.revokeController(anchor.pane)

    XCTAssertEqual(notes.cancelledWaits, 1)
    XCTAssertEqual(notes.waitingCount, 0)
    XCTAssertEqual(anchor.attachment.channel?.isConnected, true)

    try Data().write(to: gate)
    await waitUntil("the wait fails", detail: "\(anchor.log)") { !messages(anchor).isEmpty }

    XCTAssertTrue(messages(anchor)[0].contains("grant ended"), "\(messages(anchor))")

    await waitUntil("the later note is answered") { notes.text == "go" }
    await waitUntil("the driver hears that answer", detail: "\(anchor.log)") {
      anchor.log.filter { $0 == "got reply" }.count == 2
    }

    XCTAssertEqual(messages(anchor).count, 1, "a second failure reached the driver")
    XCTAssertEqual(anchor.log.filter { $0 == "got error refused" }.count, 1)
  }

  // MARK: A driver's save of a browser member's tabs

  /// Catches a driver's waiting `wait-save` that a run's end or a revoke fails as refused, though the
  /// wait carries nothing the grant gave it. A driver holding a read grant lays out a browser
  /// member, saves its tabs, and waits on the handle. The browser ends the save and dismisses the
  /// panel once.
  ///
  /// A revoke keeps the driver's channel, so the driver hears the wait fail as ended. A run's end
  /// closes the channel, so no answer reaches the driver to read its kind. Each leg also watches
  /// the wait itself. The dispatcher must leave it to the browser, which fails it as ended, and
  /// never cancel it first.
  func testADriversWaitSaveIsEndedByTheBrowserWhenItsRunEndsOrIsRevoked() async throws {
    let layout =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"browser","control":"remote-controlled"}]}"#
    let ask = #"{"type":"request-read","await":true,"directories":["\#(scopePath)"]}"#
    let save =
      #"{"leaf":1,"applet":"browser","schema":[0,0],"name":"save-tabs","arguments":{},"await":true}"#
    let wait =
      #"{"leaf":1,"applet":"browser","schema":[0,0],"name":"wait-save","arguments":{"handle":"s1"}}"#

    for leg in ["run end", "revoke"] {
      let fixture = try makeFixture()
      let panel = WindowSavePanel()

      fixture.opensRealBrowser = true
      fixture.browserSavePanel = panel.present

      let controller = try fixture.openWindow()
      let pane = controller.focusedPane

      controller.enableRemoteControl(pane)

      let declaration = try ExecDeclaration(
        arguments: ExecTestDriver.arguments(
          "layout", type: SlidesFixture.typeID, [layout, ask, save, wait]),
        directory: scopePath, environmentKeys: [])

      try controller.declareExecDriver(declaration, for: pane)
      await controller.runSettled(pane)

      let launches = fixture.windows.launchAuthority

      launches.decide(try XCTUnwrap(launches.requests.first?.id), .allowOnce)

      await waitUntil("\(leg): the request reaches the panel", detail: "\(history(controller))") {
        !fixture.windows.permissionRequests.rows.isEmpty
      }

      fixture.windows.permissionRequests.decide(
        try XCTUnwrap(fixture.windows.permissionRequests.rows.first?.id), .allowForSession)

      await waitUntil("\(leg): the wait is held", detail: "\(history(controller))") {
        panel.shown == 1 && controller.dispatcher.pendingCount == 1
      }

      XCTAssertNotNil(controller.execAttachments[pane]?.readGrant, leg)

      let member = try XCTUnwrap(controller.paneIDs.last)
      let browser = try XCTUnwrap(controller.paneArea.applet(for: member) as? BrowserApplet)
      let held = try XCTUnwrap(browser.services.saveHandles.entry("s1")?.waiting, leg)
      var cancelled = false
      let release = held.onCancel

      held.onCancel = {
        cancelled = true
        release?()
      }

      if leg == "revoke" {
        controller.revokeController(member)

        await waitUntil("\(leg): the driver hears the wait fail", detail: "\(history(controller))")
        {
          history(controller).contains { $0.hasPrefix("got error") }
        }

        let texts = history(controller).filter { $0.hasPrefix("error message:") }

        XCTAssertEqual(
          history(controller).filter { $0.hasPrefix("got error") }, ["got error ended"],
          "\(leg): \(texts)")
      } else {
        controller.execAttachments[pane]?.channel?.close()

        await waitUntil("\(leg): the run ends") {
          if case .ended? = controller.execAttachments[pane]?.state { return true }
          return false
        }
      }

      XCTAssertFalse(
        cancelled, "\(leg): the dispatcher failed the wait before the browser ended it")
      XCTAssertTrue(held.isSettled, leg)
      XCTAssertEqual(controller.dispatcher.pendingCount, 0, leg)
      XCTAssertEqual(panel.dismissals, 1, leg)
    }
  }

  // MARK: A driver's image pane

  /// A folder of two images in the scope, with a link to an image outside it, and a text file and
  /// an image outside the scope. The fixture's paths are real, so the pane reports them as written.
  private func pictures() throws -> (folder: URL, outside: URL) {
    let folder = base.appendingPathComponent("scope/pics", isDirectory: true)
    let outside = base.appendingPathComponent("outside", isDirectory: true)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    for name in ["a.png", "b.png"] {
      try ImageFixtures.write(ImageFixtures.png(), named: name, in: folder)
    }

    try ImageFixtures.write(ImageFixtures.png(width: 40, height: 40), named: "o.png", in: outside)
    try Data("not an image".utf8).write(to: outside.appendingPathComponent("notes.txt"))
    try FileManager.default.createSymbolicLink(
      atPath: folder.appendingPathComponent("link.png").path,
      withDestinationPath: outside.appendingPathComponent("o.png").path)

    return (folder, outside)
  }

  /// An image pane that decodes through the helper built beside the tests.
  private func imagePane() -> () -> any Applet {
    let start = scopePath

    return {
      ImageViewerApplet(
        startDirectory: start,
        settings: HelperSettings(location: HelperLocation(url: ImageFixtures.packageHelper())),
        helperBudget: .shared, bitmapBudget: .shared, directories: .testing(), sources: .testing())
    }
  }

  private func viewer(_ anchor: Anchor) throws -> ImageViewerApplet {
    try XCTUnwrap(anchor.controller.paneArea.applet(for: anchor.pane) as? ImageViewerApplet)
  }

  private func settle(_ name: String, _ arguments: String = "{}") -> String {
    #"settle:{"name":"\#(name)","arguments":\#(arguments)}"#
  }

  private func show(_ path: String) -> String {
    settle("show", #"{"path":"\#(path)"}"#)
  }

  /// What each settled wait answered, oldest first, as JSON text.
  private func settled(_ anchor: Anchor) -> [String] {
    anchor.log.filter { $0.hasPrefix("settled: ") }.map { String($0.dropFirst(9)) }
  }

  /// Catches a driver's read grant that never reaches the image viewer, a command that names no
  /// tab acting on a tab uniterm picked, a step onto a link out of the scope, and an outside path
  /// that tells its cause apart. A real driver asks for a pictures folder, the user allows it, and
  /// the driver drives its own image pane.
  ///
  /// A step with no tab is refused before it reaches the pane. A show of the folder settles on
  /// its first image with the path, the index, the count, and the partial flag, and so does a step
  /// once the listing ends, in the reply and the event alike. The step onto the link is skipped,
  /// and no path outside the scope reaches the driver. Outside the scope, a show of an image the
  /// driver may not read, a text file, and a missing path each get the one error. A show of a file
  /// in the scope lists the file's folder beside it, so a step finds its siblings.
  ///
  /// The read grant, the redaction, and the tab rule were built before this test. It pins them for
  /// a real driver and a real image pane.
  func testADriverHoldingAGrantShowsAndStepsItsImagePaneByTab() async throws {
    let (folder, outside) = try pictures()
    let noTab =
      #"request:{"type":"command","name":"next","pane-id":"@own","applet":"image-viewer","schema":[0,0],"arguments":{}}"#
    let anchor = try await startAnchor(
      [
        request([folder.path]), noTab, show(folder.path), "listed", settle("next"),
        settle("last"), show(outside.appendingPathComponent("o.png").path),
        show(outside.appendingPathComponent("notes.txt").path),
        show(outside.appendingPathComponent("none.png").path),
        show(folder.appendingPathComponent("b.png").path), "listed", settle("first"),
      ], type: ImageViewerDescription.typeID, applet: imagePane())

    try await allow(anchor)

    let pane = try viewer(anchor)

    await waitUntil("every command is answered", detail: "\(anchor.log)") {
      messages(anchor).count == 4 && settled(anchor).count == 5
    }

    let refusals = messages(anchor)

    XCTAssertTrue(refusals[0].contains("has tabs, so the next command names one"), "\(refusals)")
    XCTAssertEqual(
      Array(refusals.dropFirst()),
      Array(repeating: "error message: uniterm cannot read that path for you", count: 3))

    // The temporary folder lies under a link, so the scope is written through it. The pane reports
    // the real path, which the driver's resolved scope still holds.
    let real = try XCTUnwrap(realpath(folder.path, nil).map { String(cString: $0) })
    let replies = settled(anchor)

    XCTAssertTrue(replies[0].contains(#""index":0"#), replies[0])
    XCTAssertTrue(replies[0].contains(#""path":"\#(real)/a.png""#), replies[0])
    XCTAssertTrue(replies[0].contains(#""count":"#) && replies[0].contains(#""partial":"#))
    XCTAssertEqual(
      replies[1],
      #"{"count":3,"index":1,"outside-scope":false,"partial":false,"path":"\#(real)/b.png","state":"shown"}"#
    )
    XCTAssertEqual(replies[2], #"{"state":"superseded"}"#, "the step onto the link showed it")
    XCTAssertTrue(replies[3].contains(#""path":"\#(real)/b.png""#), replies[3])
    XCTAssertEqual(
      replies[4],
      #"{"count":3,"index":0,"outside-scope":false,"partial":false,"path":"\#(real)/a.png","state":"shown"}"#,
      "a file's siblings did not list")
    XCTAssertNotEqual(pane.selected.committedName, "link.png")

    let events = anchor.log.filter { $0.hasPrefix("event data:") }

    XCTAssertTrue(
      events.contains { $0.contains(#""index":1"#) && $0.contains("\(real)/b.png") }, "\(events)")
    XCTAssertFalse(
      anchor.log.contains { $0.contains("/outside/") },
      "a path outside the scope reached the driver")
  }

  /// Catches a driver told what a folder outside its scope holds, through a step or an event. The
  /// driver holds a grant for the pictures folder, and the user opens the outside folder in the
  /// driver's pane. Each step the driver sends is refused with the one error, and every event it
  /// hears says only that the image is outside its scope.
  ///
  /// This pins what the redaction built before it does for a real driver.
  func testAPaneWhoseSourceIsOutsideTheDriversScopeTellsItNothing() async throws {
    let (folder, outside) = try pictures()
    let opened = base.appendingPathComponent("opened")
    let anchor = try await startAnchor(
      [request([folder.path]), "wait:\(opened.path)", settle("next"), settle("first")],
      type: ImageViewerDescription.typeID, applet: imagePane())

    try await allow(anchor)

    let pane = try viewer(anchor)

    try pane.replaceSource(with: outside, startDirectory: outside.path)

    await waitUntil("the user's folder shows and is listed") {
      pane.selected.committedName == "o.png" && pane.selected.listing.isComplete
    }

    try Data().write(to: opened)

    await waitUntil("both steps are refused", detail: "\(anchor.log)") {
      messages(anchor).count == 2
    }

    XCTAssertEqual(
      messages(anchor),
      Array(repeating: "error message: uniterm cannot read that path for you", count: 2))

    let events = anchor.log.filter { $0.hasPrefix("event data:") }

    XCTAssertFalse(events.isEmpty, "the driver heard nothing of what the pane shows")

    for event in events {
      XCTAssertTrue(event.contains(#""outside-scope":true"#), event)
      XCTAssertFalse(event.contains("o.png"), event)
    }
  }

  /// The words the image pane posts when a driver's grant ends while its folder still lists.
  private static let notListedToTheEnd = "was not listed to the end"

  /// A driver whose image pane shows a folder of three images under its grant, with the folder's
  /// scan held on `release` before its third batch. The show has settled on the first image, and the
  /// listing still runs for the driver.
  private func driverListingAFolder(release: DispatchSemaphore) async throws -> Anchor {
    let folder = base.appendingPathComponent("scope/held", isDirectory: true)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    for name in ["a.png", "b.png", "c.png"] {
      try ImageFixtures.write(ImageFixtures.png(), named: name, in: folder)
    }

    // Every scan of the folder holds, since a folder show scans aside before the tab's own scan.
    let held = OSAllocatedUnfairLock(initialState: false)
    let pace = ScanPace(
      batchSize: 1,
      beforeBatch: { batch in
        guard batch == 2 else { return }

        held.withLock { $0 = true }
        release.wait()
        release.signal()
      })
    let start = scopePath
    let anchor = try await startAnchor(
      [request([folder.path]), show(folder.path)], type: ImageViewerDescription.typeID,
      applet: {
        ImageViewerApplet(
          startDirectory: start,
          settings: HelperSettings(location: HelperLocation(url: ImageFixtures.packageHelper())),
          helperBudget: .shared, bitmapBudget: .shared, scanPace: pace, directories: .testing(),
          sources: .testing())
      })

    try await allow(anchor)

    let tab = try viewer(anchor).selected

    await waitUntil("the show settles while the folder still lists", detail: "\(anchor.log)") {
      settled(anchor).count == 1 && held.withLock { $0 } && tab.scanTask != nil
    }

    XCTAssertTrue(settled(anchor).first?.contains(#""partial":true"#) == true, "\(settled(anchor))")
    XCTAssertNotNil(tab.drivenLoad, "the listing is no longer the driver's")

    return anchor
  }

  /// Catches the user's own close of a driver's image pane read as the end of the driver's grant.
  /// The close ends the driver's attachment before the applet closes, so the grant's end reached a
  /// tab that still listed, and the window's status said the folder "was not listed to the end"
  /// for a pane the user had just closed.
  func testClosingADriversImagePaneMidListingPostsNoGrantEndedNotice() async throws {
    let release = DispatchSemaphore(value: 0)

    defer { release.signal() }

    let anchor = try await driverListingAFolder(release: release)

    anchor.controller.openPane(.terminalShell, axis: .row)
    anchor.controller.closePane(anchor.pane, appletEnded: false)

    XCTAssertNil(anchor.controller.execAttachments[anchor.pane], "the pane did not close")
    XCTAssertFalse(
      history(anchor.controller).contains { $0.contains("read grant ended") },
      "\(history(anchor.controller))")
  }

  /// Catches a fix for the close that also silences a real end of the grant. The user revokes the
  /// driver while its folder still lists in a pane that stays open, and the window's status says
  /// once that the folder was not listed to the end.
  func testRevokingADriverMidListingStillSaysTheFolderWasNotListedToTheEnd() async throws {
    let release = DispatchSemaphore(value: 0)

    defer { release.signal() }

    let anchor = try await driverListingAFolder(release: release)
    let tab = try viewer(anchor).selected

    anchor.controller.revokeController(anchor.pane)

    XCTAssertNil(tab.scanTask, "the listing still runs after the grant ended")
    XCTAssertEqual(
      history(anchor.controller).filter { $0.contains(Self.notListedToTheEnd) }.count, 1,
      "\(history(anchor.controller))")
  }

  /// Catches a badge that lists past its bound. A grant of eleven directories names eight and
  /// counts three.
  func testTheBadgeNamesEightDirectoriesAndCountsTheRest() throws {
    let mark = PaneControlMark.ReadTaking(
      controller: "perl (driver 1, PID 7)", directories: (0..<8).map { "/Volumes/d\($0)" }, more: 3)
    var shown = PaneControlMark(
      access: .disconnected, driver: .exec, owner: nil, inUnownedGroup: false, savedIntent: nil,
      enableAvailable: false, revokeAvailable: true)

    shown.reads = mark

    XCTAssertTrue(shown.summary.contains("and 3 more"), "\(shown.summary)")
    XCTAssertTrue(shown.summary.contains("Files read for perl (driver 1, PID 7)"))
  }

  /// Catches a request for a folder that could not be checked that reaches the panel by its
  /// written path, or that spends the run's one request. The driver is refused as failed, no row
  /// opens, and the same request reaches the panel once the folder answers.
  func testARequestForAFolderThatCannotBeCheckedIsRefusedAndMayBeSentAgain() async throws {
    let folders = SwitchedFolders()
    let anchor = try await startAnchor([], mode: "script", folders: folders)
    let scope = try ReadScope(approved: [scopePath + "/trip"])
    var replies: [Result<JSONValue, AppletCommandError>] = []

    func ask() {
      anchor.controller.driverRequestedRead(
        scope, attachment: anchor.attachment, run: anchor.attachment.run, pane: anchor.pane,
        drives: { true }, reply: { replies.append($0) })
    }

    folders.lose(scopePath + "/trip")
    ask()

    await waitUntil("the refusal") { !replies.isEmpty }

    guard case .failure(let refusal)? = replies.first else { return XCTFail("\(replies)") }

    XCTAssertEqual(refusal.code, .failed)
    XCTAssertEqual(refusal.message, MainWindowController.readNotChecked.message)
    XCTAssertTrue(anchor.permissions.rows.isEmpty, "an unchecked folder was put to the user")
    XCTAssertEqual(anchor.attachment.readState, DriverReadState.none)
    XCTAssertNil(anchor.attachment.readGrant)

    folders.find(scopePath + "/trip")
    ask()

    await waitUntil("the request reaches the panel") { !anchor.permissions.rows.isEmpty }
  }

  /// Catches a read grant that goes on reading through a folder that was real when the user allowed
  /// it and has since become a link.
  func testARealFolderThatBecomesALinkDuringTheRunIsNoLongerRead() async throws {
    let real = try XCTUnwrap(RealPath.of(scopePath).value)
    let folder = real + "/trip"
    let other = base.path + "/outside"
    let gate = base.path + "/gate"
    let anchor = try await startAnchor([
      request([folder]), settled(read(folder + "/b.txt")), "wait:" + gate, read(folder + "/s.txt"),
    ])

    try await allow(anchor)
    await waitUntil("the first read lands", detail: "\(anchor.log)") {
      anchor.log.contains("clipboard text: in the trip")
    }

    try FileManager.default.moveItem(atPath: folder, toPath: real + "/moved")
    try FileManager.default.createSymbolicLink(atPath: folder, withDestinationPath: other)
    FileManager.default.createFile(atPath: gate, contents: Data())

    await waitUntil("the second read is answered", detail: "\(anchor.log)") {
      !messages(anchor).isEmpty || anchor.log.filter { $0.hasPrefix("clipboard text:") }.count > 1
    }

    XCTAssertEqual(
      messages(anchor), ["error message: uniterm cannot read that path for you"],
      "the run read through a folder that became a link: \(anchor.log)")
  }

  /// Catches a row that names only the folder as the driver wrote it, when the approval covers the
  /// folder a link leads to.
  func testTheRowNamesTheFolderALinkLeadsTo() async throws {
    let link = base.appendingPathComponent("link")

    try FileManager.default.createSymbolicLink(
      at: link, withDestinationURL: base.appendingPathComponent("scope/trip"))

    let anchor = try await startAnchor([request([link.path])])

    await waitUntil("the request reaches the panel") { !anchor.permissions.rows.isEmpty }

    let row = try XCTUnwrap(anchor.permissions.rows.first)

    XCTAssertTrue(row.detail.contains("  " + link.path + "\n"), row.detail)
    XCTAssertTrue(
      row.detail.contains("which leads to /private" + scopePath + "/trip"), row.detail)
  }
}
