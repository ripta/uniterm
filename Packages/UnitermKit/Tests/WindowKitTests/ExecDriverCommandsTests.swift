import AppKit
import AppletFixtures
import AppletKit
import ControllerPackage
import ExecDriver
import ExecTestSupport
import PaneModel
import ScriptHost
import ScriptWire
import SourceAccess
import XCTest

@testable import WindowKit

/// A host for one connection that owns a group. It lists the connection's commands, records what it
/// is told of, and covers a launch when the test says so. It never touches a socket.
@MainActor
final class StandInAuthority: ControllerAuthority {
  var commands: [UInt64: [DeclaredCommand]] = [:]
  var covers = false
  private(set) var recorded: [(connection: UInt64, command: String, input: CommandInput)] = []

  func controllers(actingFrom window: UInt64, pane: NodeID) -> Set<UInt64> { [] }

  func controllers(actingIn window: UInt64) -> Set<UInt64> { [1] }

  func revokeControllers(_ ids: Set<UInt64>) {
    for id in ids { commands[id] = nil }
  }

  func controllerName(_ id: UInt64) -> String? { "Presenter, declared file (PID \(id))" }

  func controllerCommands(of connection: UInt64) -> [DeclaredCommand] { commands[connection] ?? [] }

  func recordCommandEvent(
    connection: UInt64, command: String, pane: String, window: String, input: CommandInput
  ) -> Bool {
    guard commands[connection]?.contains(where: { $0.name == command }) == true else {
      return false
    }

    recorded.append((connection, command, input))

    return true
  }

  /// A second approved folder, and how it is looked up. The real authority answers only once every
  /// approved folder has.
  var otherFolder: (path: String, resolve: FolderResolving)?

  /// The host launches the approval holds.
  var approval: Set<ControllerPermission> = []

  /// Where the launch's folder led when it was judged, when that is not where it was asked about.
  var judgedFolder: String?

  func coversLaunch(
    connection: UInt64, executable: String, directory: String, environmentKeys: [String]
  ) async -> LaunchCover? {
    if let otherFolder { _ = await otherFolder.resolve(otherFolder.path) }

    return covers ? LaunchCover(folder: judgedFolder ?? directory, approval: approval) : nil
  }

  func stillStands(_ cover: LaunchCover, connection: UInt64) -> Bool {
    covers && cover.approval.isSubset(of: approval)
  }
}

/// A view that takes the keyboard and records the keys that reach it.
private final class KeyedView: NSView {
  private(set) var received: [String] = []

  override var acceptsFirstResponder: Bool { true }

  override func keyDown(with event: NSEvent) {
    received.append(event.charactersIgnoringModifiers ?? "")
  }
}

