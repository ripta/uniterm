import AppKit
import AppletKit
import ControllerPackage
import PaneModel
import ScriptHost
import ScriptWire
import XCTest

@testable import WindowKit

/// A host that lists commands for a connection and records the invocations it is told of, so the
/// palette's rows and its choices are proven without a socket. Ending a connection removes its
/// commands, as the real host does.
@MainActor
private final class CommandAuthority: ControllerAuthority {
  var commands: [UInt64: [DeclaredCommand]] = [:]
  var acting: Set<UInt64> = []

  /// The connections whose process reads as stopped.
  var stopped: Set<UInt64> = []
  private(set) var recorded: [(connection: UInt64, command: String, pane: String, window: String)] =
    []
  private(set) var inputs: [CommandInput] = []

  func controllers(actingFrom window: UInt64, pane: NodeID) -> Set<UInt64> { [] }

  func controllers(actingIn window: UInt64) -> Set<UInt64> { acting }

  func revokeControllers(_ ids: Set<UInt64>) {
    for id in ids { commands[id] = nil }
  }

  func controllerName(_ id: UInt64) -> String? { "Presenter, declared file (PID \(id))" }

  func controllerProcessState(_ id: UInt64) -> ControllerProcessState {
    .other(stopped: stopped.contains(id))
  }

  func controllerCommands(of connection: UInt64) -> [DeclaredCommand] { commands[connection] ?? [] }

  func recordCommandEvent(
    connection: UInt64, command: String, pane: String, window: String, input: CommandInput
  ) -> Bool {
    guard commands[connection]?.contains(where: { $0.name == command }) == true else {
      return false
    }

    recorded.append((connection, command, pane, window))
    inputs.append(input)

    return true
  }

  func coversLaunch(
    connection: UInt64, executable: String, directory: String, environmentKeys: [String]
  ) async -> LaunchCover? { nil }
}

