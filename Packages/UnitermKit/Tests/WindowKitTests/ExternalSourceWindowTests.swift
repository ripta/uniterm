import AppKit
import AppletKit
import DefaultsTestSupport
import DirectoryTestSupport
import PaneModel
import Preferences
import ProcessInspection
import ScriptHost
import ScriptWire
import StatusKit
import XCTest

@testable import WindowKit

/// An external program's calls against real windows, with fake applets. The program has no pane, so
/// each window it touches is the window its first pane opened in. A test with no window open
/// builds one through the factory the app hands the window set.
@MainActor
final class ExternalSourceWindowTests: XCTestCase {
  private var testDefaults: TestDefaults!
  private var windows: WindowSet!
  private var scripting: WindowScripting!
  private var sleeps = 0
  private var onSleep: @MainActor () -> Void = {}
  private var appIsActive = false

  private let owner = GroupOwner(connection: 5)

  private static let declarations = [
    AppletTypeDeclaration(
      typeID: "fake", displayName: "Fake", symbolName: "questionmark", opens: [],
      controlSupport: [.remoteControlled]),
    AppletTypeDeclaration(
      typeID: "terminal", displayName: "Terminal", symbolName: "terminal", opens: [],
      controlSupport: [.remoteControlled]),
  ]

  override func setUp() async throws {
    testDefaults = TestDefaults(prefix: "uniterm-external-window-test")

    let store = SettingsStore(defaults: testDefaults.defaults)
    let appearance = AppearanceController(store: store)
    let declarations = Self.declarations

    windows = WindowSet(
      visibleFrame: { _ in NSRect(x: 0, y: 0, width: 4000, height: 3000) },
      makeRoutedController: { identifier, applet in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier,
          appletTypes: declarations, startingWith: applet,
          directories: .testing(), makeApplet: { _, _ in FakeApplet() }
        ).detachFromRealScreen()
      },
      makeController: { identifier, directory in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingIn: directory,
          appletTypes: declarations, directories: .testing(), makeApplet: { _, _ in FakeApplet() }
        ).detachFromRealScreen()
      })

    windows.programPanes = WindowSet.ProgramPanes(
      declarations: declarations, makeApplet: { _, _ in FakeApplet() })

    scripting = WindowScripting(
      windows: windows, directories: .testing(),
      sheetSleeper: { [unowned self] in
        sleeps += 1
        onSleep()
        await Task.yield()
      },
      appIsActive: { [unowned self] in appIsActive })
  }

  override func tearDown() async throws {
    for controller in windows.controllers { controller.window?.close() }

    testDefaults.discard()

    testDefaults = nil
    windows = nil
    scripting = nil
  }

  // MARK: Helpers

  private func caller(window: UInt64? = nil) -> ScriptCaller {
    ScriptCaller(connection: 5, source: .external(window: window))
  }

  private func openFirst(
    access: ScriptPaneAccess = .remoteControlled, axis: ScriptAxis? = nil,
    stillAllowed: @MainActor () throws -> Void = {}
  ) async throws -> (window: UInt64, pane: NodeID) {
    var opened: UInt64?

    let reply = try await scripting.openPane(
      kind: "terminal", beside: .ownWindow, axis: axis, directory: nil, access: access,
      caller: caller(), stillAllowed: stillAllowed, windowOpened: { opened = $0 })

    guard case .record(let fields) = reply, case .string(let text)? = fields["window-id"],
      case .window(let window)? = windows.placeIdentities.place(of: text),
      let pane = windows.pane(of: fields["pane-id"])
    else { throw ScriptCallError.failed("no pane in \(reply)") }

    XCTAssertEqual(opened, window, "the window is recorded before the call returns")

    return (window, pane)
  }

  private func openLater(window: UInt64, axis: ScriptAxis? = nil) async throws -> NodeID {
    let reply = try await scripting.openPane(
      kind: "terminal", beside: .ownWindow, axis: axis, directory: nil, access: .remoteControlled,
      caller: caller(window: window), stillAllowed: {}, windowOpened: { _ in })

    guard case .record(let fields) = reply, let pane = windows.pane(of: fields["pane-id"]) else {
      throw ScriptCallError.failed("no pane in \(reply)")
    }

    return pane
  }

  private func expect(
    _ kind: ScriptFailureKind, _ fragment: String, file: StaticString = #filePath,
    line: UInt = #line, _ body: () async throws -> Any
  ) async {
    do {
      let value = try await body()
      XCTFail("the call succeeded with \(value)", file: file, line: line)
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, kind, error.text, file: file, line: line)
      XCTAssertTrue(error.text.contains(fragment), error.text, file: file, line: line)
    } catch {
      XCTFail("\(error)", file: file, line: line)
    }
  }

  private func controller(_ window: UInt64) throws -> MainWindowController {
    try XCTUnwrap(windows.controllers.first { $0.scriptWindowID == window })
  }

  // MARK: Where the first pane lands

  /// Catches a first pane that opens a window of its own while one is open, and one whose group
  /// claims the user's pane. It lands beside the focused pane, in the program's own group, and the
  /// group holds only the new pane.
  func testTheFirstPaneOpensBesideTheFocusedPaneInItsOwnGroup() async throws {
    let user = try windows.open()
    let before = user.paneIDs

    let (window, pane) = try await openFirst()

    XCTAssertEqual(window, user.scriptWindowID)
    XCTAssertEqual(windows.controllers.count, 1)
    XCTAssertEqual(user.paneIDs.count, before.count + 1)

    let group = try XCTUnwrap(user.paneArea.tree.groups.first { $0.owner == owner })

    XCTAssertEqual(group.members, [pane])
    XCTAssertNil(group.source)
    XCTAssertEqual(group.content.paneIDs, [pane], "the user's pane is outside the group")
    XCTAssertEqual(user.control(of: pane).access, .remoteControlled)
    XCTAssertNil(user.owner(of: before[0]))
  }

  /// Catches a program that opens a window while none is open, or that has none made for it. It
  /// lands in a new window, which holds one pane in the program's group, and the window is not
  /// made key while uniterm is in the background.
  func testTheFirstPaneOpensANewWindowWhenNoneIsOpen() async throws {
    XCTAssertTrue(windows.controllers.isEmpty)

    let (window, pane) = try await openFirst()

    XCTAssertEqual(windows.controllers.count, 1)

    let made = try controller(window)

    XCTAssertEqual(made.paneIDs, [pane])
    XCTAssertEqual(made.owner(of: pane), owner)
    XCTAssertEqual(made.control(of: pane).access, .remoteControlled)

    XCTAssertTrue(made.shownWithoutKey, "a background app's new window is not made key")
  }

  /// Catches a new window that is made key while uniterm is active, which the program's open must
  /// not suppress. The same open with the app active shows the window the ordinary way.
  func testANewWindowIsMadeKeyWhileTheAppIsActive() async throws {
    appIsActive = true

    let (window, _) = try await openFirst()

    XCTAssertFalse(try controller(window).shownWithoutKey)
  }

  /// Catches a program whose authority ends while a sheet holds its open, which then opens a pane
  /// or a window owned by a dead connection. The open checks again after the wait, and opens nothing.
  func testAuthorityEndingDuringTheSheetWaitOpensNothing() async throws {
    let user = try windows.open()
    let window = try XCTUnwrap(user.window)

    window.orderFrontRegardless()

    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.beginSheet(sheet, completionHandler: nil)

    var revoked = false

    onSleep = {
      revoked = true
      window.endSheet(sheet)
    }

    await expect(.refused, "revoked") {
      try await self.openFirst(stillAllowed: {
        if revoked { throw ScriptCallError.refused("revoked") }
      })
    }

    XCTAssertEqual(user.paneIDs.count, 1)
    XCTAssertEqual(windows.controllers.count, 1)
  }

  /// Catches two first opens from one program that both see no window during the wait and land in
  /// different windows. The second is refused by name while the first is still opening.
  func testASecondFirstOpenDuringTheWaitIsRefusedByName() async throws {
    let user = try windows.open()
    let window = try XCTUnwrap(user.window)

    window.orderFrontRegardless()

    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.beginSheet(sheet, completionHandler: nil)

    var second: Task<ScriptValue, any Error>?

    onSleep = { [unowned self] in
      if second == nil {
        second = Task { @MainActor in
          try await self.scripting.openPane(
            kind: "terminal", beside: .ownWindow, axis: nil, directory: nil,
            access: .remoteControlled, caller: self.caller(), stillAllowed: {},
            windowOpened: { _ in })
        }
      }

      window.endSheet(sheet)
    }

    let (opened, _) = try await openFirst()

    do {
      _ = try await XCTUnwrap(second).value
      XCTFail("the second first open succeeded")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .busy)
      XCTAssertTrue(error.text.contains("first pane is still opening"), error.text)
    }

    XCTAssertEqual(opened, user.scriptWindowID)
    XCTAssertEqual(windows.controllers.count, 1)
  }

  /// Catches a window opened for a program when a sheet is up, which the router treats as full.
  /// With no program panes to make a window, the open is refused with a named reason.
  func testWithNoWindowAndNoFactoryTheOpenIsRefused() async throws {
    windows.programPanes = nil

    await expect(.refused, "no window to open a pane in") {
      try await self.openFirst()
    }
  }

  /// Catches an open right after the program's approval closes that opens a new window because the
  /// sheet has not left yet. The open waits for the sheet, then lands beside the focused pane.
  func testAnOpenWaitsForASheetThatJustAnsweredToLeave() async throws {
    let user = try windows.open()
    let window = try XCTUnwrap(user.window)

    window.orderFrontRegardless()

    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.beginSheet(sheet, completionHandler: nil)

    onSleep = { window.endSheet(sheet) }

    let (opened, _) = try await openFirst()

    XCTAssertGreaterThan(sleeps, 0)
    XCTAssertEqual(opened, user.scriptWindowID)
    XCTAssertEqual(windows.controllers.count, 1, "no new window opened for the open")
  }

  /// Catches a sheet that never leaves holding the open forever. The wait is bounded, and the open
  /// then goes to a new window as the router's answer.
  func testASheetThatStaysSendsTheOpenToANewWindow() async throws {
    let user = try windows.open()
    let window = try XCTUnwrap(user.window)

    window.orderFrontRegardless()

    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.beginSheet(sheet, completionHandler: nil)
    defer { window.endSheet(sheet) }

    let (opened, _) = try await openFirst()

    XCTAssertEqual(sleeps, RoutedOpener.sheetPolls)
    XCTAssertNotEqual(opened, user.scriptWindowID)
    XCTAssertEqual(windows.controllers.count, 2)
  }

  // MARK: Later opens

  /// Catches a later open that lands beside the user's focus, or in another window. It lands
  /// beside the program's newest pane that is still open, and joins the same group.
  func testLaterOpensLandBesideTheNewestOwnPane() async throws {
    let user = try windows.open()
    let (window, first) = try await openFirst()
    let second = try await openLater(window: window)
    let third = try await openLater(window: window)

    XCTAssertEqual(user.memberPanes(ofOwner: owner), [first, second, third])
    XCTAssertEqual(user.paneArea.tree.groups.filter { $0.owner == owner }.count, 1)
    XCTAssertEqual(windows.controllers.count, 1)
  }

  /// Catches a program whose panes all closed that loses its window, or one that splits the user's
  /// pane into its group. It splits the largest pane of the window and starts a new group around
  /// the new pane alone.
  func testWithNoPaneLeftALaterOpenSplitsTheLargestPane() async throws {
    let user = try windows.open()
    let (window, first) = try await openFirst()
    let userPane = try XCTUnwrap(user.paneIDs.first { $0 != first })

    user.closePane(first, appletEnded: true)
    XCTAssertEqual(user.memberPanes(ofOwner: owner), [])

    let next = try await openLater(window: window)

    XCTAssertEqual(user.memberPanes(ofOwner: owner), [next])
    XCTAssertNil(user.owner(of: userPane))
  }

  /// Catches an open that finds no room and splits anyway, or fails without saying why.
  func testAnOpenWithNoRoomIsRefusedWithAReason() async throws {
    let user = try windows.open()
    let (window, _) = try await openFirst()

    user.window?.setContentSize(NSSize(width: 60, height: 40))
    user.window?.contentView?.layoutSubtreeIfNeeded()

    await expect(.refused, "no room") {
      try await self.openLater(window: window)
    }
  }

  // MARK: Reach

  /// Catches a program that reaches the user's panes or the tabs it did not open. It addresses its
  /// own panes, each behind its remote-control switch, and nothing else in its window.
  func testAnExternalProgramReachesOnlyThePanesItOpened() async throws {
    let user = try windows.open()
    let userPane = user.paneIDs[0]
    let (window, own) = try await openFirst()

    let listing = try scripting.listPanes(
      window: windows.windowIdentity(window), caller: caller(window: window))

    guard case .array(let rows) = listing else { return XCTFail("\(listing)") }

    let panes = rows.compactMap { row -> NodeID? in
      guard case .record(let fields) = row else { return nil }

      return windows.pane(of: fields["pane-id"])
    }

    XCTAssertEqual(panes, [own])

    await expect(.notFound, "No place with that identity") {
      try await self.scripting.openTab(
        pane: windows.target(ScriptPaneReference(window: window, pane: userPane.rawValue)),
        directory: nil,
        caller: self.caller(window: window), stillAllowed: {})
    }

    user.disconnect(own)

    await expect(.refused, "disconnected") {
      try await self.scripting.openTab(
        pane: windows.target(ScriptPaneReference(window: window, pane: own.rawValue)),
        directory: nil,
        caller: self.caller(window: window), stillAllowed: {})
    }
  }

  /// Catches reach that spills into another window. Reach is the caller's own window, so a pane
  /// named under another window is not found. It does not move a pane between windows.
  func testAPaneNamedUnderAnotherWindowIsOutsideTheProgramsReach() async throws {
    let user = try windows.open()
    let (window, own) = try await openFirst()
    let elsewhere = try windows.open()

    await expect(.notFound, "No place with that identity") {
      try await self.scripting.openTab(
        pane: windows.target(
          ScriptPaneReference(window: elsewhere.scriptWindowID, pane: own.rawValue)),
        directory: nil, caller: self.caller(window: window), stillAllowed: {})
    }

    XCTAssertNotEqual(elsewhere.scriptWindowID, user.scriptWindowID)
  }

  // MARK: Refusals

  /// Catches a call that needs a window making one for a program that has none.
  func testCallsThatNeedAWindowAreRefusedBeforeTheFirstPane() async throws {
    _ = try windows.open()

    await expect(.refused, "Open a pane first") {
      try self.scripting.listWindows(caller: self.caller())
    }
    await expect(.refused, "Open a pane first") {
      try self.scripting.listPanes(window: self.windows.windowIdentity(1), caller: self.caller())
    }
    await expect(.refused, "Open a pane first") {
      try await self.scripting.openTab(
        pane: windows.target(ScriptPaneReference(window: 1, pane: 1)), directory: nil,
        caller: self.caller(), stillAllowed: {})
    }

    XCTAssertEqual(windows.controllers.count, 1)
  }

  /// Catches an older native controller whose open names its own pane. The program has none, so it
  /// is told to name its window.
  func testAnOpenThatNamesAPaneIsRefusedWithTheOwnWindowForm() async throws {
    let user = try windows.open()

    let named = windows.target(
      ScriptPaneReference(window: user.scriptWindowID, pane: user.paneIDs[0].rawValue))

    for target in [named, ScriptTarget.ownTab] {
      await expect(.refused, "own-window") {
        try await self.scripting.openPane(
          kind: "terminal", beside: target, axis: nil, directory: nil, access: .disconnected,
          caller: self.caller(), stillAllowed: {}, windowOpened: { _ in })
      }
    }

    XCTAssertEqual(user.paneIDs.count, 1)
  }

  /// Catches a program whose window closed that is given a replacement. Its calls are refused with
  /// the source ended, and no window opens.
  func testAClosedWindowEndsTheSourceAndOpensNoReplacement() async throws {
    _ = try windows.open()

    let (window, _) = try await openFirst()

    try controller(window).window?.close()

    let count = windows.controllers.count

    await expect(.refused, "ended its source") {
      try await self.openLater(window: window)
    }

    XCTAssertEqual(windows.controllers.count, count)
  }

  /// Catches a layout that cannot start from the program's own pane. A program that wants a layout
  /// opens one pane, then lays out from it.
  func testAProgramLaysOutFromItsFirstPane() async throws {
    let user = try windows.open()
    let (window, own) = try await openFirst()

    let reply = try await scripting.requestLayout(
      anchor: windows.target(ScriptPaneReference(window: window, pane: own.rawValue)),
      layout:
        #"{"split":"row","children":[{"pane-id":"\#(windows.paneIdentity(own, in: window))"},{"open":"fake"}]}"#,
      caller: caller(window: window), stillAllowed: {})

    guard case .record(let fields) = reply, case .array(let panes)? = fields["panes"] else {
      return XCTFail("\(reply)")
    }

    XCTAssertEqual(panes.count, 2)
    XCTAssertEqual(user.memberPanes(ofOwner: owner).count, 2)
  }

  // MARK: The badge

  /// Catches a badge that shows an external program's panes as the user's own. The owner reads as
  /// the program, and the details say where it started.
  func testTheBadgeNamesTheExternalOwnerAndWhereItStarted() async throws {
    let user = try windows.open()

    let authority = OriginAuthority()

    user.controllerAuthority = authority
    defer { withExtendedLifetime(authority) {} }

    let (_, pane) = try await openFirst()
    let mark = user.controlMark(for: pane)

    XCTAssertEqual(mark.owner, "Outside, external (PID 9)")
    XCTAssertTrue(mark.summary.contains("Owner: Outside, external (PID 9)"), "\(mark.summary)")
    XCTAssertTrue(mark.summary.contains("Started: Not traced to a uniterm tab"), "\(mark.summary)")
    XCTAssertNil(user.controlMark(for: user.paneIDs[0]).ownerOrigin)
  }

  // MARK: Capture scope

  /// Catches a source kind that reads another's tabs. A tab source acts for its tab, and an external
  /// program has none, so its scope is only what it opened.
  func testACaptureCallerNamesTheTabOnlyForATabSource() throws {
    let user = try windows.open()
    let pane = user.paneIDs[0]
    let root = ProcessIdentity(pid: 4242, started: 1)
    let tabCaller = ScriptCaller(connection: 5, window: user.scriptWindowID, pane: pane, root: root)

    XCTAssertEqual(scripting.captureCaller(for: tabCaller).identity?.grant, "connection 5")
    XCTAssertNil(scripting.captureCaller(for: tabCaller).sourceTab, "no session is recorded")
    XCTAssertNil(scripting.captureCaller(for: caller(window: user.scriptWindowID)).sourceTab)
    XCTAssertEqual(scripting.captureCaller(for: caller()).identity?.grant, "connection 5")
  }

  /// Catches the connection a tab's owner names being read wrongly, which would let a program's
  /// run in a tab an external program opened count as another program's.
  func testAGrantNamesItsConnection() {
    XCTAssertEqual(WindowScripting.connection(of: AppletCaller(grant: "connection 12")), 12)
    XCTAssertNil(WindowScripting.connection(of: AppletCaller(grant: "driver 12")))
    XCTAssertNil(WindowScripting.connection(of: AppletCaller(grant: "connection x")))
  }

  // MARK: Opening budget

  private let opener = ProgramBudgetSource(
    key: "connection:5", name: "outside program", window: nil, pane: nil)

  /// Catches a program's new window that takes a turn for the window and another for its pane, or
  /// none at all. The first pane of an external program opens a window and spends one Opening turn,
  /// which five more spends and a refusal prove.
  func testAProgramsNewWindowSpendsOneOpeningTurn() async throws {
    _ = try await scripting.openPane(
      kind: "terminal", beside: .ownWindow, axis: nil, directory: nil, access: .remoteControlled,
      caller: caller(), budget: opener, stillAllowed: {}, windowOpened: { _ in })

    XCTAssertEqual(windows.controllers.count, 1)

    for _ in 0..<5 { windows.programBudgets.spend(.opening, for: opener.key) }

    XCTAssertFalse(windows.programBudgets.canSpend(.opening, for: opener.key))
    XCTAssertTrue(windows.programBudgets.canSpend(.questions, for: opener.key))
  }

  /// Catches a window that opens for a program with no Opening turn. The call is refused as
  /// `rate-limited`, no window opens, and no applet is left behind.
  func testANewWindowPastTheOpeningBudgetOpensNothing() async throws {
    for _ in 0..<6 { windows.programBudgets.spend(.opening, for: opener.key) }

    await expect(.rateLimited, ProgramBudgetKind.opening.refusalText) {
      try await self.scripting.openPane(
        kind: "terminal", beside: .ownWindow, axis: nil, directory: nil,
        access: .remoteControlled, caller: self.caller(), budget: self.opener,
        stillAllowed: {}, windowOpened: { _ in })
    }

    XCTAssertEqual(windows.controllers.count, 0)
  }
}

@MainActor
private final class OriginAuthority: ControllerAuthority {
  func controllers(actingFrom window: UInt64, pane: NodeID) -> Set<UInt64> { [] }
  func controllers(actingIn window: UInt64) -> Set<UInt64> { [] }
  func revokeControllers(_ ids: Set<UInt64>) {}
  func controllerName(_ id: UInt64) -> String? { "Outside, external (PID 9)" }
  func controllerOriginLine(_ id: UInt64) -> String? { "Not traced to a uniterm tab" }

  func coversLaunch(
    connection: UInt64, executable: String, directory: String, environmentKeys: [String]
  ) async -> LaunchCover? { nil }
}
