import AppKit
import AppletKit
import DirectoryTestSupport
import FileRouting
import XCTest

@testable import WindowKit

/// What a picker fixture saw, and what it answers.
@MainActor
private final class PanelScript {
  var requests: [OpenPanelRequest] = []
  var windows: [NSWindow?] = []
  var answer: [URL] = []
  var onPick: (@MainActor () -> Void)?

  var picker: OpenPicker {
    { [self] request, window in
      requests.append(request)
      windows.append(window)
      onPick?()
      return answer
    }
  }
}

/// File > Open and Open With, driven through a fixture panel and a fixture chooser. The real panel
/// and chooser are AppKit's, so these tests prove what the commands ask of them and what they do
/// with the answer. The UI test shows the real panel.
@MainActor
final class FileOpenCommandsTests: XCTestCase {
  private func makeFixture(extraClaims: Bool = false) throws -> RoutingFixture {
    let fixture = try RoutingFixture(terminalAlsoOpensText: extraClaims)
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func makeCommands(
    _ fixture: RoutingFixture, script: PanelScript,
    present: @escaping OpenWithPresenter = { _, _ in .cancelled },
    sleeper: @escaping FileOpenCommands.SheetSleeper = {},
    directories: DirectoryResolver? = nil,
    panelWait: @escaping PanelWait = DirectoryResolver.twoSeconds
  ) -> FileOpenCommands {
    FileOpenCommands(
      opener: fixture.opener,
      directories: directories
        ?? DirectoryResolver(home: FileManager.default.homeDirectoryForCurrentUser.path),
      picker: script.picker, present: present, sleeper: sleeper, panelWait: panelWait)
  }

  // MARK: Panel

  /// Catches a panel that starts in AppKit's remembered folder, or in the first pane's folder
  /// instead of the focused pane's. The focus is on the second pane, and it reports another folder.
  func testThePanelStartsInTheFocusedPanesDirectoryAndHangsFromItsWindow() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow(directory: "/")
    let second = try XCTUnwrap(anchor.controller.openPane(.terminalShell, axis: .row))
    let secondApplet = try XCTUnwrap(fixture.log.made.last)
    secondApplet.currentDirectory = fixture.directory.path

    let script = PanelScript()
    let focused = RouteAnchor(controller: anchor.controller, pane: second)

    await makeCommands(fixture, script: script).open(from: focused)

    XCTAssertEqual(
      script.requests,
      [OpenPanelRequest(directory: fixture.directory, allowsMultipleSelection: true)])
    XCTAssertTrue(script.windows.first.flatMap { $0 } === anchor.controller.window)
  }

  /// Catches a panel with no starting folder when nothing reports one. Each case has its own way
  /// to report none: no window, an applet with no directory, and a directory that is gone.
  func testThePanelStartsInTheHomeFolderWhenNothingReportsADirectory() async throws {
    let fixture = try makeFixture()
    let home = FileManager.default.homeDirectoryForCurrentUser
    let script = PanelScript()
    let commands = makeCommands(fixture, script: script)

    await commands.open(from: nil)

    let silent = try fixture.anchoredWindow()
    try XCTUnwrap(fixture.log.made.last).currentDirectory = nil
    await commands.open(from: silent)

    try XCTUnwrap(fixture.log.made.last).currentDirectory = fixture.directory.path + "/gone"
    await commands.open(from: silent)

    XCTAssertEqual(script.requests.map(\.directory), [home, home, home])
    XCTAssertNil(script.windows[0])
  }

  /// Catches a panel that only takes one file, or one that cannot be told to take a single one.
  func testOpenAsksForSeveralFilesAndOpenWithForOne() async throws {
    let fixture = try makeFixture()
    let script = PanelScript()
    let commands = makeCommands(fixture, script: script)

    await commands.open(from: nil)
    await commands.openWith(from: nil)

    XCTAssertEqual(script.requests.map(\.allowsMultipleSelection), [true, false])
  }