/// A body that opts in to a controller's keys, with `content` as the view that holds the keyboard.
private final class OptedInBody: NSView, ControllerKeyBody {
  let content = KeyedView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))

  var controllerKeyContent: NSView? { content }

  override init(frame: NSRect) {
    super.init(frame: frame)
    addSubview(content)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// An exec driver's commands from the window's side, with a real driver process in a pane and the
/// real Pending Requests store. The driver declares its commands, the test answers the panel, and
/// the driver's own log shows what reached it.
///
/// These prove what the user's answer makes live, where it lists and takes keys, and what ends it.
/// They cannot prove the panel's look or real keyboard focus. The UI tests drive those.
@MainActor
final class ExecDriverCommandsTests: XCTestCase {
  private var savedMenu: NSMenu?

  override func setUp() async throws {
    savedMenu = NSApplication.shared.mainMenu
  }

  override func tearDown() async throws {
    NSApplication.shared.mainMenu = savedMenu
    MenuKeyMatch.isRemapped = MenuKeyMatch.hasUserKeyEquivalent
  }

  private static let declaration =
    #"{"commands":[{"name":"rerun","title":"Rerun","keys":["cmd-shift-r"]},{"name":"step","title":"Step"}]}"#

  private static let declarationFrame =
    #"{"type":"declare-commands","commands":[{"name":"rerun","title":"Rerun","keys":["cmd-shift-r"]},{"name":"step","title":"Step"}]}"#

  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line,
    detail: () -> String = { "" }, _ condition: () -> Bool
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

  /// What chrome and the palette call a driver's run: its program, its owner number, and its PID,
  /// built from the run's own numbers so a window that words it another way fails.
  private func driverName(_ attachment: ExecAttachment) -> String {
    guard let owner = attachment.owner, let pid = attachment.channel?.pid else {
      return "no driver runs here"
    }

    return "perl (driver \(owner.id), PID \(pid))"
  }

  private func keyEvent(
    _ characters: String, _ flags: NSEvent.ModifierFlags = [], in controller: MainWindowController
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: controller.window?.windowNumber ?? 0, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0))
  }

  private func rows(_ controller: MainWindowController) -> [PaletteEntry] {
    controller.contentController.commandPalette.entries.filter { $0.kind == .controller }
  }

  private func openPalette(_ controller: MainWindowController, on pane: NodeID, focus: NSView) {
    if controller.isPaletteVisible { controller.hideCommandPalette(restoringFocus: false) }

    controller.paneArea.focus(pane)
    XCTAssertEqual(controller.window?.makeFirstResponder(focus), true)
    controller.showCommandPalette()
  }

  // MARK: A driver at its own pane

  /// A driver attached to one pane, with the pane disconnected unless the test enables it.
  @MainActor
  private struct Anchor {
    let fixture: ExecPaneFixture
    let controller: MainWindowController
    let pane: NodeID
    let body: OptedInBody

    var permissions: PermissionRequests { fixture.windows.permissionRequests }

    var attachment: ExecAttachment { controller.execAttachments[pane]! }
  }

  private func startAnchor(
    _ rest: [String], mode: String = "declare", remoteControlled: Bool = false
  ) async throws -> Anchor {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let slides = try XCTUnwrap(fixture.slides(controller, pane))
    let body = OptedInBody(frame: NSRect(x: 0, y: 0, width: 80, height: 80))

    slides.view.addSubview(body)

    if remoteControlled { controller.enableRemoteControl(pane) }

    try controller.declareExecDriver(fixture.declaration(mode, rest), for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    return Anchor(fixture: fixture, controller: controller, pane: pane, body: body)
  }

  private func allow(_ anchor: Anchor) async throws {
    await waitUntil("the declaration reaches the panel") { !anchor.permissions.rows.isEmpty }

    anchor.permissions.decide(try XCTUnwrap(anchor.permissions.rows.first?.id), .allowForSession)

    await waitUntil("the driver hears yes") {
      history(anchor.controller).contains("got reply")
    }
  }

  /// Catches a declaration that goes live before the user answers, or one whose row misses what the
  /// user must read: every command and key, the driver's name with its PID, and the run-only
  /// answers. The launch approval never grants the power. After the answer, the rows list at the
  /// anchor, which stays disconnected, named as pane chrome names the driver.
  func testADeclarationWaitsInThePanelAndAllowingItListsTheRowsAtTheDisconnectedAnchor()
    async throws
  {
    let anchor = try await startAnchor([Self.declaration])

    await waitUntil("the declaration reaches the panel") { !anchor.permissions.rows.isEmpty }

    let row = try XCTUnwrap(anchor.permissions.rows.first)
    let name = driverName(anchor.attachment)
    let identity = anchor.fixture.windows.paneIdentity(
      anchor.pane, in: anchor.controller.scriptWindowID)

    XCTAssertEqual(row.title, "Declare commands and keys")
    XCTAssertEqual(row.offered, .runOnly)
    XCTAssertEqual(row.sessionTitle, "Allow for This Run")
    XCTAssertEqual(row.subject, name)
    XCTAssertEqual(row.pid, anchor.attachment.channel?.pid)
    XCTAssertTrue(row.detail.contains("Rerun (rerun): cmd-shift-r"), row.detail)
    XCTAssertTrue(row.detail.contains("Step (step): no key"), row.detail)
    XCTAssertFalse(row.detail.contains(identity), "the row names a pane: \(row.detail)")
    XCTAssertEqual(anchor.attachment.commandsState, .pending)

    openPalette(anchor.controller, on: anchor.pane, focus: anchor.body.content)

    XCTAssertEqual(rows(anchor.controller), [], "a declaration the user has not answered listed")
    XCTAssertFalse(history(anchor.controller).contains("got reply"))
    XCTAssertFalse(anchor.controller.canRevokeController(anchor.pane))

    anchor.permissions.decide(row.id, .allowForSession)

    await waitUntil("the driver hears yes") {
      history(anchor.controller).contains("got reply")
    }

    XCTAssertEqual(anchor.controller.control(of: anchor.pane).access, .disconnected)

    openPalette(anchor.controller, on: anchor.pane, focus: anchor.body.content)

    let listed = rows(anchor.controller)

    XCTAssertEqual(listed.map(\.title), ["Rerun", "Step"])
    XCTAssertEqual(Set(listed.map(\.label)), ["Controller"])
    XCTAssertEqual(Set(listed.compactMap(\.detail)), [name])
    XCTAssertEqual(
      anchor.controller.paneArea.paneView(for: anchor.pane)?.controlMark?.controllers, [name])
    XCTAssertTrue(anchor.controller.canRevokeController(anchor.pane))
  }

  /// Catches a row that lists past its bound, one that hides how much it left out, and a title
  /// that reorders the text around it. Eleven commands list eight and count three, with the keys
  /// of the three. One left over reads in the singular. A title is the driver's own word, so a
  /// right-to-left override in it shows as an escape.
  func testTheRowListsEightCommandsCountsTheRestAndEscapesTitles() throws {
    func commands(_ count: Int, keyed: Set<Int> = [], title: String = "Title") throws
      -> [DeclaredCommand]
    {
      try (0..<count).map { index in
        DeclaredCommand(
          name: "c\(index)", title: "\(title) \(index)",
          keys: try keyed.contains(index) ? [ControllerKey(spelling: "ctrl-\(index % 10)")] : [])
      }
    }

    let many = DriverCommandsText.detail(
      driver: "perl (driver 1, PID 7)", commands: try commands(11, keyed: [8, 10]))

    XCTAssertTrue(many.contains("Title 7 (c7): no key"), many)
    XCTAssertFalse(many.contains("Title 8 (c8)"), many)
    XCTAssertTrue(many.hasSuffix("and 3 more commands, with 2 keys"), many)

    let one = DriverCommandsText.detail(
      driver: "perl (driver 1, PID 7)", commands: try commands(9, keyed: [8]))

    XCTAssertTrue(one.hasSuffix("and 1 more command, with 1 key"), one)

    let few = DriverCommandsText.detail(
      driver: "perl (driver 1, PID 7)", commands: try commands(2))

    XCTAssertFalse(few.contains(" more "), few)

    let forged = DriverCommandsText.detail(
      driver: "perl (driver 1, PID 7)", commands: try commands(1, title: "Rerun \u{202E}gnp"))

    XCTAssertTrue(forged.contains("Rerun \\u{202E}gnp 0 (c0)"), forged)
    XCTAssertFalse(forged.contains("\u{202E}"), "a bidi override reached the panel")
  }

  /// Catches a choice that sends nothing, or sends it before the driver heard yes. The invocation
  /// names the command, the anchor's own identity as the hello carried it, and the palette as the
  /// input. The palette goes.
  func testChoosingARowPushesAnInvocationThatNamesTheAnchorPane() async throws {
    let anchor = try await startAnchor([Self.declaration])

    try await allow(anchor)
    openPalette(anchor.controller, on: anchor.pane, focus: anchor.body.content)

    let row = try XCTUnwrap(rows(anchor.controller).first { $0.title == "Rerun" })

    anchor.controller.contentController.commandPalette.onChoose?(row)

    await waitUntil("the driver hears the invocation") {
      history(anchor.controller).contains("got invocation rerun")
    }

    let texts = history(anchor.controller)

    XCTAssertLessThan(
      try XCTUnwrap(texts.firstIndex(of: "got reply")),
      try XCTUnwrap(texts.firstIndex(of: "got invocation rerun")))
    XCTAssertTrue(texts.contains("invocation own pane: yes"), "\(texts)")
    XCTAssertTrue(texts.contains(#"invocation input: {"kind":"palette"}"#), "\(texts)")
    XCTAssertFalse(anchor.controller.isPaletteVisible)
  }

  /// Catches a keypress in the anchor's opted-in body that the driver never hears, or one taken
  /// from a pane that is not live. The key lists in the badge's indicator, and a key the driver did
  /// not bind goes on to the pane.
  func testTheAnchorTakesTheDriversKeysWhereItsBodyOptsIn() async throws {
    let anchor = try await startAnchor([Self.declaration])

    try await allow(anchor)

    anchor.controller.paneArea.focus(anchor.pane)
    XCTAssertEqual(anchor.controller.window?.makeFirstResponder(anchor.body.content), true)

    let press = try keyEvent("r", [.command, .shift], in: anchor.controller)
    let target = try XCTUnwrap(anchor.controller.controllerKeyTarget(for: press))

    XCTAssertEqual(target.command.name, "rerun")
    XCTAssertEqual(target.pane, anchor.pane)
    XCTAssertNil(
      anchor.controller.controllerKeyTarget(for: try keyEvent("x", in: anchor.controller)))

    XCTAssertTrue(anchor.controller.deliverControllerKey(target))

    await waitUntil("the driver hears the key") {
      history(anchor.controller).contains(#"invocation input: {"key":"cmd-shift-r","kind":"key"}"#)
    }

    let mark = try XCTUnwrap(anchor.controller.controlMark(for: anchor.pane).keys)

    XCTAssertEqual(mark.controller, driverName(anchor.attachment))
    XCTAssertEqual(mark.commands.first?.title, "Rerun")
  }

  /// Catches commands that live only at a disconnected anchor. At an anchor the user enabled for
  /// remote control, the driver's rows list once, in the pane's palette, its key goes to the
  /// driver, and the pane stays remote controlled.
  func testAConnectedAnchorListsTheDriversRowsOnceAndTakesItsKeys() async throws {
    let anchor = try await startAnchor([Self.declaration], remoteControlled: true)

    XCTAssertEqual(anchor.controller.control(of: anchor.pane).access, .remoteControlled)

    try await allow(anchor)
    openPalette(anchor.controller, on: anchor.pane, focus: anchor.body.content)

    let name = driverName(anchor.attachment)
    let listed = rows(anchor.controller)

    XCTAssertEqual(listed.map(\.title), ["Rerun", "Step"])
    XCTAssertEqual(listed.compactMap(\.detail), [name, name])

    anchor.controller.hideCommandPalette(restoringFocus: false)
    anchor.controller.paneArea.focus(anchor.pane)
    XCTAssertEqual(anchor.controller.window?.makeFirstResponder(anchor.body.content), true)

    let press = try keyEvent("r", [.command, .shift], in: anchor.controller)
    let target = try XCTUnwrap(anchor.controller.controllerKeyTarget(for: press))

    XCTAssertEqual(target.owner, anchor.attachment.owner)
    XCTAssertEqual(target.command.name, "rerun")
    XCTAssertTrue(anchor.controller.deliverControllerKey(target))

    await waitUntil("the driver hears the key") {
      history(anchor.controller).contains(#"invocation input: {"key":"cmd-shift-r","kind":"key"}"#)
    }

    XCTAssertEqual(anchor.controller.control(of: anchor.pane).access, .remoteControlled)
  }

  /// Catches a driver's own status rows that name it before its PID exists. They record under the
  /// name the panel, the palette, and the chrome give the run, PID included, so one program reads
  /// as one text everywhere.
  func testTheDriversOwnStatusRowsNameItWithItsPID() async throws {
    let anchor = try await startAnchor([Self.declaration])

    await waitUntil("the driver is ready") { history(anchor.controller).contains("driver ready") }

    let sources = anchor.controller.statusCenter.history
      .filter { $0.text == "driver ready" }.map(\.source.label)

    XCTAssertEqual(sources, [driverName(anchor.attachment)])
  }

  /// Catches a denial that lapses. A denied declaration holds for the run: the driver is told it
  /// was refused, a second declaration is refused with no new row, and the denial offers no Ask
  /// Again, so the user cannot lift it from the panel in the same run.
  func testADeniedDeclarationStaysDeniedForTheRunAndOffersNoAskAgain() async throws {
    let anchor = try await startAnchor([Self.declaration, Self.declaration])

    await waitUntil("the declaration reaches the panel") { !anchor.permissions.rows.isEmpty }

    anchor.permissions.decide(try XCTUnwrap(anchor.permissions.rows.first?.id), .deny)

    await waitUntil("the driver is refused twice") {
      history(anchor.controller).filter { $0 == "got error refused" }.count == 2
    }

    XCTAssertTrue(anchor.permissions.rows.isEmpty, "a denied declaration opened a row again")
    XCTAssertEqual(anchor.attachment.commandsState, .denied)

    let denial = try XCTUnwrap(anchor.permissions.denials.first)

    XCTAssertFalse(denial.canAskAgain)

    anchor.permissions.askAgain(denial.id)

    XCTAssertEqual(anchor.permissions.denials.count, 1)

    openPalette(anchor.controller, on: anchor.pane, focus: anchor.body.content)

    XCTAssertEqual(rows(anchor.controller), [])
  }

  /// Pins the store's guard at the real row, so an Allow Once that a declaration row never offers
  /// answers nothing. The row stays, the commands stay pending, and the driver hears no refusal.
  /// Allow for This Run then releases the same row. A regression in the window's own answer
  /// handler is not this test's catch, since the store never delivers that answer to it.
  func testAnAllowOnceAnswerToADeclarationRowAnswersNothingAndAllowForThisRunStillReleasesIt()
    async throws
  {
    let anchor = try await startAnchor([Self.declaration])

    await waitUntil("the declaration reaches the panel") { !anchor.permissions.rows.isEmpty }

    let row = try XCTUnwrap(anchor.permissions.rows.first)

    XCTAssertEqual(row.offered, .runOnly)

    anchor.permissions.decide(row.id, .allowOnce)

    XCTAssertEqual(anchor.permissions.rows.map(\.id), [row.id], "Allow Once answered the row")
    XCTAssertEqual(anchor.attachment.commandsState, .pending)
    XCTAssertTrue(anchor.permissions.denials.isEmpty)

    anchor.permissions.decide(row.id, .allowForSession)

    await waitUntil("the driver hears yes") {
      history(anchor.controller).contains("got reply")
    }

    XCTAssertTrue(anchor.permissions.rows.isEmpty)
    XCTAssertTrue(anchor.controller.canRevokeController(anchor.pane))
    XCTAssertEqual(history(anchor.controller).filter { $0 == "got reply" }.count, 1)
    XCTAssertFalse(
      history(anchor.controller).contains { $0.hasPrefix("got error") },
      "the driver was refused before the user allowed it: \(history(anchor.controller))")

    openPalette(anchor.controller, on: anchor.pane, focus: anchor.body.content)

    XCTAssertEqual(rows(anchor.controller).map(\.title), ["Rerun", "Step"])
  }

  /// Catches a second declaration that reaches the panel in one run. While the first waits, and
  /// after the user allowed it, a second is refused with a reason, and the panel keeps one row.
  func testASecondDeclarationInOneRunIsRefusedWhileTheFirstWaitsAndAfterItIsAllowed() async throws {
    let waiting = try await startAnchor(
      [Self.declarationFrame, Self.declarationFrame], mode: "script")

    await waitUntil("the second declaration is refused") {
      history(waiting.controller).contains("got error refused")
    }

    XCTAssertEqual(waiting.permissions.rows.count, 1)
    XCTAssertTrue(
      history(waiting.controller).contains {
        $0.hasPrefix("error message:") && $0.contains("already waits")
      }, "\(history(waiting.controller))")

    let allowed = try await startAnchor([Self.declaration, Self.declaration])

    try await allow(allowed)

    await waitUntil("the second declaration is refused after the first was allowed") {
      history(allowed.controller).contains("got error refused")
    }

    XCTAssertTrue(
      history(allowed.controller).contains {
        $0.hasPrefix("error message:") && $0.contains("declares them once")
      }, "\(history(allowed.controller))")
    XCTAssertTrue(allowed.permissions.rows.isEmpty)
  }

  /// Catches a declaration refused for its list that uses up the run's one declaration. A repeated
  /// name is answered `bad-argument` with no row, and the fixed list reaches the panel.
  func testADeclarationRefusedForItsListCanBeSentAgainInTheSameRun() async throws {
    let anchor = try await startAnchor([
      #"{"commands":[{"name":"a","title":"A"},{"name":"a","title":"B"}]}"#, Self.declaration,
    ])

    await waitUntil("the fixed list reaches the panel") { !anchor.permissions.rows.isEmpty }

    XCTAssertTrue(history(anchor.controller).contains("got error bad-argument"))
    XCTAssertEqual(anchor.permissions.rows.count, 1)
    XCTAssertTrue(try XCTUnwrap(anchor.permissions.rows.first).detail.contains("Rerun (rerun)"))
    XCTAssertEqual(anchor.attachment.commandsState, .pending)
  }

  /// Catches a waiting declaration that does not count toward the driver's bound on waiting
  /// requests, and a full panel that spends the run's one declaration. With the bound reached the
  /// driver is told `busy` and may send again once the user answered one. The declaration that then
  /// waits takes the last place, so one more request from the driver is `busy` too.
  func testAFullPanelAnswersBusyAndAWaitingDeclarationCountsTowardTheBound() async throws {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
      "declare-\(UUID().uuidString)", isDirectory: true)

    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }

    let first = scratch.appendingPathComponent("first")
    let second = scratch.appendingPathComponent("second")
    let anchor = try await startAnchor([
      "wait:\(first.path)", Self.declaration, "wait:\(second.path)", Self.declaration,
    ])

    await waitUntil("the driver runs") { anchor.attachment.channel?.isConnected == true }

    let requester = PermissionRequests.Requester.driver(
      window: anchor.controller.scriptWindowID, pane: anchor.pane.rawValue,
      run: anchor.attachment.run)

    func ask(_ power: String) -> PermissionRequests.Outcome {
      anchor.permissions.ask(
        PermissionRequests.Key(requester: requester, power: power), subject: "synthetic",
        title: "Read the clipboard", detail: "", sessionTitle: "Allow for This Run"
      ) { _ in }
    }

    for index in 0..<PermissionRequests.maxRowsPerRequester {
      XCTAssertEqual(ask("filler-\(index)"), .waiting)
    }

    try Data().write(to: first)

    await waitUntil("the driver is told the panel is full") {
      history(anchor.controller).contains("got error busy")
    }

    XCTAssertEqual(anchor.attachment.commandsState, DriverCommandsState.none)
    XCTAssertEqual(anchor.permissions.rows.count, PermissionRequests.maxRowsPerRequester)

    anchor.permissions.decide(try XCTUnwrap(anchor.permissions.rows.first?.id), .allowOnce)

    try Data().write(to: second)

    await waitUntil("the sent-again declaration waits") {
      anchor.attachment.commandsState == .pending
    }

    XCTAssertEqual(anchor.permissions.rows.count, PermissionRequests.maxRowsPerRequester)
    XCTAssertEqual(ask("one-more"), .busy)
  }

  /// Catches a revoke at a driver that owns no group. The anchor offers it, and it ends the rows and
  /// the keys at once, tells the driver, and stops invocations. The channel and the driver's own
  /// pane carry on, and a later declaration is refused for the revoke.
  func testRevokingAtTheAnchorEndsTheRowsAndKeysAndTellsTheDriver() async throws {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
      "declare-\(UUID().uuidString)", isDirectory: true)

    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }

    let later = scratch.appendingPathComponent("later")
    let anchor = try await startAnchor([Self.declaration, "wait:\(later.path)", Self.declaration])

    try await allow(anchor)

    let owner = try XCTUnwrap(anchor.attachment.owner)

    XCTAssertTrue(anchor.controller.canRevokeController(anchor.pane))

    anchor.controller.revokeController(anchor.pane)

    XCTAssertTrue(anchor.attachment.revoked)
    XCTAssertEqual(anchor.attachment.channel?.isConnected, true)
    XCTAssertFalse(anchor.controller.canRevokeController(anchor.pane))
    XCTAssertFalse(
      anchor.controller.invoke(owner: owner, command: "rerun", in: anchor.pane, input: .palette))

    openPalette(anchor.controller, on: anchor.pane, focus: anchor.body.content)

    XCTAssertEqual(rows(anchor.controller), [])
    XCTAssertNil(
      anchor.controller.controllerKeyTarget(
        for: try keyEvent("r", [.command, .shift], in: anchor.controller)))

    try Data().write(to: later)

    await waitUntil("the driver hears its commands ended and the later declaration refused") {
      history(anchor.controller).contains("commands state: ended revoked")
        && history(anchor.controller).contains("got error refused")
    }

    XCTAssertTrue(
      history(anchor.controller).contains {
        $0.hasPrefix("error message:") && $0.contains("revoked")
      }, "\(history(anchor.controller))")
    XCTAssertTrue(anchor.permissions.rows.isEmpty)
    XCTAssertEqual(history(anchor.controller).filter { $0.hasPrefix("got commands") }.count, 1)
    XCTAssertFalse(history(anchor.controller).contains { $0.hasPrefix("got invocation") })
  }

  /// Catches a revoke of a driver that held the commands grant that takes its own pane away. The
  /// driver waits until the revoke is done. A command it then sends to its own pane still reaches
  /// the applet, and the driver still hears its commands ended.
  func testADriverRevokedAfterItsCommandsWereAllowedStillCommandsItsOwnPane() async throws {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
      "declare-\(UUID().uuidString)", isDirectory: true)

    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }

    let later = scratch.appendingPathComponent("later")
    let own = #"command:{"name":"set-deck","arguments":{"titles":["After","Revoke"]}}"#
    let anchor = try await startAnchor([Self.declaration, "wait:\(later.path)", own])
    let slides = try XCTUnwrap(anchor.fixture.slides(anchor.controller, anchor.pane))

    try await allow(anchor)

    anchor.controller.revokeController(anchor.pane)

    XCTAssertTrue(anchor.attachment.revoked)
    XCTAssertEqual(slides.titles, [])

    try Data().write(to: later)

    await waitUntil("the driver's own pane takes its command") {
      slides.titles == ["After", "Revoke"]
    }

    await waitUntil("the driver hears its commands ended") {
      history(anchor.controller).contains("commands state: ended revoked")
    }

    XCTAssertEqual(anchor.attachment.channel?.isConnected, true)
  }

  /// Catches a run's end that leaves its commands or its waiting declaration behind. A run that
  /// ends takes the rows, the keys, and the question, with no frame for a channel that is closed.
  func testTheEndOfARunTakesItsRowsAndItsWaitingDeclaration() async throws {
    let granted = try await startAnchor([Self.declaration])

    try await allow(granted)
    granted.attachment.channel?.close()

    await waitUntil("the run ends") {
      if case .ended? = granted.controller.execAttachments[granted.pane]?.state { return true }
      return false
    }

    XCTAssertEqual(granted.attachment.commandsState, DriverCommandsState.none)

    openPalette(granted.controller, on: granted.pane, focus: granted.body.content)

    XCTAssertEqual(rows(granted.controller), [])

    let waiting = try await startAnchor([Self.declaration])

    await waitUntil("the declaration reaches the panel") { !waiting.permissions.rows.isEmpty }

    waiting.attachment.channel?.close()

    await waitUntil("the run ends") {
      if case .ended? = waiting.controller.execAttachments[waiting.pane]?.state { return true }
      return false
    }

    XCTAssertTrue(waiting.permissions.rows.isEmpty, "the ended run left its question")
    XCTAssertEqual(waiting.attachment.commandsState, DriverCommandsState.none)
  }

  // MARK: A driver that lays out a group

  /// Catches a revoke that leaves a waiting declaration in the panel, or one that tells a driver
  /// of commands it never held. The driver owns a group, so the member offers the revoke. The
  /// declaration leaves the panel and is answered with its error, and no `commands` frame is sent.
  func testRevokingWithADeclarationWaitingWithdrawsItAndSendsNoCommandsFrame() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let layout =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"fixture-notes","control":"remote-controlled"}]}"#

    controller.enableRemoteControl(pane)

    try controller.declareExecDriver(
      fixture.declaration("layout", [layout, Self.declarationFrame]), for: pane)
    await controller.runSettled(pane)

    let launches = fixture.windows.launchAuthority

    launches.decide(try XCTUnwrap(launches.requests.first?.id), .allowOnce)

    await waitUntil("the declaration waits beside the published layout") {
      controller.paneIDs.count == 2 && !fixture.windows.permissionRequests.rows.isEmpty
    }

    let member = try XCTUnwrap(controller.paneIDs.last)

    controller.revokeController(member)

    await waitUntil("the driver hears the declaration end") {
      history(controller).contains("got error refused")
    }

    XCTAssertTrue(fixture.windows.permissionRequests.rows.isEmpty)
    XCTAssertEqual(controller.execAttachments[pane]?.commandsState, DriverCommandsState.none)
    XCTAssertTrue(
      history(controller).contains {
        $0.hasPrefix("error message:") && $0.contains("ended before you answered")
      }, "\(history(controller))")
    XCTAssertFalse(
      history(controller).contains {
        $0.hasPrefix("got commands") || $0.hasPrefix("got invocation")
      },
      "a driver that never held the grant was sent a command frame")
  }

  /// Catches a driver whose keys are taken only at its own pane. The driver's key goes live in an
  /// opted-in member of its group the moment the user allows the declaration, reaches the driver
  /// with the member's identity, and stays live when the user disconnects the driver's own pane.
  /// A revoke at the member ends it at once.
  func testADriversKeysGoLiveInAnOptedInMemberAndSurviveADisconnectedAnchor() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let layout =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"fixture-notes","control":"remote-controlled"}]}"#
    let frame =
      #"{"type":"declare-commands","commands":[{"name":"jump","title":"Jump","keys":["j"]}]}"#

    controller.enableRemoteControl(pane)

    try controller.declareExecDriver(
      fixture.declaration("layout", [layout, frame]), for: pane)
    await controller.runSettled(pane)

    let launches = fixture.windows.launchAuthority

    launches.decide(try XCTUnwrap(launches.requests.first?.id), .allowOnce)

    await waitUntil("the declaration waits beside the published layout") {
      controller.paneIDs.count == 2 && !fixture.windows.permissionRequests.rows.isEmpty
    }

    let member = try XCTUnwrap(controller.paneIDs.last)
    let applet = try XCTUnwrap(controller.paneArea.applet(for: member))
    let body = OptedInBody(frame: NSRect(x: 0, y: 0, width: 80, height: 80))

    applet.view.addSubview(body)
    controller.paneArea.focus(member)
    XCTAssertEqual(controller.window?.makeFirstResponder(body.content), true)

    XCTAssertNil(
      controller.controllerKeyTarget(for: try keyEvent("j", in: controller)),
      "a declaration nobody answered took a key")

    fixture.windows.permissionRequests.decide(
      try XCTUnwrap(fixture.windows.permissionRequests.rows.first?.id), .allowForSession)

    await waitUntil("the driver hears yes") { history(controller).contains("got reply") }

    let press = try keyEvent("j", in: controller)

    XCTAssertEqual(controller.controllerKeyTarget(for: press)?.command.name, "jump")

    controller.window?.sendEvent(press)

    await waitUntil("the driver hears the key") {
      history(controller).contains(#"invocation input: {"key":"j","kind":"key"}"#)
    }

    XCTAssertTrue(history(controller).contains("invocation own pane: no"))
    XCTAssertEqual(body.content.received, [], "the key reached the pane as well")

    controller.disconnect(pane)

    XCTAssertEqual(
      controller.controllerKeyTarget(for: try keyEvent("j", in: controller))?.command.name, "jump",
      "disconnecting the driver's own pane ended its keys in the member")

    controller.revokeController(member)

    XCTAssertNil(controller.controllerKeyTarget(for: try keyEvent("j", in: controller)))
  }

  /// Catches a controller that takes keys from a tab another program owns, because the pane's body
  /// opts in. A pane that holds several tabs shows one body, so the key owner reaches it only when
  /// the shown tab is the user's or its own. A tab owned by another program takes no key, and the
  /// key reaches the body again when the owner is the key owner.
  func testADriversKeysReachAShownTabOnlyWhenTheKeyOwnerReachesThatTab() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let layout =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"fixture-tabbed-viewer","control":"remote-controlled"}]}"#
    let frame =
      #"{"type":"declare-commands","commands":[{"name":"jump","title":"Jump","keys":["j"]}]}"#

    controller.enableRemoteControl(pane)

    try controller.declareExecDriver(
      fixture.declaration("layout", [layout, frame]), for: pane)
    await controller.runSettled(pane)

    let launches = fixture.windows.launchAuthority

    launches.decide(try XCTUnwrap(launches.requests.first?.id), .allowOnce)

    await waitUntil("the declaration waits beside the published layout") {
      controller.paneIDs.count == 2 && !fixture.windows.permissionRequests.rows.isEmpty
    }

    let member = try XCTUnwrap(controller.paneIDs.last)
    let applet = try XCTUnwrap(controller.paneArea.applet(for: member) as? TabbedViewerFixture)
    let body = OptedInBody(frame: NSRect(x: 0, y: 0, width: 80, height: 80))

    applet.view.addSubview(body)
    controller.paneArea.focus(member)
    XCTAssertEqual(controller.window?.makeFirstResponder(body.content), true)

    fixture.windows.permissionRequests.decide(
      try XCTUnwrap(fixture.windows.permissionRequests.rows.first?.id), .allowForSession)

    await waitUntil("the driver hears yes") { history(controller).contains("got reply") }

    XCTAssertEqual(
      controller.controllerKeyTarget(for: try keyEvent("j", in: controller))?.command.name, "jump",
      "a tab nobody owns is the user's, and the key owner reaches it")

    applet.addTab(
      opening: URL(fileURLWithPath: "/synthetic/other.txt"), startDirectory: "/",
      for: AppletCaller(grant: "another program"))

    XCTAssertNil(
      controller.controllerKeyTarget(for: try keyEvent("j", in: controller)),
      "the key owner took a key from a tab another program owns")

    let owner = try XCTUnwrap(controller.keyOwner(of: member))

    applet.handOverTabs(to: AppletCaller(grant: owner.description))

    XCTAssertEqual(
      controller.controllerKeyTarget(for: try keyEvent("j", in: controller))?.command.name, "jump",
      "the key owner lost a tab it owns")
  }

  // MARK: A pane that is a member and an anchor

  /// A connection's layout whose member pane carries a driver. The member is the connection's
  /// member and the driver's anchor, and its body opts in to keys.
  @MainActor
  private struct Shared {
    let fixture: ExecPaneFixture
    let controller: MainWindowController
    let authority: StandInAuthority
    let member: NodeID
    let body: OptedInBody

    var permissions: PermissionRequests { fixture.windows.permissionRequests }

    var attachment: ExecAttachment { controller.execAttachments[member]! }
  }

  private func makeShared(
    covers: Bool, declaration: String, type: String = NotesFixture.typeID,
    open applet: String = "fixture-notes"
  ) async throws -> Shared {
    let fixture = try makeFixture()
    let authority = StandInAuthority()

    authority.covers = covers
    authority.commands[1] = [
      DeclaredCommand(
        name: "next-slide", title: "Next Slide", keys: [try ControllerKey(spelling: "j")]),
      DeclaredCommand(
        name: "kay", title: "Kay", keys: [try ControllerKey(spelling: "k")]),
    ]

    fixture.windows.controllerAuthority = authority

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let argv = String(
      decoding: try JSONSerialization.data(
        withJSONObject: ExecTestDriver.arguments(
          "declare", type: type, [declaration])),
      as: UTF8.self)

    controller.enableRemoteControl(pane)

    let reply = try await fixture.scripting.requestLayout(
      anchor: fixture.windows.target(
        ScriptPaneReference(window: controller.scriptWindowID, pane: pane.rawValue)),
      layout:
        #"{"split":"row","children":[{"pane-id":"\#(fixture.windows.paneIdentity(pane, in: controller.scriptWindowID))"},"#
        + #"{"open":"\#(applet)","control":"remote-controlled","exec":{"argv":\#(argv)}}]}"#,
      caller: fixture.caller(controller, pane), stillAllowed: {})

    guard case .record(let fields) = reply, case .array(let panes)? = fields["panes"],
      case .record(let created)? = panes.last,
      let member = fixture.windows.pane(of: created["pane-id"])
    else {
      XCTFail("no new pane in \(reply)")

      throw ScriptCallError.failed("no new pane")
    }

    let applet = try XCTUnwrap(controller.paneArea.applet(for: member))
    let body = OptedInBody(frame: NSRect(x: 0, y: 0, width: 80, height: 80))

    applet.view.addSubview(body)
    await controller.runSettled(member)

    if !covers {
      let launches = fixture.windows.launchAuthority

      launches.decide(try XCTUnwrap(launches.requests.first?.id), .allowOnce)
    }

    await waitUntil("the driver runs") {
      controller.execAttachments[member]?.channel?.isConnected == true
    }

    return Shared(
      fixture: fixture, controller: controller, authority: authority, member: member, body: body)
  }

  private static let sharedDeclaration =
    #"{"commands":[{"name":"rerun","title":"Rerun","keys":["j"]},{"name":"step","title":"Step"}]}"#

  /// Catches a launch that a controller's host-launch grant covers and that then holds the command
  /// power. The connection covers the driver's launch, so no launch request waits. The driver's
  /// declaration still waits in the panel, and until the user answers, the pane lists only the
  /// connection's rows.
  func testAHostLaunchGrantNeverGivesTheDriverTheCommandPower() async throws {
    let shared = try await makeShared(covers: true, declaration: Self.sharedDeclaration)

    XCTAssertTrue(shared.fixture.windows.launchAuthority.requests.isEmpty, "the launch asked")

    await waitUntil("the declaration reaches the panel") { !shared.permissions.rows.isEmpty }

    XCTAssertEqual(shared.attachment.commandsState, .pending)

    openPalette(shared.controller, on: shared.member, focus: shared.body.content)

    XCTAssertEqual(rows(shared.controller).map(\.title), ["Next Slide", "Kay"])
    XCTAssertEqual(
      shared.controller.keyOwner(of: shared.member), GroupOwner(connection: 1),
      "a declaration nobody answered took the keys")
  }

  /// Catches a covered launch that gives the driver the read scope. The connection covers the
  /// launch, so nothing asks to launch. No read row reaches the panel, no scope stands, and a path
  /// command the driver then sends is refused as having no grant, so nothing is read.
  func testAHostLaunchGrantNeverGivesTheDriverTheReadScope() async throws {
    let shared = try await makeShared(
      covers: true, declaration: #"command:{"name":"read-file","arguments":{"path":"/a.txt"}}"#,
      type: PathsFixture.typeID, open: "fixture-paths")

    XCTAssertTrue(shared.fixture.windows.launchAuthority.requests.isEmpty, "the launch asked")

    await waitUntil("the driver is refused") {
      history(shared.controller).contains { $0.contains("holds no read grant") }
    }

    let applet = try XCTUnwrap(
      shared.controller.paneArea.applet(for: shared.member) as? PathsFixture)

    XCTAssertEqual(applet.lastArguments, [:])
    XCTAssertEqual(shared.attachment.readState, DriverReadState.none)
    XCTAssertNil(shared.attachment.readGrant)
    XCTAssertTrue(shared.permissions.rows.isEmpty)
  }

  /// Catches a pane with two controllers that lists one of them. The member of a connection's
  /// group that also holds a driver lists both controllers' rows, each naming its controller, the
  /// driver's first. Choosing each reaches its own controller.
  func testAMemberThatIsADriversAnchorListsBothControllersRows() async throws {
    let shared = try await makeShared(covers: true, declaration: Self.sharedDeclaration)

    await waitUntil("the declaration reaches the panel") { !shared.permissions.rows.isEmpty }

    shared.permissions.decide(
      try XCTUnwrap(shared.permissions.rows.first?.id), .allowForSession)

    await waitUntil("the driver hears yes") { history(shared.controller).contains("got reply") }
    openPalette(shared.controller, on: shared.member, focus: shared.body.content)

    let listed = rows(shared.controller)
    let driver = driverName(shared.attachment)

    XCTAssertEqual(listed.map(\.title), ["Rerun", "Step", "Next Slide", "Kay"])
    XCTAssertEqual(
      listed.compactMap(\.detail),
      [driver, driver, "Presenter, declared file (PID 1)", "Presenter, declared file (PID 1)"])

    let palette = shared.controller.contentController.commandPalette

    palette.onChoose?(try XCTUnwrap(listed.first { $0.title == "Step" }))

    await waitUntil("the driver hears its command") {
      history(shared.controller).contains("got invocation step")
    }

    XCTAssertEqual(shared.authority.recorded.map(\.command), [])

    openPalette(shared.controller, on: shared.member, focus: shared.body.content)
    palette.onChoose?(try XCTUnwrap(rows(shared.controller).first { $0.title == "Kay" }))

    XCTAssertEqual(shared.authority.recorded.map(\.command), ["kay"])
    XCTAssertEqual(
      history(shared.controller).filter { $0.hasPrefix("got invocation") }.count, 1,
      "the connection's command reached the driver")
  }

  /// Catches keys that go to both controllers of a pane, or a group owner whose keys stay off after
  /// the driver's grant ends. Both bind `j`. The driver takes it alone while it holds the grant,
  /// the connection's own key `k` goes nowhere, the indicator names the driver, and the moment the
  /// driver's run ends the connection's keys return with no focus change in between.
  func testAMembersKeysGoToTheDriverAloneAndReturnToTheGroupOwnerWhenItsGrantEnds() async throws {
    let shared = try await makeShared(covers: true, declaration: Self.sharedDeclaration)

    await waitUntil("the declaration reaches the panel") { !shared.permissions.rows.isEmpty }

    shared.controller.paneArea.focus(shared.member)
    XCTAssertEqual(shared.controller.window?.makeFirstResponder(shared.body.content), true)

    XCTAssertEqual(
      shared.controller.controllerKeyTarget(for: try keyEvent("k", in: shared.controller))?.owner,
      GroupOwner(connection: 1), "the connection's keys are live until the driver holds the grant")

    shared.permissions.decide(
      try XCTUnwrap(shared.permissions.rows.first?.id), .allowForSession)

    await waitUntil("the driver hears yes") { history(shared.controller).contains("got reply") }

    let driver = try XCTUnwrap(shared.attachment.owner)
    let held = try XCTUnwrap(
      shared.controller.controllerKeyTarget(for: try keyEvent("j", in: shared.controller)))

    XCTAssertEqual(held.owner, driver)
    XCTAssertEqual(held.command.name, "rerun")
    XCTAssertNil(
      shared.controller.controllerKeyTarget(for: try keyEvent("k", in: shared.controller)),
      "the group owner kept a key where the driver holds the grant")
    XCTAssertEqual(
      shared.controller.controlMark(for: shared.member).keys?.controller,
      driverName(shared.attachment))

    shared.controller.window?.sendEvent(try keyEvent("j", in: shared.controller))

    await waitUntil("the driver hears the key") {
      history(shared.controller).contains(#"invocation input: {"key":"j","kind":"key"}"#)
    }

    XCTAssertEqual(shared.authority.recorded.map(\.command), [])

    shared.attachment.channel?.close()

    await waitUntil("the driver's run ends") {
      if case .ended? = shared.controller.execAttachments[shared.member]?.state { return true }
      return false
    }

    let back = shared.controller.controllerKeyTarget(for: try keyEvent("k", in: shared.controller))

    XCTAssertEqual(back?.owner, GroupOwner(connection: 1), "the group owner's keys stayed off")
    XCTAssertNil(
      shared.controller.controllerKeyTarget(
        for: try keyEvent("r", [.command, .shift], in: shared.controller)))
    XCTAssertEqual(
      shared.controller.controlMark(for: shared.member).keys?.controller,
      "Presenter, declared file (PID 1)")
  }

  /// Catches a driver that loses its keys in a single-tab pane because the group owner owns the
  /// tab. The tab-owner check guards a pane that holds several tabs, where a program may own a tab
  /// the key owner does not. A pane with one tab behaves as it did before tabs: the driver anchored
  /// to a member of a connection's group takes the keys, and the connection owning that one tab
  /// does not take them away.
  func testASingleTabMemberOwnedByTheGroupOwnerStillGivesItsDriverTheKeys() async throws {
    let shared = try await makeShared(
      covers: true, declaration: Self.sharedDeclaration, type: TabbedViewerFixture.typeID,
      open: TabbedViewerFixture.typeID)
    let viewer = try XCTUnwrap(
      shared.controller.paneArea.applet(for: shared.member) as? TabbedViewerFixture)

    viewer.adoptFirstTab(for: AppletCaller(grant: GroupOwner(connection: 1).description))

    await waitUntil("the declaration reaches the panel") { !shared.permissions.rows.isEmpty }

    shared.permissions.decide(
      try XCTUnwrap(shared.permissions.rows.first?.id), .allowForSession)

    await waitUntil("the driver hears yes") { history(shared.controller).contains("got reply") }

    shared.controller.paneArea.focus(shared.member)
    XCTAssertEqual(shared.controller.window?.makeFirstResponder(shared.body.content), true)

    let driver = try XCTUnwrap(shared.attachment.owner)
    let held = shared.controller.controllerKeyTarget(
      for: try keyEvent("j", in: shared.controller))

    XCTAssertEqual(held?.owner, driver, "the group owner's tab took the anchored driver's keys")
    XCTAssertEqual(held?.command.name, "rerun")
  }

  /// Catches a suspended driver that still lists, takes keys, or lets its group owner's keys stand
  /// in for it. While the driver's process is stopped, its rows leave the palette and its choice
  /// stands for nothing, its key `j` reaches the pane, its indicator goes, and the group owner's
  /// own key `k` stays off, since the driver still holds the grant. The group owner's rows keep
  /// listing. The badge still offers Revoke and Resume. When the driver runs again, all of it is
  /// back.
  func testASuspendedDriversRowsAndKeysStepAsideAndTheGroupOwnerDoesNotTakeThemOver() async throws {
    let shared = try await makeShared(covers: true, declaration: Self.sharedDeclaration)

    await waitUntil("the declaration reaches the panel") { !shared.permissions.rows.isEmpty }

    shared.permissions.decide(
      try XCTUnwrap(shared.permissions.rows.first?.id), .allowForSession)

    await waitUntil("the driver hears yes") { history(shared.controller).contains("got reply") }

    let channel = try XCTUnwrap(shared.attachment.channel)
    let driver = try XCTUnwrap(shared.attachment.owner)
    let pid = try XCTUnwrap(channel.pid)

    defer { killpg(pid, SIGCONT) }

    shared.controller.paneArea.focus(shared.member)
    XCTAssertEqual(shared.controller.window?.makeFirstResponder(shared.body.content), true)

    XCTAssertEqual(
      shared.controller.controllerKeyTarget(for: try keyEvent("j", in: shared.controller))?.owner,
      driver)

    openPalette(shared.controller, on: shared.member, focus: shared.body.content)

    XCTAssertEqual(rows(shared.controller).map(\.title), ["Rerun", "Step", "Next Slide", "Kay"])
    XCTAssertTrue(shared.controller.commandStands(owner: driver, name: "step", in: shared.member))

    let stale = try XCTUnwrap(rows(shared.controller).first { $0.title == "Step" })

    channel.suspend()

    await waitUntil("the driver reads as stopped") { channel.suspension.isSuspended }

    XCTAssertEqual(
      rows(shared.controller).map(\.title), ["Next Slide", "Kay"],
      "the suspended driver's rows stayed in the open palette")
    XCTAssertFalse(shared.controller.commandStands(owner: driver, name: "step", in: shared.member))

    shared.controller.contentController.commandPalette.onChoose?(stale)

    XCTAssertEqual(history(shared.controller).filter { $0.hasPrefix("got invocation") }, [])

    shared.controller.hideCommandPalette(restoringFocus: false)
    shared.controller.paneArea.focus(shared.member)
    XCTAssertEqual(shared.controller.window?.makeFirstResponder(shared.body.content), true)

    XCTAssertNil(
      shared.controller.controllerKeyTarget(for: try keyEvent("j", in: shared.controller)),
      "a suspended driver took a key")
    XCTAssertNil(
      shared.controller.controllerKeyTarget(for: try keyEvent("k", in: shared.controller)),
      "the group owner's key took the suspended driver's place")
    XCTAssertEqual(shared.controller.keyOwner(of: shared.member), driver)
    XCTAssertNil(shared.controller.controlMark(for: shared.member).keys)

    let view = try XCTUnwrap(shared.controller.paneArea.paneView(for: shared.member))

    view.controlMark = shared.controller.controlMark(for: shared.member)

    let items = view.controlMenu().items
    let menu = items.map(\.title)
    let name = driverName(shared.attachment)
    let menuName = shared.controller.controllerMenuName(driver)
    let detail = try XCTUnwrap(menuName.detail)

    XCTAssertEqual(menuName.title, "perl")
    XCTAssertEqual(
      items.filter { $0.subtitle?.hasPrefix(detail) == true }.map(\.title),
      ["Revoke perl", "Resume perl"],
      "Revoke and Resume left the suspended driver's badge: \(menu)")

    channel.resume()

    await waitUntil("the driver runs again") { !channel.suspension.isSuspended }

    XCTAssertEqual(
      shared.controller.controllerKeyTarget(for: try keyEvent("j", in: shared.controller))?.owner,
      driver)
    XCTAssertTrue(shared.controller.commandStands(owner: driver, name: "step", in: shared.member))
    XCTAssertEqual(shared.controller.controlMark(for: shared.member).keys?.controller, name)
  }

  /// Catches an indicator that advertises a key that is not live in the pane. The indicator lists
  /// the connection's commands until the driver holds the grant. While it does, the list is the
  /// driver's alone, and the connection's commands and its `k` are in none of it. When the
  /// driver's run ends, the connection's list is back.
  func testTheKeyIndicatorAtASharedPaneListsOnlyTheControllerWhoseKeysAreLive() async throws {
    let shared = try await makeShared(covers: true, declaration: Self.sharedDeclaration)

    await waitUntil("the declaration reaches the panel") { !shared.permissions.rows.isEmpty }

    shared.controller.paneArea.focus(shared.member)
    XCTAssertEqual(shared.controller.window?.makeFirstResponder(shared.body.content), true)

    func indicator() throws -> PaneControlMark.KeyTaking {
      try XCTUnwrap(shared.controller.controlMark(for: shared.member).keys)
    }

    let waiting = try indicator()

    XCTAssertEqual(waiting.controller, "Presenter, declared file (PID 1)")
    XCTAssertEqual(waiting.commands.map(\.title), ["Next Slide", "Kay"])
    XCTAssertEqual(waiting.commands.map(\.keys), ["J", "K"])

    shared.permissions.decide(
      try XCTUnwrap(shared.permissions.rows.first?.id), .allowForSession)

    await waitUntil("the driver hears yes") { history(shared.controller).contains("got reply") }

    let held = try indicator()

    XCTAssertEqual(held.controller, driverName(shared.attachment))
    XCTAssertEqual(held.commands.map(\.title), ["Rerun", "Step"])
    XCTAssertEqual(held.commands.map(\.keys), ["J", ""])
    XCTAssertEqual(held.more, 0)

    shared.attachment.channel?.close()

    await waitUntil("the driver's run ends") {
      if case .ended? = shared.controller.execAttachments[shared.member]?.state { return true }
      return false
    }

    let back = try indicator()

    XCTAssertEqual(back.controller, "Presenter, declared file (PID 1)")
    XCTAssertEqual(back.commands.map(\.title), ["Next Slide", "Kay"])
    XCTAssertEqual(back.commands.map(\.keys), ["J", "K"])
  }

  /// Catches a revoke at a two-controller pane that ends one controller. The badge lists both, and
  /// Revoke All Controllers ends the connection and the driver: the rows and keys of both go, the
  /// driver is told, and the connection's commands are gone.
  func testRevokeAllAtAMemberThatIsAnAnchorEndsBothControllers() async throws {
    let shared = try await makeShared(covers: true, declaration: Self.sharedDeclaration)

    await waitUntil("the declaration reaches the panel") { !shared.permissions.rows.isEmpty }

    shared.permissions.decide(
      try XCTUnwrap(shared.permissions.rows.first?.id), .allowForSession)

    await waitUntil("the driver hears yes") { history(shared.controller).contains("got reply") }

    let names = [driverName(shared.attachment), "Presenter, declared file (PID 1)"]

    XCTAssertEqual(
      Set(shared.controller.controlMark(for: shared.member).controllers), Set(names))
    XCTAssertEqual(
      Set(shared.controller.revocations(for: shared.member).map(\.name)), Set(names))

    shared.controller.revokeController(shared.member)

    await waitUntil("the driver hears its commands ended") {
      history(shared.controller).contains("commands state: ended revoked")
    }

    XCTAssertTrue(shared.attachment.revoked)
    XCTAssertEqual(shared.authority.commands[1] ?? [], [])

    openPalette(shared.controller, on: shared.member, focus: shared.body.content)

    XCTAssertEqual(rows(shared.controller), [])
    XCTAssertNil(shared.controller.keyOwner(of: shared.member))
  }
}
