import AppKit
import AppletFixtures
import AppletKit
import BrowserInspector
import BrowserModel
import BrowserTestSupport
import ControllerPackage
import PaneModel
import ScriptHost
import ScriptWire
import XCTest

@testable import BrowserApplet
@testable import WindowKit

/// A script's browser commands and a layout's browser seed, through the window side of the host
/// API against a real browser pane and a local server.
///
/// These prove how the window finds the caller: its grant, the tab its target names, the powers
/// it holds, and what a reply says about a new tab. The browser's own tests prove what the
/// browser does with them. They cannot prove the pane on screen. The control badge's clearance is
/// proved by the UI test.
@MainActor
final class BrowserWindowTests: XCTestCase {
  private var server: FixtureServer!

  override func setUp() async throws {
    server = try await FixtureServer.start { request in
      .page(titled: String(request.path.dropFirst()).uppercased())
    }
  }

  override func tearDown() async throws {
    server.stop()
  }

  /// `services` is shared by every browser pane the fixture makes, so the panes share one table of
  /// save handles, as the app's panes do. Without it each pane gets services of its own.
  private func makeFixture(services shared: BrowserServices? = nil) -> ScriptingFixture {
    let fixture = ScriptingFixture(
      declarations: ScriptingFixture.declarations + [BrowserApplet.typeDeclaration]
        + AppletFixtures.declarations)

    fixture.makeReal = { choice in
      switch choice {
      case .browser:
        return BrowserApplet(dataStore: .nonPersistent(), services: shared ?? Self.services)

      case .browserPage(let text):
        return BrowserApplet(
          dataStore: .nonPersistent(), services: shared ?? Self.services, seed: text)

      case .hosted(let typeID):
        return AppletFixtures.make(typeID: typeID)

      default:
        return nil
      }
    }

    addTeardownBlock { @MainActor in fixture.cleanUp() }

    return fixture
  }

  private static var services: BrowserServices {
    services(savePanel: { _, _, _ in nil })
  }

  private static func services(savePanel: @escaping SavePanelPresenter) -> BrowserServices {
    BrowserServices(
      searchEngine: { .duckDuckGo }, hsts: HSTSStore(), downloadsDirectory: { nil },
      reveal: NoReveal(), capabilities: BrowserCapabilities.shipped,
      privateCapabilities: PrivateCapabilityReport(available: [.userGestureScript]),
      savePanel: savePanel)
  }

  private let both: Set<ControllerPermission> = [.paneControl, .browserNavigation, .browserRead]

  private func openBrowser(
    _ fixture: ScriptingFixture, _ controller: MainWindowController, _ pane: ScriptPaneReference,
    access: ScriptPaneAccess = .remoteControlled
  ) async throws -> (NodeID, BrowserApplet) {
    let reply = try await fixture.openPane(
      kind: "browser", beside: pane, axis: nil, directory: nil, access: access)

    guard case .record(let fields) = reply, let id = fixture.pane(of: fields["pane-id"]),
      let applet = controller.paneArea.applet(for: id) as? BrowserApplet
    else { throw ScriptCallError.failed("no browser pane in \(reply)") }

    return (id, applet)
  }

  private func command(
    _ fixture: ScriptingFixture, _ controller: MainWindowController, _ pane: NodeID,
    _ name: String, _ arguments: String = "{}", tab: String? = nil, as caller: ScriptCaller? = nil,
    holding powers: Set<ControllerPermission>? = nil,
    standing: Set<ControllerPermission>? = nil
  ) async throws -> ScriptValue {
    let target =
      tab.map { ScriptTarget.place($0) }
      ?? fixture.windows.target(
        ScriptPaneReference(window: controller.scriptWindowID, pane: pane.rawValue))

    let held = powers ?? both
    var stands: (@MainActor () -> Set<ControllerPermission>)?

    if let standing { stands = { standing } }

    return try await fixture.scripting.sendCommand(
      to: target, appletType: "browser", schemaVersion: ScriptSchemaVersion(major: 0),
      command: name, arguments: arguments, caller: caller ?? fixture.caller,
      powers: { held }, standing: stands, budget: .testing, stillAllowed: {})
  }

  /// Catches a browser open that marks a tab for a connection that does not own the pane's group,
  /// and a first tab of a controller's pane that carries no mark. The window computes the fact from
  /// the group, and the browser reads it from the command.
  func testOnlyTheGroupOwnersOpenAndFirstTabCarryTheMark() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let (pane, applet) = try await openBrowser(fixture, controller, first)
    let other = ScriptCaller(connection: 2, window: fixture.caller.window!, pane: pane)

    XCTAssertEqual(applet.tabs.map(\.record.openedByGroupOwner), [true])