  // MARK: Routing

  /// Catches a chosen file that opens in another window, or before the panel is gone. A single file
  /// anchors to the focused pane of the window whose menu ran the command, and starts in its own
  /// folder.
  func testAChosenFileOpensBesideTheFocusedPaneAfterThePanelIsGone() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let file = try fixture.textFile("a.txt")

    let script = PanelScript()
    script.answer = [file]
    script.onPick = { XCTAssertTrue(fixture.box.entries.isEmpty, "routed before the panel closed") }

    await makeCommands(fixture, script: script).open(from: anchor)

    XCTAssertEqual(fixture.windows.controllers.count, 1)
    XCTAssertEqual(anchor.controller.paneIDs.count, 2)
    XCTAssertEqual(fixture.box.entries.map(\.file), [file])
    XCTAssertEqual(fixture.box.entries.map(\.start), [fixture.directory.path])
  }

  /// Catches a pane routed while the panel's sheet is still attached, which the router would answer
  /// with a new window. The picker returns with a real sheet on the window. The injected sleeper ends
  /// it on its first call. The pane must still land beside the anchor.
  func testAPaneIsNotPlacedUntilTheSheetHasLeftTheWindow() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let window = try XCTUnwrap(anchor.controller.window)
    let file = try fixture.textFile("a.txt")

    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 50), styleMask: [.titled],
      backing: .buffered, defer: true)

    let script = PanelScript()
    script.answer = [file]
    script.onPick = {
      window.beginSheet(sheet)
      XCTAssertNotNil(window.attachedSheet)
    }

    var sleeps = 0

    await makeCommands(
      fixture, script: script,
      sleeper: {
        sleeps += 1
        window.endSheet(sheet)
      }
    ).open(from: anchor)

    XCTAssertEqual(sleeps, 1)
    XCTAssertNil(window.attachedSheet)
    XCTAssertEqual(fixture.windows.controllers.count, 1)
    XCTAssertEqual(anchor.controller.paneIDs.count, 2)
  }

  /// Catches a wait with no bound, which would hang File > Open behind a sheet that never leaves.
  /// The sleeper never ends the sheet. After the poll limit the router answers as it does for a
  /// window with a sheet, so the pane opens in a new window and the anchor keeps its one pane.
  func testASheetThatNeverLeavesEndsTheWaitAndFallsThroughToANewWindow() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let window = try XCTUnwrap(anchor.controller.window)
    let file = try fixture.textFile("a.txt")

    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 50), styleMask: [.titled],
      backing: .buffered, defer: true)

    let script = PanelScript()
    script.answer = [file]
    script.onPick = { window.beginSheet(sheet) }

    var sleeps = 0

    await makeCommands(fixture, script: script, sleeper: { sleeps += 1 }).open(from: anchor)

    XCTAssertEqual(sleeps, FileOpenCommands.sheetPolls)
    XCTAssertNotNil(window.attachedSheet)
    XCTAssertEqual(anchor.controller.paneIDs.count, 1)
    XCTAssertEqual(fixture.windows.controllers.count, 2)

    window.endSheet(sheet)
  }

  /// Catches a chosen folder that does not open a terminal there, and a command with no window that
  /// opens nothing.
  func testAFolderChosenWithNoWindowOpensATerminalInANewWindow() async throws {
    let fixture = try makeFixture()
    let script = PanelScript()
    script.answer = [fixture.directory]

    await makeCommands(fixture, script: script).open(from: nil)

    XCTAssertEqual(fixture.windows.controllers.count, 1)
    XCTAssertEqual(fixture.box.entries.map(\.start), [fixture.directory.path])
  }

  /// Catches several chosen files sent to a new window, the old batch rule, or a chosen file that
  /// skips the walk. With no pane of the viewer in the window, and an applet that holds no tabs,
  /// each file opens a new pane in the anchor's window. With a viewer pane beside the anchor, the
  /// next chosen file adds a tab to it and opens no pane. `NearestOpenTests` proves the batch rule.
  func testChosenFilesWalkToTheNearestPaneAndStayInTheAnchorsWindow() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let first = try fixture.textFile("a.txt")
    let second = try fixture.textFile("b.txt")

    let script = PanelScript()
    script.answer = [first, second]

    await makeCommands(fixture, script: script).open(from: anchor)

    XCTAssertEqual(fixture.windows.controllers.count, 1)
    XCTAssertEqual(anchor.controller.paneIDs.count, 3)
    XCTAssertEqual(fixture.box.entries.map(\.file), [first, second])

    let viewer = AddingFakeApplet()
    viewer.typeID = "viewer"
    let pane = try XCTUnwrap(anchor.controller.placeRouted(viewer, beside: anchor.pane))
    anchor.controller.paneArea.focus(anchor.pane)

    let third = try fixture.textFile("c.txt")
    script.answer = [third]

    await makeCommands(fixture, script: script).open(from: anchor)

    XCTAssertEqual(viewer.added, [third])
    XCTAssertEqual(anchor.controller.paneIDs.count, 4)
    XCTAssertEqual(anchor.controller.focusedPane, pane)
    XCTAssertEqual(fixture.box.entries.count, 2)
  }

  /// Catches a cancelled panel that still opens something.
  func testCancellingThePanelOpensNothing() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()

    await makeCommands(fixture, script: PanelScript()).open(from: anchor)

    XCTAssertEqual(anchor.controller.paneIDs.count, 1)
    XCTAssertTrue(fixture.box.entries.isEmpty)
  }

  // MARK: Open With

  /// Catches an Open With that ignores the pick. A file the rank sends to the viewer opens in the
  /// terminal when the user picks the terminal, and the chooser lists both.
  func testOpenWithOpensTheFileInTheAppletTheUserPicks() async throws {
    let fixture = try makeFixture(extraClaims: true)
    let anchor = try fixture.anchoredWindow()
    let file = try fixture.textFile("a.txt")

    let script = PanelScript()
    script.answer = [file]

    var listed: [String] = []

    await makeCommands(
      fixture, script: script,
      present: { model, _ in
        listed = model.candidates.map(\.typeID)
        return .open(appletTypeID: "terminal", save: .notRequested)
      }
    ).openWith(from: anchor)

    XCTAssertEqual(listed.sorted(), ["terminal", "viewer"])
    XCTAssertEqual(anchor.controller.paneIDs.count, 2)
    XCTAssertEqual(fixture.box.entries.count, 1)
    XCTAssertEqual(try XCTUnwrap(fixture.box.made.last).title, "terminal")
  }

  /// Catches an Open With that drops the chooser's save and clear. The checkbox saves the pick for
  /// the type, and the next plain open follows it. Clearing sends the next open back to the rank.
  func testOpenWithSavesAndClearsTheChoice() async throws {
    let fixture = try makeFixture(extraClaims: true)
    let file = try fixture.textFile("a.txt")

    let script = PanelScript()
    script.answer = [file]

    let saving = makeCommands(
      fixture, script: script,
      present: { model, _ in
        model.selection = "terminal"
        model.alwaysUse = true
        return model.confirm()
      })

    await saving.openWith(from: nil)

    XCTAssertEqual(
      SavedChoiceStore(defaults: fixture.defaults).choices().values.sorted(), ["terminal"])

    await makeCommands(fixture, script: script).open(from: nil)
    XCTAssertEqual(try XCTUnwrap(fixture.box.made.last).title, "terminal")

    let clearing = makeCommands(
      fixture, script: script,
      present: { model, _ in
        model.clearSavedChoice()
        return .clearedSavedChoice
      })

    await clearing.openWith(from: nil)

    XCTAssertTrue(SavedChoiceStore(defaults: fixture.defaults).choices().isEmpty)
    XCTAssertEqual(try XCTUnwrap(fixture.box.made.last).title, "viewer")
  }

  /// Catches a cancelled chooser that opens the file anyway.
  func testCancellingTheChooserOpensNothing() async throws {
    let fixture = try makeFixture()
    let script = PanelScript()
    script.answer = [try fixture.textFile("a.txt")]

    await makeCommands(fixture, script: script).openWith(from: nil)

    XCTAssertTrue(fixture.box.entries.isEmpty)
    XCTAssertTrue(fixture.windows.controllers.isEmpty)
  }

  /// Catches a file no applet declares that fails silently. The message names the file.
  func testOpenWithOnAnUnsupportedFileSaysSo() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let file = fixture.directory.appendingPathComponent("blob.uniterm-unknown")
    try Data("x".utf8).write(to: file)

    let script = PanelScript()
    script.answer = [file]

    var asked = false

    await makeCommands(
      fixture, script: script,
      present: { _, _ in
        asked = true
        return .cancelled
      }
    )
    .openWith(from: anchor)

    XCTAssertFalse(asked)
    XCTAssertTrue(
      try XCTUnwrap(anchor.controller.statusCenter.history.last?.text).contains(
        "blob.uniterm-unknown"))
  }

  // MARK: Start folder

  /// Catches a start folder checked on the main thread, or waited on without bound. The check parks,
  /// the wait ends, and the panel opens in home while the window's status bar names the folder,
  /// cleaned. The late answer opens no second panel.
  func testAFolderThatDoesNotAnswerOpensThePanelInHomeAndSaysSo() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    try XCTUnwrap(fixture.log.made.last).currentDirectory = "/synthetic/dead\u{1B}[31m"

    let gate = DirectoryGate()
    let script = PanelScript()

    await makeCommands(
      fixture, script: script, directories: gate.resolver(home: "/synthetic/home"), panelWait: {}
    ).open(from: anchor)

    XCTAssertEqual(script.requests.map(\.directory.path), ["/synthetic/home"])

    let message = try XCTUnwrap(anchor.controller.statusCenter.history.last?.text)
    XCTAssertTrue(message.contains("/synthetic/dead"), message)
    XCTAssertFalse(message.contains("\u{1B}"))

    gate.openAll()

    XCTAssertEqual(script.requests.count, 1, "the late answer opened another panel")
    XCTAssertFalse(gate.checkedOnMainThread)
  }

  /// Catches a window that closed during the check and still gets a panel.
  func testAWindowThatClosedDuringTheCheckGetsNoPanel() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    try XCTUnwrap(fixture.log.made.last).currentDirectory = "/synthetic/slow"

    let gate = DirectoryGate()
    let script = PanelScript()
    let commands = makeCommands(fixture, script: script, directories: gate.resolver())

    let call = Task { @MainActor in await commands.open(from: anchor) }

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    anchor.controller.window?.close()
    gate.openAll()
    await call.value

    XCTAssertTrue(script.requests.isEmpty, "a panel opened for a window that closed")
  }

  /// Catches a second Cmd-O during the wait that starts a second panel. One wait runs per window.
  func testASecondOpenDuringTheWaitStartsNoSecondPanel() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    try XCTUnwrap(fixture.log.made.last).currentDirectory = "/synthetic/slow"

    let gate = DirectoryGate()
    let script = PanelScript()
    let commands = makeCommands(fixture, script: script, directories: gate.resolver())

    let first = Task { @MainActor in await commands.open(from: anchor) }

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    await commands.open(from: anchor)

    XCTAssertTrue(script.requests.isEmpty, "the second request opened a panel")
    XCTAssertEqual(gate.checkedPaths, ["/synthetic/slow"])

    gate.openAll()
    await first.value

    XCTAssertEqual(script.requests.count, 1)
  }
}