/// The controller's commands in the palette, against real windows with fake applets and a fake
/// host. These prove when the rows list, what they say, what choosing one does, and what happens
/// when the controller ends under an open palette. Real keyboard focus in a live app needs the UI
/// tests.
@MainActor
final class ControllerCommandPaletteTests: XCTestCase {
  private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
  }

  @MainActor
  private struct Rig {
    let fixture: ScriptingFixture
    let authority: CommandAuthority
    let window: MainWindowController
    let reference: ScriptPaneReference
    let home: NodeID
    let member: NodeID
    let content: FocusableView
    let find: NSSearchField

    var palette: CommandPaletteView { window.contentController.commandPalette }

    var rows: [PaletteEntry] { palette.entries.filter { $0.kind == .controller } }
  }

  private func makeRig(commands: [DeclaredCommand]? = nil) async throws -> Rig {
    let fixture = ScriptingFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let authority = CommandAuthority()

    fixture.windows.controllerAuthority = authority

    let (window, reference) = try fixture.openWindow()
    let home = window.focusedPane
    let member = try await fixture.openOwned(beside: reference)
    let applet = try XCTUnwrap(window.paneArea.applet(for: member) as? FakeApplet)
    let content = FocusableView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
    let find = NSSearchField(frame: NSRect(x: 0, y: 60, width: 100, height: 22))

    applet.view.addSubview(content)
    applet.view.addSubview(find)

    let right = try ControllerKey(spelling: "right")

    authority.commands[1] =
      commands ?? [
        DeclaredCommand(name: "next-slide", title: "Next Slide", keys: [right]),
        DeclaredCommand(name: "previous-slide", title: "Previous Slide"),
      ]
    authority.acting = [1]

    return Rig(
      fixture: fixture, authority: authority, window: window, reference: reference, home: home,
      member: member, content: content, find: find)
  }

  private func openPalette(_ rig: Rig, on pane: NodeID, focus: NSView? = nil) {
    rig.window.paneArea.focus(pane)

    if let focus { XCTAssertEqual(rig.window.window?.makeFirstResponder(focus), true) }

    rig.window.showCommandPalette()
  }

  private func type(_ rig: Rig, _ text: String) {
    rig.palette.field.stringValue = text
    rig.palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
  }

  // MARK: Listing

  /// Catches rows that list from the wrong place. Opened from a member's content, the controller's
  /// commands list, each with the "Controller" kind word and the controller's name as pane chrome
  /// words it. Opened from a pane that is no member, from a find field, or from a disconnected
  /// member, they do not.
  func testRowsListOnlyWhenThePaletteOpenedFromAMembersContent() async throws {
    let rig = try await makeRig()

    openPalette(rig, on: rig.member, focus: rig.content)

    XCTAssertEqual(rig.rows.map(\.title), ["Next Slide", "Previous Slide"])
    XCTAssertEqual(Set(rig.rows.map(\.label)), ["Controller"])
    XCTAssertEqual(rig.rows.first?.detail, "Presenter, declared file (PID 1)")
    XCTAssertTrue(rig.rows.allSatisfy { $0.isSelectable })

    rig.window.hideCommandPalette(restoringFocus: false)
    openPalette(rig, on: rig.member, focus: rig.find)

    XCTAssertEqual(rig.rows, [], "a find field's focus listed the controller's commands")

    rig.window.hideCommandPalette(restoringFocus: false)
    openPalette(rig, on: rig.home)

    XCTAssertEqual(rig.rows, [], "a pane that is no member listed them")

    rig.window.hideCommandPalette(restoringFocus: false)
    rig.window.disconnect(rig.member)
    openPalette(rig, on: rig.member, focus: rig.content)

    XCTAssertEqual(rig.rows, [], "a disconnected member listed them")
  }

  /// Catches a title a program can use to pass for something else. A title is neutralized and
  /// bounded as a tab's details are. Direction overrides and line breaks go, a long title is cut,
  /// and a title with nothing left shows its name.
  func testTitlesAreNeutralizedAndBounded() async throws {
    let rig = try await makeRig(commands: [
      DeclaredCommand(name: "spoof", title: "Quit\u{202E}\u{2029}now  please"),
      DeclaredCommand(name: "long", title: String(repeating: "x", count: 500)),
      DeclaredCommand(name: "blank", title: "\u{202E}\u{200B}"),
    ])

    openPalette(rig, on: rig.member, focus: rig.content)

    let titles = rig.rows.map(\.title)

    XCTAssertEqual(titles[0], "Quit now please")
    XCTAssertLessThanOrEqual(titles[1].unicodeScalars.count, PaletteText.maximumLength)
    XCTAssertEqual(titles[2], "blank")
  }

  /// Catches the controller's name outranking a title match, or failing to find its rows. The name
  /// sits in the detail, so it finds the rows and never beats a row whose title matches.
  func testSearchMatchesTheControllersNameAtTheDetailTierOnly() async throws {
    let rig = try await makeRig()

    openPalette(rig, on: rig.member, focus: rig.content)
    type(rig, "presenter")

    XCTAssertEqual(rig.rows.count, 2, "the name found nothing")

    type(rig, "next sl")

    XCTAssertEqual(rig.rows.map(\.title), ["Next Slide"])

    let byName = PaletteCandidate(
      entry: PaletteEntry(
        id: .controllerCommand(owner: GroupOwner(connection: 1), name: "a"), kind: .controller,
        title: "Go", detail: "Presenter", isEnabled: true), recencyRank: nil, order: 0)
    let byTitle = PaletteCandidate(
      entry: PaletteEntry(
        id: .notice, kind: .command, title: "Presenter mode", detail: nil, isEnabled: true),
      recencyRank: nil, order: 1)

    XCTAssertEqual(
      PaletteRanking.rank([byName, byTitle], query: "presenter").map(\.title),
      ["Presenter mode", "Go"])
  }

  // MARK: Choosing

  /// Catches a choice that records nothing, records for the wrong pane, or leaves the palette up.
  /// The event names the command, the member pane the palette opened from, the window that pane
  /// sits in, and the palette as the input.
  func testChoosingARowRecordsTheCommandForTheMemberPaneFromThePalette() async throws {
    let rig = try await makeRig()

    openPalette(rig, on: rig.member, focus: rig.content)

    let row = try XCTUnwrap(rig.rows.first { $0.title == "Previous Slide" })

    rig.palette.onChoose?(row)

    XCTAssertEqual(rig.authority.recorded.map(\.command), ["previous-slide"])
    XCTAssertEqual(rig.authority.recorded.first?.connection, 1)
    XCTAssertEqual(
      rig.authority.recorded.first?.pane,
      rig.window.placeIdentities.pane(rig.member, in: rig.window.scriptWindowID))
    XCTAssertEqual(
      rig.authority.recorded.first?.window,
      rig.fixture.windowIdentity(rig.window.scriptWindowID))
    XCTAssertEqual(rig.authority.inputs, [.palette])
    XCTAssertFalse(rig.window.isPaletteVisible)
  }

  /// Catches a palette choice in a second window that records the first window's identity, or
  /// none. A pane's node ID is unique only within its window, so the event names the window the
  /// palette opened in. The fake host keeps what it is told, so a call that drops the window shows
  /// up as a missing field.
  func testChoosingARowInASecondWindowRecordsThatWindowsIdentity() async throws {
    let rig = try await makeRig()
    let primary = NSRect(x: 0, y: 0, width: 1200, height: 800)

    rig.fixture.windows.presenterDisplays = {
      PresenterDisplays(
        frames: [primary.offsetBy(dx: 1200, dy: 0), primary], mirrored: false,
        separateSpaces: false)
    }

    _ = try await rig.fixture.scripting.openWindow(
      layout: #"{"open":"terminal","control":"remote-controlled"}"#, caller: rig.fixture.caller,
      powers: { [] }, stillAllowed: {})

    let second = try XCTUnwrap(rig.fixture.windows.controllers.last)
    let pane = try XCTUnwrap(second.paneIDs.first)
    let applet = try XCTUnwrap(second.paneArea.applet(for: pane) as? FakeApplet)
    let content = FocusableView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))

    XCTAssertFalse(second === rig.window)

    applet.view.addSubview(content)
    second.window?.orderFrontRegardless()
    addTeardownBlock { @MainActor in second.window?.close() }

    second.paneArea.focus(pane)
    XCTAssertEqual(second.window?.makeFirstResponder(content), true)

    second.showCommandPalette()

    let rows = second.contentController.commandPalette.entries.filter { $0.kind == .controller }
    let row = try XCTUnwrap(rows.first { $0.title == "Previous Slide" })

    second.contentController.commandPalette.onChoose?(row)

    XCTAssertEqual(rig.authority.recorded.map(\.command), ["previous-slide"])
    XCTAssertEqual(
      rig.authority.recorded.first?.pane,
      second.placeIdentities.pane(pane, in: second.scriptWindowID))
    XCTAssertEqual(
      rig.authority.recorded.first?.window, rig.fixture.windowIdentity(second.scriptWindowID))
    XCTAssertNotEqual(
      rig.fixture.windowIdentity(second.scriptWindowID),
      rig.fixture.windowIdentity(rig.window.scriptWindowID))
  }

  /// Catches a stale row that records, and a revoked controller whose rows linger. Revoking while
  /// the palette is open removes the rows on the same turn. Choosing a row captured before the
  /// revoke records nothing and says the controller ended.
  func testRevokingWhileThePaletteIsOpenRemovesTheRowsAndAStaleChoiceRecordsNothing() async throws {
    let rig = try await makeRig()

    openPalette(rig, on: rig.member, focus: rig.content)

    let stale = try XCTUnwrap(rig.rows.first)

    rig.authority.revokeControllers([1])
    rig.window.refreshControlMarks()

    XCTAssertEqual(rig.rows, [])
    XCTAssertTrue(rig.window.isPaletteVisible)

    rig.palette.onChoose?(stale)

    XCTAssertEqual(rig.authority.recorded.count, 0)
    XCTAssertTrue(
      rig.window.statusCenter.history.last?.text.contains("controller that has ended") == true)
  }

  /// Catches a stopped controller whose rows stay in the palette, or a stale row that sends. While
  /// the process is stopped its rows leave an open palette on the same turn, a choice captured
  /// before the stop records nothing, and a palette opened meanwhile lists none. When the process
  /// runs again, the rows list again.
  func testAStoppedControllersRowsLeaveThePaletteAndReturnWhenItRuns() async throws {
    let rig = try await makeRig()

    openPalette(rig, on: rig.member, focus: rig.content)

    let stale = try XCTUnwrap(rig.rows.first)

    rig.authority.stopped = [1]
    rig.window.refreshControlMarks()

    XCTAssertEqual(rig.rows, [], "a stopped controller's rows stayed")

    rig.palette.onChoose?(stale)

    XCTAssertEqual(rig.authority.recorded.count, 0, "a stopped controller was handed a command")

    rig.window.hideCommandPalette(restoringFocus: false)
    openPalette(rig, on: rig.member, focus: rig.content)

    XCTAssertEqual(rig.rows, [])

    rig.authority.stopped = []
    rig.window.hideCommandPalette(restoringFocus: false)
    openPalette(rig, on: rig.member, focus: rig.content)

    XCTAssertEqual(rig.rows.map(\.title), ["Next Slide", "Previous Slide"])
  }

  /// Catches a row that stays when only some of the controller's commands go, and a row that
  /// reappears when the palette is refreshed in place. Rows leave and never join under the pointer.
  func testRowsLeaveInPlaceAndNeverJoin() async throws {
    let rig = try await makeRig()

    openPalette(rig, on: rig.member, focus: rig.content)
    rig.authority.commands[1] = [rig.authority.commands[1]![1]]
    rig.window.updateCommandPaletteInPlace()

    XCTAssertEqual(rig.rows.map(\.title), ["Previous Slide"])

    rig.authority.commands[1] = [
      DeclaredCommand(name: "next-slide", title: "Next Slide"),
      DeclaredCommand(name: "previous-slide", title: "Previous Slide"),
    ]
    rig.window.updateCommandPaletteInPlace()

    XCTAssertEqual(rig.rows.map(\.title), ["Previous Slide"])
  }

  // MARK: The registry

  /// Catches controller commands leaking into the fixed registry, the menu, or a key. With a
  /// controller's commands listed, shown in the palette, chosen, and then gone, uniterm's commands
  /// keep their IDs, titles, and menu key equivalents, and none of the controller's titles reaches
  /// the registry.
  func testAddingAndRemovingControllerCommandsLeavesTheRegistryAndItsKeysAsTheyWere() async throws {
    let rig = try await makeRig()

    func snapshot() -> [String] {
      rig.window.commands.commands.map { command in
        let key = rig.window.commands.menu?.keyEquivalent(of: command.id)

        return
          "\(command.id.rawValue)|\(command.title)|\(key.map { "\($0.key)\($0.modifiers.rawValue)" } ?? "-")"
      }
    }

    let before = snapshot()

    XCTAssertFalse(before.isEmpty)

    openPalette(rig, on: rig.member, focus: rig.content)

    XCTAssertEqual(rig.rows.count, 2)
    XCTAssertEqual(snapshot(), before, "listing the commands changed the registry")

    rig.palette.onChoose?(try XCTUnwrap(rig.rows.first))
    rig.authority.revokeControllers([1])
    rig.window.refreshControlMarks()

    XCTAssertEqual(snapshot(), before, "removing the commands changed the registry")
    XCTAssertFalse(before.contains { $0.contains("Next Slide") || $0.contains("next-slide") })
  }

  // MARK: Restoring

  /// Catches a restored layout that lists a controller's commands. A restored group has no owner,
  /// so even a live host that lists commands for a connection that acts in the window adds no row.
  func testARestoredLayoutHasNoControllerCommands() async throws {
    let rig = try await makeRig()
    let saved = try XCTUnwrap(rig.window.savedWindow())
    let restored = rig.fixture.windows.open(restoring: RestoredWindow(saved: saved))

    restored.window?.contentView?.layoutSubtreeIfNeeded()
    restored.controllerAuthority = rig.authority

    let member = try XCTUnwrap(restored.paneIDs.last)
    let applet = try XCTUnwrap(restored.paneArea.applet(for: member) as? FakeApplet)
    let content = FocusableView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))

    applet.view.addSubview(content)
    restored.paneArea.focus(member)
    XCTAssertEqual(restored.window?.makeFirstResponder(content), true)
    restored.showCommandPalette()

    let rows = restored.contentController.commandPalette.entries.filter { $0.kind == .controller }

    XCTAssertEqual(rows, [])
    XCTAssertNil(restored.owner(of: member))
  }

  // MARK: Where the rows may not reach

  /// Catches the focus rule drifting. A responder in the content counts. A text field, the editor
  /// behind one, a view outside the content, and no responder do not.
  func testOnlyAResponderInTheContentThatIsNoFieldCounts() {
    let content = NSView()
    let inside = NSView()
    let field = NSTextField()
    let editor = NSTextView()

    editor.isFieldEditor = true
    content.addSubview(inside)
    content.addSubview(field)
    content.addSubview(editor)

    XCTAssertTrue(PaletteFocus.isContent(inside, of: content))
    XCTAssertTrue(PaletteFocus.isContent(content, of: content))
    XCTAssertFalse(PaletteFocus.isContent(field, of: content))
    XCTAssertFalse(PaletteFocus.isContent(editor, of: content))
    XCTAssertFalse(PaletteFocus.isContent(NSView(), of: content))
    XCTAssertFalse(PaletteFocus.isContent(nil, of: content))
  }
}