    _ = try await command(fixture, controller, pane, "open", url("/a"))
    _ = try await command(fixture, controller, pane, "open", url("/b"), as: other)

    XCTAssertEqual(applet.tabs.map(\.record.openedByGroupOwner), [true, true, false])
  }

  /// Catches a browser pane one version above the build's own that is restored, and so rewritten
  /// without the fields it does not know, instead of kept byte for byte. The build before the mark
  /// knew version 1 only, so its view of a version 2 pane is this build's view of version 3. This
  /// cannot prove the older build itself.
  func testABrowserPaneOneVersionAboveTheBuildIsKeptByteForByte() throws {
    let newer = AppletDescription(
      type: BrowserDescription.typeID, version: BrowserDescription.currentVersion + 1,
      payload: .object([
        "tabs": .array([.object(["openedByGroupOwner": .bool(true), "future": .number(7)])]),
        "selected": .number(0),
      ]))

    let restorers = AppletRestorers([
      BrowserApplet.restoration(dataStore: .nonPersistent(), services: Self.services)
    ])

    let result = PaneRestoration.applet(for: newer, prepared: nil, restorers: restorers)

    XCTAssertTrue(result.isPlaceholder)
    XCTAssertEqual(result.applet.describe(), newer)
  }

  private func failure(
    _ body: () async throws -> ScriptValue
  ) async -> ScriptCallError? {
    do {
      _ = try await body()
      return nil
    } catch let error as ScriptCallError {
      return error
    } catch {
      return ScriptCallError.failed("\(error)")
    }
  }

  private func eventually(
    _ message: String, file: StaticString = #filePath, line: UInt = #line,
    _ condition: @MainActor () -> Bool
  ) async {
    let deadline = ContinuousClock.now + .seconds(15)

    while !condition() {
      guard ContinuousClock.now < deadline else {
        return XCTFail("timed out waiting until \(message)", file: file, line: line)
      }

      await Task.yield()
    }
  }

  private func url(_ path: String) -> String {
    #"{"url":"\#(server.url(path).absoluteString)"}"#
  }

  // MARK: Commands

  /// Catches a reply to open that a script cannot use to address the tab, an owner that is not the
  /// caller's connection, and a read that works for another connection. The reply names the
  /// window, pane, and tab by identity, and the next command names the tab by its identity.
  func testOpenAnswersAReferenceTheNextCommandUsesAndOnlyTheOpenerMayRead() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let (pane, applet) = try await openBrowser(fixture, controller, first)

    let reply = try await command(fixture, controller, pane, "open", url("/a"))

    guard case .record(let fields) = reply, case .string(let tab)? = fields["tab-id"],
      case .string(let window)? = fields["window-id"]
    else { return XCTFail("open answered \(reply)") }

    XCTAssertEqual(window, fixture.windowIdentity(controller.scriptWindowID))
    XCTAssertEqual(fixture.pane(of: fields["pane-id"]), pane)
    XCTAssertNil(fields["tab"], "the applet's own tab text reached the script")

    await eventually("the page loads") {
      applet.title == "A" || applet.tabCount == 2
    }

    let read = try await command(fixture, controller, pane, "read", tab: tab)

    guard case .record(let page) = read else { return XCTFail("read answered \(read)") }

    XCTAssertEqual(page["url"], .string(server.url("/a").absoluteString))

    let stranger = ScriptCaller(connection: 2, window: fixture.caller.window!, pane: pane)

    let error = await failure {
      try await self.command(fixture, controller, pane, "read", tab: tab, as: stranger)
    }

    XCTAssertEqual(error?.kind, .notFound)
    XCTAssertEqual(
      error?.text, WindowScripting.noSuchPlace.text, "a tab it may not name answers as one not open"
    )
  }

  /// Catches a grant that ends and leaves its tabs owned. A controller that acts from the browser
  /// pane itself owns no group, so the pane's control does not move when its run ends. Only the
  /// window's word to the applet clears what the run opened.
  func testEndingAGrantReleasesItsTabsEvenWhenThePanesControlStaysPut() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let (pane, applet) = try await openBrowser(fixture, controller, first)
    let own = ScriptCaller(connection: 2, window: fixture.caller.window!, pane: pane)

    let reply = try await command(
      fixture, controller, pane, "open", url("/a"), as: own)

    guard case .record(let fields) = reply, case .string(let tab)? = fields["tab-id"] else {
      return XCTFail("open answered \(reply)")
    }

    let ownGrant = AppletCaller(grant: "connection 2")

    XCTAssertEqual(applet.tabOwners.values.filter { $0 == ownGrant }.count, 1)

    let generation = controller.control(of: pane).generation

    controller.controllerEnded(2)

    XCTAssertEqual(controller.control(of: pane).generation, generation, "the control moved")
    XCTAssertEqual(
      applet.tabOwners.values.filter { $0 == ownGrant }.count, 0, "the ended grant kept its tab")

    let error = await failure {
      try await self.command(fixture, controller, pane, "read", tab: tab, as: own)
    }

    XCTAssertEqual(error?.kind, .notFound)
  }

  /// Catches a held permission at an edition other than the build's that still unlocks a command.
  /// What the build means by a kind is its own edition's meaning, so a permission held at another
  /// edition holds no power here.
  func testAPermissionHeldAtAnotherEditionUnlocksNoCommand() {
    let other: Set<ControllerPermission> = [
      ControllerPermission(.browserNavigation, edition: 0),
      ControllerPermission(.browserRead, edition: 0),
    ]

    XCTAssertEqual(WindowScripting.appletPermissions(other), [])
    XCTAssertEqual(
      WindowScripting.appletPermissions([.browserNavigation, .browserRead]),
      [.browserNavigation, .browserRead])
  }

  /// Catches a capabilities reply that does not reach a script as a record keyed by capability,
  /// one that needs a power, or one that cannot be encoded for the wire. The caller holds only
  /// pane control. The set reaches the wire as a record of keywords, and names exactly what this
  /// build implements.
  func testCapabilitiesReachAScriptAsARecordKeyedByCapabilityWithNoBrowserPower() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let (pane, _) = try await openBrowser(fixture, controller, first)

    let reply = try await command(
      fixture, controller, pane, "capabilities", holding: [.paneControl])

    guard case .record(let fields) = reply, case .record(let names)? = fields["available"] else {
      return XCTFail("capabilities answered \(reply)")
    }

    XCTAssertEqual(
      Set(names.keys),
      [
        "browser/events", "browser/frames", "browser/run-script", "browser/inject-script",
        "browser/dialogs", "browser/pdf", "browser/find", "browser/page-settings",
        "browser/cookie-store", "browser/pointer-input", "browser/key-input", "browser/save-tabs",
      ])
    XCTAssertTrue(names.values.allSatisfy { $0 == .bool(true) })
    XCTAssertNoThrow(try reply.encoded(), "an empty record fits the wire")

    let decoded = try ScriptValue.decode(try reply.encoded())

    XCTAssertEqual(decoded, reply)
  }

  /// Catches a capability name a script record cannot hold. Each name this proposal lists is a key
  /// the wire accepts, and a reply holding all of them stays inside the record's field limit.
  func testEveryListedCapabilityNameEncodesAsARecordKey() throws {
    let names = [
      "browser/events", "browser/run-script", "browser/inject-script", "browser/frames",
      "browser/dialogs", "browser/pdf", "browser/find", "browser/page-settings",
      "browser/cookie-store", "browser/pointer-input", "browser/key-input", "browser/save-tabs",
    ]
    let reply = ScriptValue.record([
      "available": .record(Dictionary(uniqueKeysWithValues: names.map { ($0, .bool(true)) }))
    ])

    XCTAssertEqual(try ScriptValue.decode(try reply.encoded()), reply)
  }

  /// Catches a command of a new power that runs for a controller holding only browser navigation
  /// and browser read. Each is refused as a missing permission, by name, and none reaches the
  /// applet.
  func testAControllerHoldingOnlyNavigationAndReadIsRefusedEveryNewPowersCommand() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let panes = try await layOut(
      fixture, controller, anchor: first.paneID,
      node: #"{"open":"fixture-powered","control":"remote-controlled"}"#, holding: both)
    let node = try XCTUnwrap(panes.last)
    let reference = ScriptPaneReference(window: controller.scriptWindowID, pane: node.rawValue)
    let applet = try XCTUnwrap(controller.paneArea.applet(for: node) as? PoweredFixture)

    let older: Set<ControllerPermission> = [.paneControl, .browserNavigation, .browserRead]

    for (name, power) in [
      ("script", "browser-script"), ("input", "browser-input"),
      ("cookies", "browser-cookies"), ("capture", "pane-capture"),
      ("network", "browser-network-read"), ("emulation", "browser-emulation"),
      ("console", "browser-console"), ("netcontrol", "browser-network-control"),
      ("debug", "browser-debug"), ("raw", "browser-inspector-raw"),
    ] {
      let error = await failure {
        try await fixture.scripting.sendCommand(
          to: fixture.windows.target(reference), appletType: "fixture-powered",
          schemaVersion: ScriptSchemaVersion(major: 0), command: name, arguments: "{}",
          caller: fixture.caller, powers: { older }, budget: .testing, stillAllowed: {})
      }

      XCTAssertEqual(error?.kind, .refused, name)
      XCTAssertTrue(error?.text.contains(power) ?? false, error?.text ?? name)
    }

    XCTAssertEqual(applet.performed, 0)
  }

  /// Catches page events that do not reach a script as plain data. An event's kind arrives as a
  /// string, the cursor and the counts as whole numbers, and the reply names the kinds the caller
  /// may see, so a helper can tell a hidden kind from a quiet page. The reply fits the wire.
  func testNextEventsReachesAScriptAsRecordsWithKindsAsStrings() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let (pane, applet) = try await openBrowser(fixture, controller, first)

    let opened = try await command(fixture, controller, pane, "open", url("/a"))

    guard case .record(let fields) = opened, case .string(let tab)? = fields["tab-id"] else {
      return XCTFail("open answered \(opened)")
    }

    await eventually("the page loads") { applet.title == "A" && !applet.tab.isLoading }

    let reply = try await command(
      fixture, controller, pane, "next-events", #"{"cursor": 0, "timeout-ms": 0}"#, tab: tab)

    guard case .record(let body) = reply, case .array(let events)? = body["events"],
      case .array(let kinds)? = body["kinds"]
    else { return XCTFail("next-events answered \(reply)") }

    XCTAssertEqual(fields["cursor"], .integer(0), "open answers with the buffer's starting cursor")
    XCTAssertEqual(body["dropped"], .integer(0))
    XCTAssertTrue(kinds.contains(.string("navigation-finished")))
    XCTAssertFalse(kinds.contains(.string("dialog-opened")), "browser read sees no dialog text")

    let names = events.compactMap { value -> String? in
      if case .record(let event) = value, case .string(let kind)? = event["kind"] { return kind }

      return nil
    }

    XCTAssertTrue(names.contains("navigation-finished"), "\(names)")
    XCTAssertNoThrow(try reply.encoded())
  }

  /// Catches a browser read allowed once for one command that starts a standing record of a tab's
  /// addresses. The script's host marks the powers that stand for the run, and the window hands them
  /// to the applet beside the ones held for this command.
  func testAReadAllowedOnceForOneCommandRecordsNothingAfterIt() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let (pane, applet) = try await openBrowser(fixture, controller, first)
    let opened = try await command(
      fixture, controller, pane, "open", url("/a"), holding: both,
      standing: [.paneControl, .browserNavigation])

    guard case .record(let fields) = opened, case .string = fields["tab-id"] else {
      return XCTFail("open answered \(opened)")
    }

    await eventually("the page loads") { applet.title == "A" && !applet.tab.isLoading }

    let id = try XCTUnwrap(applet.tabs.last?.id)

    XCTAssertEqual(applet.eventHub.log(for: id)?.newest, 0)
  }

  /// Catches a run that holds browser read from before page events grew it, and still reads events
  /// or frames. It gets the refusal that names the power. A run holding browser script reads both,
  /// since next-events and list-frames take browser script in place of browser read.
  func testAnOldReadEditionGetsNoEventsAndBrowserScriptAloneGetsThemBoth() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let (pane, _) = try await openBrowser(fixture, controller, first)
    let opened = try await command(fixture, controller, pane, "open", url("/a"))

    guard case .record(let fields) = opened, case .string(let tab)? = fields["tab-id"] else {
      return XCTFail("open answered \(opened)")
    }

    for name in ["next-events", "list-frames"] {
      let error = await failure {
        try await self.command(
          fixture, controller, pane, name, "{}", tab: tab,
          holding: [
            .paneControl, .browserNavigation, ControllerPermission(.browserRead, edition: 0),
          ])
      }

      XCTAssertEqual(error?.kind, .refused, name)
      XCTAssertTrue(error?.text.contains("browser-read") ?? false, error?.text ?? name)

      let reply = try await self.command(
        fixture, controller, pane, name, "{}", tab: tab,
        holding: [.paneControl, .browserNavigation, .browserScript])

      guard case .record = reply else { return XCTFail("\(name) answered \(reply)") }
    }
  }

  /// Catches a script holding only browser script that cannot see a dialog or answer it, or whose
  /// result does not arrive as bytes. Through the window's call path, such a run opens a tab, runs a
  /// script that raises a confirmation, sees the dialog event that browser read would hide, answers
  /// it, and reads the result as a byte string beside its offset.
  func testABrowserScriptRunSeesAnswersADialogAndReadsItsResultAsBytes() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let (pane, applet) = try await openBrowser(fixture, controller, first)
    let power: Set<ControllerPermission> = [.paneControl, .browserNavigation, .browserScript]

    let opened = try await command(fixture, controller, pane, "open", url("/a"), holding: power)

    guard case .record(let fields) = opened, case .string(let tab)? = fields["tab-id"],
      case .integer(let start)? = fields["cursor"]
    else { return XCTFail("open answered \(opened)") }

    await eventually("the page loads") { applet.title == "A" && !applet.tab.isLoading }

    let started = try await command(
      fixture, controller, pane, "run-script", #"{"source": "return confirm('through the wire')"}"#,
      tab: tab, holding: power)

    guard case .record(let run) = started, case .string(let handle)? = run["handle"] else {
      return XCTFail("run-script answered \(started)")
    }

    var dialog: String?
    var cursor = start
    let deadline = ContinuousClock.now + .seconds(15)

    while dialog == nil, ContinuousClock.now < deadline {
      let reply = try await command(
        fixture, controller, pane, "next-events", #"{"cursor": \#(cursor), "timeout-ms": 0}"#,
        tab: tab, holding: power)

      if case .record(let body) = reply {
        if case .integer(let next)? = body["cursor"] { cursor = next }

        if case .array(let events)? = body["events"] {
          for case .record(let event) in events where event["kind"] == .string("dialog-opened") {
            if case .string(let id)? = event["dialog"] { dialog = id }
          }
        }
      }

      await Task.yield()
    }

    let id = try XCTUnwrap(dialog, "no dialog event reached a script holding browser script")

    _ = try await command(
      fixture, controller, pane, "answer-dialog", #"{"dialog": "\#(id)", "action": "accept"}"#,
      tab: tab, holding: power)

    var chunk: ScriptValue?

    while chunk == nil, ContinuousClock.now < deadline {
      let reply = try await command(
        fixture, controller, pane, "read-result", #"{"handle": "\#(handle)", "offset": 0}"#,
        tab: tab, holding: power)

      if case .record(let body) = reply, body["data"] != nil { chunk = reply }

      await Task.yield()
    }

    guard case .record(let body)? = chunk else { return XCTFail("no chunk") }

    XCTAssertEqual(body["data"], .bytes(Data("true".utf8)))
    XCTAssertEqual(body["offset"], .integer(0))
    XCTAssertNoThrow(try chunk?.encoded())
  }

  /// Catches a command that runs without its power, with a message that does not say what to do,
  /// and a power that unlocks the other kind's commands.
  func testACommandWithoutItsPowerIsRefusedWithTheNameOfThePower() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let (pane, applet) = try await openBrowser(fixture, controller, first)

    for (name, held) in [
      ("open", Set<ControllerPermission>([.paneControl])),
      ("open", Set<ControllerPermission>([.paneControl, .browserRead])),
    ] {
      let error = await failure {
        try await self.command(
          fixture, controller, pane, name, self.url("/a"), holding: held)
      }

      XCTAssertEqual(error?.kind, .refused, name)
      XCTAssertTrue(error?.text.contains("browser-navigation") ?? false, error?.text ?? "")
    }

    XCTAssertEqual(applet.tabCount, 1)
    XCTAssertEqual(server.requests.count, 0)
  }

  /// Catches an error code with no script meaning: a busy refusal must read as busy, which the
  /// script retries. A rate-limited refusal reads as its own kind, and so does a wait that ended.
  /// A missing power or an unowned tab reads as refused. Each message reaches the script with the
  /// applet's reason.
  func testTheNewCodesReachAScriptAsRefusedOrBusyWithTheirReason() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let panes = try await layOut(
      fixture, controller, anchor: first.paneID,
      node: #"{"open":"fixture-powered","control":"remote-controlled"}"#, holding: both)
    let id = try XCTUnwrap(panes.last).rawValue

    let reference = ScriptPaneReference(window: controller.scriptWindowID, pane: id)

    for (code, kind) in [
      ("permission-missing", ScriptFailureKind.refused), ("not-owned", .refused),
      ("busy", .busy), ("unsupported-capability", .unsupported),
      ("rate-limited", .rateLimited), ("ended", .ended),
    ] {
      let error = await failure {
        try await fixture.scripting.sendCommand(
          to: fixture.windows.target(reference), appletType: "fixture-powered",
          schemaVersion: ScriptSchemaVersion(major: 0), command: "fail",
          arguments: #"{"code":"\#(code)"}"#, caller: fixture.caller, powers: { [] },
          budget: .testing, stillAllowed: {})
      }

      XCTAssertEqual(error?.kind, kind, code)
      XCTAssertEqual(error?.text, "the fixture refused with \(code)")
    }
  }

  /// Catches a generic tab open from a script that reaches a browser. The refusal names the
  /// browser's own command. A terminal's tab open is not touched by it.
  func testAScriptsGenericTabOpenIsRefusedForABrowserAndNamesItsOpenCommand() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let (pane, applet) = try await openBrowser(fixture, controller, first)

    let reference = ScriptPaneReference(window: controller.scriptWindowID, pane: pane.rawValue)
    let error = await failure {
      try await fixture.openTab(pane: reference, directory: nil)
    }

    XCTAssertEqual(error?.kind, .refused)
    XCTAssertTrue(error?.text.contains("open command") ?? false, error?.text ?? "")
    XCTAssertEqual(applet.tabCount, 1)
  }

  // MARK: Powers asked about

  /// Catches the window naming the wrong power for a call, which would make the host ask about the
  /// wrong thing or nothing.
  func testTheWindowNamesTheExtraPowerEachCallNeeds() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let (pane, _) = try await openBrowser(fixture, controller, first)
    let target = fixture.windows.target(
      ScriptPaneReference(window: controller.scriptWindowID, pane: pane.rawValue))
    let caller = fixture.caller

    func power(_ name: String) -> ControllerPermission? {
      fixture.scripting.extraPower(
        for: .sendCommand(
          pane: target, appletType: "browser", schemaVersion: ScriptSchemaVersion(major: 0),
          command: name, arguments: "{}"), caller: caller)
    }

    XCTAssertEqual(power("open"), .browserNavigation)
    XCTAssertEqual(power("select"), .browserNavigation)
    XCTAssertEqual(power("read"), .browserRead)

    for name in ["click", "scroll", "press-key", "type-text"] {
      XCTAssertEqual(power(name), .browserInput, name)
    }

    XCTAssertNil(power("wave"), "an unknown command needs no power to be refused")

    let anchor = target
    let paneIdentity = fixture.windows.paneIdentity(pane, in: controller.scriptWindowID)
    let withURL = #"{"open":"browser","control":"remote-controlled","url":"https://example.com"}"#
    let plain = #"{"open":"browser","control":"remote-controlled"}"#

    func layoutPower(_ node: String) -> ControllerPermission? {
      let layout =
        #"{"split":"row","children":[{"pane-id":"\#(paneIdentity)"},\#(node)]}"#

      return fixture.scripting.extraPower(
        for: .requestLayout(pane: anchor, layout: layout), caller: caller)
    }

    XCTAssertEqual(layoutPower(withURL), .browserNavigation)
    XCTAssertNil(layoutPower(plain))
  }

  // MARK: Layouts

  private func layOut(
    _ fixture: ScriptingFixture, _ controller: MainWindowController, anchor: NodeID, node: String,
    holding powers: Set<ControllerPermission>
  ) async throws -> [NodeID] {
    let identity = fixture.windows.paneIdentity(anchor, in: controller.scriptWindowID)
    let layout = #"{"split":"row","children":[{"pane-id":"\#(identity)"},\#(node)]}"#
    let reply = try await fixture.scripting.requestLayout(
      anchor: fixture.windows.target(
        ScriptPaneReference(window: controller.scriptWindowID, pane: anchor.rawValue)),
      layout: layout, caller: fixture.caller, powers: { powers }, stillAllowed: {})

    guard case .record(let fields) = reply, case .array(let panes)? = fields["panes"] else {
      throw ScriptCallError.failed("no panes in \(reply)")
    }

    return panes.compactMap {
      guard case .record(let pane) = $0 else { return nil }

      return fixture.pane(of: pane["pane-id"])
    }
  }

  /// Catches a seeded browser pane that loads nothing, one made without browser navigation, and a
  /// first tab that is not the layout caller's. The seed is a loopback address and goes over HTTP.
  func testALayoutSeedsABrowserPaneAndTheFirstTabBelongsToTheCaller() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let seed = server.url("/seeded").absoluteString
    let node = #"{"open":"browser","control":"remote-controlled","url":"\#(seed)"}"#

    let refused = await failure {
      _ = try await self.layOut(
        fixture, controller, anchor: first.paneID, node: node, holding: [.paneControl])
      return .null
    }

    XCTAssertEqual(refused?.kind, .refused)
    XCTAssertTrue(refused?.text.contains("browser-navigation") ?? false, refused?.text ?? "")
    XCTAssertEqual(controller.paneIDs.count, 1, "a refused layout left a pane")
    XCTAssertEqual(server.requests.count, 0)

    let panes = try await layOut(
      fixture, controller, anchor: first.paneID, node: node, holding: both)
    let created = try XCTUnwrap(panes.last)
    let applet = try XCTUnwrap(controller.paneArea.applet(for: created) as? BrowserApplet)

    await eventually("the seed loads") { applet.title == "SEEDED" }

    XCTAssertEqual(server.requests.filter { $0.path == "/seeded" }.count, 1)
    XCTAssertEqual(applet.tabOwners.count, 1)
    XCTAssertEqual(
      applet.tabOwners.values.first, AppletCaller(grant: "connection \(fixture.caller.connection)"))
  }

  /// Catches a browser pane opened with open-pane whose first tab the opener cannot drive. The
  /// layout path owns it for the caller, and so must this one. A disconnected pane has no
  /// controller, so its first tab stays unowned.
  func testAnOpenedBrowserPaneStartsWithItsFirstTabOwnedByTheOpener() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()

    let (_, remote) = try await openBrowser(fixture, controller, first)

    XCTAssertEqual(remote.tabOwners.count, 1)
    XCTAssertEqual(
      remote.tabOwners.values.first, AppletCaller(grant: "connection \(fixture.caller.connection)"))

    let (_, plain) = try await openBrowser(fixture, controller, first, access: .disconnected)

    XCTAssertEqual(plain.tabOwners.count, 0, "a disconnected pane's first tab was owned")
  }

  /// Catches a seed that bypasses the scheme rule, a url on a pane that is not a browser, and a
  /// layout browser with no url that starts anywhere but blank. A disconnected browser pane gets
  /// no owner for its first tab.
  func testALayoutSeedMeetsTheSchemeRuleAndOnlyABrowserTakesOne() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()

    for bad in [
      "javascript:alert(1)", " JaVaScRiPt:alert(1) ", "data:text/html,x", "FILE:///etc/hosts",
    ] {
      let node = #"{"open":"browser","url":"\#(bad)"}"#
      let error = await failure {
        _ = try await self.layOut(
          fixture, controller, anchor: first.paneID, node: node, holding: self.both)
        return .null
      }

      XCTAssertEqual(error?.kind, .badArgument, bad)
    }

    let elsewhere = await failure {
      _ = try await self.layOut(
        fixture, controller, anchor: first.paneID,
        node: #"{"open":"fixture-slides","url":"https://example.com"}"#, holding: self.both)
      return .null
    }

    XCTAssertEqual(elsewhere?.kind, .badArgument)
    XCTAssertEqual(controller.paneIDs.count, 1)

    let panes = try await layOut(
      fixture, controller, anchor: first.paneID, node: #"{"open":"browser"}"#, holding: both)
    let applet = try XCTUnwrap(controller.paneArea.applet(for: panes.last!) as? BrowserApplet)

    XCTAssertNil(applet.tab.record.url)
    XCTAssertEqual(applet.tabOwners.count, 0, "a disconnected pane's first tab was owned")
    XCTAssertEqual(server.requests.count, 0)
  }

  /// Catches a layout that gives a browser pane an exec driver, which the browser does not take.
  func testALayoutCannotGiveABrowserAnExecDriver() async throws {
    let fixture = makeFixture()
    let (controller, first) = try fixture.openWindow()
    let node = #"{"open":"browser","exec":{"argv":["/usr/bin/true"]}}"#

    let error = await failure {
      _ = try await self.layOut(
        fixture, controller, anchor: first.paneID, node: node, holding: self.both)
      return .null
    }

    XCTAssertEqual(error?.kind, .refused)
    XCTAssertEqual(controller.paneIDs.count, 1)
  }

  // MARK: Saving tabs

  private func handle(_ reply: ScriptValue) throws -> String {
    guard case .record(let fields) = reply, case .string(let handle)? = fields["handle"] else {
      XCTFail("save-tabs answered \(reply)")
      throw ScriptCallError.failed("no handle")
    }

    return handle
  }

  /// Catches a revocation, a run's end, a pane's close, or a window's close that a program's waiting
  /// save reads as not found or as refused, that leaves the panel up, or after which the program
  /// can still raise a panel. The window tells the browser before it fails the waits it holds, so
  /// the wait fails as ended, and the panel is dismissed. A save sent afterwards shows nothing.
  func testARevocationARunEndOrAPaneCloseWhileThePanelIsUpFailsTheWaitAsEnded() async throws {
    let ends: [(String, @MainActor (MainWindowController, NodeID, UInt64) -> Void)] = [
      (
        "revocation",
        { controller, pane, connection in
          controller.revokeController(owner: GroupOwner(connection: connection), of: pane)
        }
      ),
      ("run end", { controller, _, connection in controller.controllerEnded(connection) }),
      ("pane close", { controller, pane, _ in controller.closePane(pane, appletEnded: false) }),
      ("window close", { controller, _, _ in controller.window?.close() }),
    ]

    for (name, end) in ends {
      let panel = WindowSavePanel()
      let fixture = makeFixture(services: Self.services(savePanel: panel.present))
      let (controller, first) = try fixture.openWindow()
      let (pane, _) = try await openBrowser(fixture, controller, first)
      let saved = try handle(
        try await command(fixture, controller, pane, "save-tabs", holding: [.paneControl]))

      let waiting = Task { @MainActor in
        await failure {
          try await self.command(
            fixture, controller, pane, "wait-save", #"{"handle":"\#(saved)"}"#,
            holding: [.paneControl])
        }
      }

      await eventually("the wait is held") { controller.dispatcher.pendingCount == 1 }

      end(controller, pane, fixture.caller.connection)

      let error = await waiting.value

      XCTAssertEqual(error?.kind, .ended, "\(name): \(error?.text ?? "")")
      XCTAssertEqual(panel.dismissals, 1, name)

      let again = await failure {
        try await self.command(fixture, controller, pane, "save-tabs", holding: [.paneControl])
      }

      XCTAssertNotNil(again, "\(name): a save after the end went through")
      XCTAssertEqual(panel.shown, 1, name)
    }
  }

  /// Catches a program's save of a pane outside its targets, which would show the user's panel for
  /// a pane the program may not name. A browser pane the user made answers not found, and no panel
  /// shows.
  func testASaveOfAPaneOutsideTheProgramsTargetsIsNotFoundAndShowsNoPanel() async throws {
    let panel = WindowSavePanel()
    let fixture = makeFixture(services: Self.services(savePanel: panel.present))
    let (controller, first) = try fixture.openWindow()
    let users = try XCTUnwrap(controller.openPane(.browser, axis: .row, from: first.paneID))

    let error = await failure {
      try await self.command(fixture, controller, users, "save-tabs", holding: [.paneControl])
    }

    XCTAssertEqual(error?.kind, .notFound)
    XCTAssertEqual(panel.shown, 0)
  }

  /// Catches two panels raised in one window. With a program's panel up for one browser pane, a
  /// save of another browser pane of the same window is refused as busy, and shows nothing.
  func testASecondSaveWhileAPanelIsUpInTheWindowIsRefused() async throws {
    let panel = WindowSavePanel()
    let fixture = makeFixture(services: Self.services(savePanel: panel.present))
    let (controller, first) = try fixture.openWindow()
    let (one, _) = try await openBrowser(fixture, controller, first)
    let (two, _) = try await openBrowser(fixture, controller, first)

    _ = try handle(
      try await command(fixture, controller, one, "save-tabs", holding: [.paneControl]))

    let error = await failure {
      try await self.command(fixture, controller, two, "save-tabs", holding: [.paneControl])
    }

    XCTAssertEqual(error?.kind, .busy)
    XCTAssertEqual(panel.shown, 1)
  }

  /// Catches a newer program on an older uniterm that is told something other than the command's
  /// name. A browser pane whose schema predates the save commands answers each as an unknown
  /// command that names it, and the applet never sees it.
  func testAnOlderUnitermNamesTheUnknownSaveCommand() {
    let older = OlderBrowser()
    let dispatcher = ControlDispatcher { $0() }
    var answers: [String: AppletCommandError] = [:]

    for name in ["save-tabs", "wait-save", "discard-save"] {
      dispatcher.submit(
        AppletCommandSubmission(
          appletType: "browser", schemaVersion: AppletSchemaVersion(0, 0), name: name,
          arguments: .object([:])),
        to: older, authority: { nil },
        caller: { CommandCaller(identity: AppletCaller(grant: "connection 1")) },
        reply: { result in
          if case .failure(let error) = result { answers[name] = error }
        })
    }

    for name in ["save-tabs", "wait-save", "discard-save"] {
      XCTAssertEqual(answers[name]?.code, .unknownCommand, name)
      XCTAssertTrue(answers[name]?.message.contains("\"\(name)\"") ?? false, name)
    }

    XCTAssertEqual(older.performed, 0)
  }
}

/// A save panel that shows nothing and never answers on its own. It counts the panels it showed
/// and the ones dismissed, and a dismissal answers nil, as the system's panel does.
@MainActor
final class WindowSavePanel {
  private(set) var shown = 0
  private(set) var dismissals = 0

  var present: SavePanelPresenter {
    { [weak self] _, _, completion in
      guard let self else { return nil }

      shown += 1

      return SavePanelSession { [weak self] in
        self?.dismissals += 1
        completion(nil)
      }
    }
  }
}

/// A browser pane of a build that predates the save commands: the browser's schema without them.
@MainActor
private final class OlderBrowser: FakeApplet, AppletCommandHandling {
  private(set) var performed = 0
  let events = AppletEventOutlet()

  let commandSchema: AppletCommandSchema = {
    let current = BrowserApplet.remoteSchema

    return AppletCommandSchema(
      appletType: current.appletType, version: current.version,
      commands: current.commands.filter {
        !["save-tabs", "wait-save", "discard-save"].contains($0.name)
      },
      events: current.events)
  }()

  override init() {
    super.init()
    typeID = "browser"
  }

  func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError) -> AppletCommandReply {
    performed += 1

    return .immediate(.object([:]))
  }
}

@MainActor
private final class NoReveal: FileRevealing {
  func reveal(_ url: URL) {}
}

extension ScriptPaneReference {
  fileprivate var paneID: NodeID { NodeID(rawValue: pane) }
}
