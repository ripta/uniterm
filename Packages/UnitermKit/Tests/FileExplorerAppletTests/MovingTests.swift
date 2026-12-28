import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import LookupPool
import LookupTestSupport
import LookupWire
import SourceAccess
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// Moving between folders and opening files: what Back returns to, what a key opens, and what the
/// pane says about a folder it cannot list. The folders are fakes but for the linked one. These
/// cannot show how the pane looks, or that the menu runs a command. `FileExplorerUITests` does.
@MainActor
final class MovingTests: XCTestCase {
  private var panes: [ExplorerPane] = []

  override func tearDown() async throws {
    for pane in panes {
      pane.applet.close()
      pane.window.close()
    }
    panes = []
  }

  private func pane(
    _ folder: String = "/s", lister: FolderLister,
    width: CGFloat = 500
  ) -> ExplorerPane {
    let pane = ExplorerPane(folder, lister: lister, width: width)
    panes.append(pane)

    return pane
  }

  private func tree() -> FakeFolders {
    FakeFolders([
      "/": [.folder("s"), .folder("synthetic")],
      "/s": [.folder("alpha"), .folder("beta"), .file("notes.txt")],
      "/s/alpha": [.file("one.csv"), .file("two.csv")],
      "/s/beta": [],
      "/synthetic/home": [.file("in-home")],
    ])
  }

  private func savedFolder(_ pane: ExplorerPane) throws -> String {
    let restore = try FileExplorerDescription.restore(pane.applet.describe())

    return restore.folders[restore.selected]
  }

  /// Catches a folder that does not open, a Back that loses the picked row, a directory or saved
  /// layout left at the folder before, and a change the host never hears of.
  func testOpeningAFolderAndBackRestoresThePickedRow() async throws {
    let folders = tree()
    let pane = pane(lister: folders.lister)
    await pane.open()

    XCTAssertFalse(pane.tab.canGoBack)

    pane.pick("beta")
    pane.pick("alpha")
    try await pane.pressReturn()

    XCTAssertEqual(pane.names, ["one.csv", "two.csv"])
    XCTAssertEqual(pane.picked, [])
    XCTAssertEqual(pane.applet.currentDirectory, "/s/alpha")
    XCTAssertEqual(pane.applet.title, "alpha")
    XCTAssertEqual(try savedFolder(pane), "/s/alpha")
    XCTAssertEqual(pane.host.tabChangeValues.count, 1)
    XCTAssertTrue(pane.window.firstResponder === pane.table)
    XCTAssertEqual(pane.table.accessibilityLabel(), "Contents of alpha")

    pane.tab.goBack()
    await pane.applet.settle()

    XCTAssertEqual(pane.applet.currentDirectory, "/s")
    XCTAssertEqual(pane.names, ["alpha", "beta", "notes.txt"])
    XCTAssertEqual(pane.picked, ["alpha"])
    XCTAssertFalse(pane.tab.canGoBack)
    XCTAssertEqual(try savedFolder(pane), "/s")
  }

  /// Catches the empty table drawn during a move erasing the pick, a pick lost when its row comes
  /// in a later batch, one kept for a name the folder no longer holds, and a late answer for a
  /// folder already left changing the pane.
  func testBackPicksItsRowOnceItArrivesAndDropsWhatIsGone() async throws {
    let parked = ParkedRead()
    defer { parked.release() }

    let visits = Mutex(0)
    let lister = FolderLister(read: { path, _, report in
      report(.opened(realPath: path))

      if path == "/s" {
        let visit = visits.withLock { count in
          count += 1
          return count
        }

        report(.entries([.folder("a")]))
        if visit > 1 { parked.park() }
        report(.entries(visit > 2 ? [] : [.folder("z")]))
      } else {
        report(.entries([.file("inside")]))
      }

      return 0
    })
    let pane = pane(lister: lister)
    await pane.open()

    pane.pick("z")
    try await pane.pressReturn()
    XCTAssertEqual(pane.applet.currentDirectory, "/s/z")

    pane.tab.goBack()
    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)
    XCTAssertEqual(pane.picked, [])

    parked.releaseOne()
    await pane.applet.settle()
    XCTAssertEqual(pane.picked, ["z"])

    // The third listing of the folder no longer holds the row.
    pane.tab.enter(.folder("a"))
    await pane.applet.settle()
    pane.tab.goBack()
    let parkedAgain = await parked.waitUntilParked()
    XCTAssertTrue(parkedAgain)
    parked.releaseOne()
    await pane.applet.settle()

    XCTAssertEqual(pane.names, ["a"])
    XCTAssertEqual(pane.tab.picked, [])
  }

  /// Catches an answer for a folder already left drawn over the folder shown now.
  func testALateListingOfAFolderAlreadyLeftChangesNothing() async {
    let parked = ParkedRead()
    defer { parked.release() }

    let lister = FolderLister(read: { path, _, report in
      if path == "/s/slow" { parked.park() }

      report(.opened(realPath: path))
      report(.entries([.file(path == "/s/slow" ? "late" : "here")]))
      return 0
    })
    let pane = pane(lister: lister)
    await pane.open()

    pane.tab.enter(.folder("slow"))
    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)

    // The directory follows at once, with no read scope on a folder not yet listed.
    XCTAssertEqual(pane.applet.currentDirectory, "/s/slow")
    XCTAssertEqual(pane.applet.userFileSource, UnreadableTabSource.path)
    XCTAssertFalse(pane.view.waitingView.isHidden)
    XCTAssertTrue(pane.window.firstResponder === pane.view.waitingView)
    XCTAssertTrue(pane.view.waitingBack.isEnabled)
    XCTAssertTrue(pane.view.waitingEnclosing.isEnabled)

    pane.view.waitingBack.performClick(nil)
    parked.release()
    await pane.applet.settle()

    XCTAssertEqual(pane.applet.currentDirectory, "/s")
    XCTAssertEqual(pane.names, ["here"])
    XCTAssertEqual(pane.applet.userFileSource, "/s")
    XCTAssertFalse(pane.tab.canGoBack)
  }

  /// Catches Enclosing Folder and a breadcrumb that do not pick the way back down.
  func testGoingUpPicksTheFolderItCameFrom() async {
    let folders = tree()
    let pane = pane("/s/alpha", lister: folders.lister)
    await pane.open()

    pane.tab.goToEnclosing()
    await pane.applet.settle()

    XCTAssertEqual(pane.applet.currentDirectory, "/s")
    XCTAssertEqual(pane.picked, ["alpha"])

    let root = pane.view.pathBar.enclosing[0]
    XCTAssertEqual(root.title, "/")
    root.performClick(nil)
    await pane.applet.settle()

    XCTAssertEqual(pane.applet.currentDirectory, "/")
    XCTAssertEqual(pane.picked, ["s"])
    XCTAssertNil(pane.tab.enclosingPath)

    pane.tab.goHome()
    await pane.applet.settle()

    XCTAssertEqual(pane.applet.currentDirectory, "/synthetic/home")
    XCTAssertEqual(pane.picked, [])
    XCTAssertEqual(pane.tab.history.map(\.path), ["/s/alpha", "/s", "/"])
  }

  /// Catches a Back history that grows without bound, and a move to the folder already shown that
  /// lists it again or adds to the history.
  func testTheHistoryIsBoundedAndAMoveToTheSameFolderIsNone() async {
    let folders = tree()
    let pane = pane(lister: folders.lister)
    await pane.open()
    let listings = folders.listed.count

    pane.tab.go(to: "/s/")
    await pane.applet.settle()

    XCTAssertEqual(folders.listed.count, listings)
    XCTAssertFalse(pane.tab.canGoBack)

    for turn in 0..<(ExplorerTab.historyLimit + 10) {
      pane.tab.go(to: turn.isMultiple(of: 2) ? "/s/alpha" : "/s")
      await pane.applet.settle()
    }

    XCTAssertEqual(pane.tab.history.count, ExplorerTab.historyLimit)
  }

  /// Catches a gone or refused folder that shows as empty, sends the pane home, offers no way out,
  /// or is returned to by Back though it never listed.
  func testAFolderThatCannotBeListedSaysSoAndOffersTheWaysOut() async {
    for (code, text) in [
      (ENOENT, "\u{201C}/s/beta\u{201D} cannot be found."),
      (EPERM, "macOS has not allowed uniterm to read \u{201C}/s/beta\u{201D}."),
      (EACCES, "\u{201C}/s/beta\u{201D} could not be read: Permission denied."),
      (
        EIO, "\u{201C}/s/beta\u{201D} could not be checked. The drive is not answering."
      ),
    ] {
      let folders = tree()
      folders.fail("/s/beta", with: code)
      let pane = pane(lister: folders.lister)
      var said: [String] = []
      pane.view.postAnnouncement = { said.append($0) }
      await pane.open()

      pane.pick("beta")
      try? await pane.pressReturn()

      XCTAssertEqual(pane.applet.currentDirectory, "/s/beta", text)
      XCTAssertEqual(try savedFolder(pane), "/s/beta")
      XCTAssertFalse(pane.view.message.isHidden, text)
      XCTAssertEqual(pane.view.message.stringValue, text)
      XCTAssertTrue(pane.view.listing.isHidden)
      XCTAssertTrue(pane.window.firstResponder === pane.view)
      XCTAssertEqual(said, [text])
      XCTAssertEqual(
        [pane.view.problemBack, pane.view.problemEnclosing, pane.view.problemHome].map(\.isEnabled),
        [true, true, true])

      // On to another folder, which does not keep the unreadable one for Back.
      pane.view.problemEnclosing.performClick(nil)
      await pane.applet.settle()

      XCTAssertEqual(pane.applet.currentDirectory, "/s", text)
      XCTAssertEqual(pane.picked, ["beta"])
      XCTAssertTrue(pane.view.message.isHidden)
      XCTAssertFalse(pane.tab.canGoBack, text)

      try? await pane.pressReturn()
      pane.view.problemBack.performClick(nil)
      await pane.applet.settle()
      XCTAssertEqual(pane.applet.currentDirectory, "/s", text)

      try? await pane.pressReturn()
      pane.view.problemHome.performClick(nil)
      await pane.applet.settle()
      XCTAssertEqual(pane.applet.currentDirectory, "/synthetic/home", text)
    }
  }

  /// Catches a move to the folder already shown doing nothing after its listing failed, as Go to
  /// Home Folder does when home itself could not be listed.
  func testAMoveToTheShownFolderListsItAgainAfterAFailure() async {
    let folders = tree()
    let home = "/synthetic/home"
    folders.fail(home, with: EPERM)
    let pane = pane(home, lister: folders.lister)
    await pane.open()

    let listings = folders.listed.count

    pane.view.problemHome.performClick(nil)
    await pane.applet.settle()

    XCTAssertEqual(folders.listed.count, listings + 1)
    XCTAssertFalse(pane.view.message.isHidden)

    folders.recover(home)
    pane.tab.go(to: home)
    await pane.applet.settle()

    XCTAssertEqual(pane.names, ["in-home"])
    XCTAssertFalse(pane.tab.canGoBack)
  }

  /// Catches the Files and Folders sentence lost between the listing and the pane.
  func testARefusalWithASwitchNamesItInThePane() async {
    let folders = tree()
    folders.fail("/s", with: EPERM)
    let pane = pane(lister: folders.lister(settingApplies: true))
    await pane.open()

    XCTAssertTrue(
      pane.view.message.stringValue.hasSuffix(
        "You can allow it in System Settings, Privacy & Security, Files and Folders."),
      pane.view.message.stringValue)
  }

  /// Catches a restored pane whose folder is gone offering ways out that do nothing.
  func testARestoredPaneWithAMissingFolderCanBeLeft() async throws {
    for (enclosing, expected) in [(true, "/s"), (false, "/synthetic/home")] {
      let description = FileExplorerDescription.description(
        trees: [FileExplorerDescription.tree(folder: "/s/gone")], selected: 0)
      let applet = FileExplorerApplet(
        restoring: try FileExplorerDescription.restore(description),
        home: testHome,
        lister: tree().lister(
          settingApplies: false, info: fakeInfo(exists: { $0 != "/s/gone" })))
      defer { applet.close() }

      applet.start(origin: .restore)
      await applet.settle()

      XCTAssertEqual(
        applet.explorer.message.stringValue, "\u{201C}/s/gone\u{201D} cannot be found.")

      let button = enclosing ? applet.explorer.problemEnclosing : applet.explorer.problemHome
      XCTAssertTrue(button.isEnabled)
      button.performClick(nil)
      await applet.settle()

      XCTAssertEqual(applet.currentDirectory, expected)
      XCTAssertTrue(applet.explorer.message.isHidden)
      XCTAssertEqual(applet.explorer.listing.isHidden, false)
    }
  }

  /// Catches a double-click that opens another row than the one under the pointer, and a Command
  /// or Shift double-click that opens a pick without that row.
  func testADoubleClickOpensTheRowUnderThePointer() async {
    let folders = FakeFolders(["/s": [.file("a"), .file("b"), .file("c")]])
    let url = { (name: String) in URL(fileURLWithPath: "/s/\(name)", isDirectory: false) }
    let pane = pane(lister: folders.lister)
    await pane.open()

    pane.pick("a", "b")
    for modifiers in [NSEvent.ModifierFlags.command, .shift] {
      pane.view.listing.openClicked(row: 2, modifiers: modifiers)
    }

    XCTAssertEqual(pane.host.openedFiles, [])
    XCTAssertEqual(pane.host.openedBatches, [])

    pane.view.listing.openClicked(row: 1, modifiers: .command)
    XCTAssertEqual(pane.host.openedBatches, [[url("a"), url("b")]])

    pane.view.listing.openClicked(row: 2)

    XCTAssertEqual(pane.host.openedFiles, [url("c")])
    XCTAssertEqual(pane.picked, ["c"])
    XCTAssertEqual(pane.tab.pickedEntries.map(\.name), ["c"])
  }

  /// Catches a way out offered that leads nowhere.
  func testTheMessageAtTheRootOffersOnlyTheWayHome() async {
    let folders = tree()
    folders.fail("/", with: EPERM)
    let pane = pane("/", lister: folders.lister)
    await pane.open()

    XCTAssertFalse(pane.view.problemBack.isEnabled)
    XCTAssertFalse(pane.view.problemEnclosing.isEnabled)
    XCTAssertTrue(pane.view.problemHome.isEnabled)
  }

  /// Catches a failure that is taken for read while the user was elsewhere, and so never read.
  func testAFailureInAPaneWithoutTheKeyboardIsReadWhenItGetsIt() async {
    let folders = tree()
    folders.fail("/", with: EPERM)
    let pane = pane("/", lister: folders.lister)
    var said: [String] = []
    pane.view.postAnnouncement = { said.append($0) }
    let elsewhere = NSTextField()
    pane.view.addSubview(elsewhere)
    XCTAssertTrue(pane.window.makeFirstResponder(elsewhere))

    pane.applet.start(origin: .user)
    await pane.applet.settle()

    XCTAssertEqual(said, [], "read to a user who is elsewhere")

    pane.applet.focus()

    XCTAssertEqual(said, [pane.view.message.stringValue])
  }

  /// Catches a pane without the keyboard taking it as its folder changes, and a failure read aloud
  /// while the user is elsewhere.
  func testAMoveInAPaneWithoutTheKeyboardTakesNone() async {
    let folders = tree()
    folders.fail("/s/beta", with: EPERM)
    let pane = pane(lister: folders.lister)
    var said: [String] = []
    pane.view.postAnnouncement = { said.append($0) }
    pane.applet.start(origin: .user)
    await pane.applet.settle()

    let elsewhere = NSTextField()
    pane.view.addSubview(elsewhere)
    XCTAssertTrue(pane.window.makeFirstResponder(elsewhere))
    let responder = pane.window.firstResponder

    pane.tab.enter(.folder("alpha"))
    await pane.applet.settle()
    pane.tab.enter(.folder("missing"))
    await pane.applet.settle()

    XCTAssertTrue(pane.window.firstResponder === responder)
    XCTAssertEqual(said, [])
  }

  /// Catches rows that do not come from the link's target, and a path bar, a directory, or an
  /// Enclosing Folder that follows the link to it.
  func testALinkedFolderKeepsTheLinksPath() async throws {
    let folder = try makeRealFolder()
    let manager = FileManager.default
    try manager.createDirectory(
      atPath: folder + "/far/target", withIntermediateDirectories: true)
    try Data().write(to: URL(fileURLWithPath: folder + "/far/target/inside", isDirectory: false))
    try manager.createSymbolicLink(
      atPath: folder + "/link", withDestinationPath: folder + "/far/target")

    let pane = pane(folder, lister: liveLister())
    await pane.open()

    // The listing follows no link, so the row opens as a folder only once its drive has answered.
    let deadline = ContinuousClock.now + .seconds(10)

    while pane.view.listing.entries.first(where: { $0.name == "link" })?.isFolder != true {
      guard ContinuousClock.now < deadline else { return XCTFail("the link was never looked up") }

      try await Task.sleep(for: .milliseconds(1))
      await pane.applet.settle()
    }

    pane.pick("link")
    try await pane.pressReturn()

    XCTAssertEqual(pane.names, ["inside"])
    XCTAssertEqual(pane.applet.currentDirectory, folder + "/link")
    XCTAssertEqual(pane.applet.userFileSource, folder + "/far/target")
    XCTAssertEqual(pane.view.pathBar.current.stringValue, "link")
    XCTAssertEqual(pane.view.pathBar.enclosing.last?.toolTip, folder)

    pane.tab.goToEnclosing()
    await pane.applet.settle()

    XCTAssertEqual(pane.applet.currentDirectory, folder)
    XCTAssertEqual(pane.picked, ["link"])
  }

  /// Catches one file opened as a batch, a batch opened one file at a time, which would skip the
  /// host's question about a large one, folders opened anywhere but in tabs of their own, and a
  /// folder alone sent to the host, which would open a terminal.
  func testWhatIsPickedDecidesWhatOpens() async throws {
    let many = (1...11).map { "file\($0)" }
    let folders = FakeFolders([
      "/s": [.folder("d1"), .folder("d2")] + many.map { .file($0) },
      "/s/d1": [],
      "/s/d2": [],
    ])
    let url = { (name: String) in URL(fileURLWithPath: "/s/\(name)", isDirectory: false) }
    let pane = pane(lister: folders.lister)
    await pane.open()
    let first = pane.tab.id
    var titles: [String] { pane.applet.publishedTabs.all.map(\.title) }

    try await pane.pressReturn()
    XCTAssertEqual(pane.host.openedFiles, [])
    XCTAssertEqual(pane.host.openedBatches, [])

    pane.pick("file1")
    try await pane.pressReturn()
    XCTAssertEqual(pane.host.openedFiles, [url("file1")])
    XCTAssertEqual(pane.host.openedBatches, [])

    pane.table.selectRowIndexes(IndexSet(2..<13), byExtendingSelection: false)
    try await pane.pressReturn()
    XCTAssertEqual(pane.host.openedBatches.map(\.count), [11])
    XCTAssertEqual(pane.host.openedBatches.first?.first, url("file1"))
    XCTAssertEqual(pane.host.openedFiles.count, 1)
    XCTAssertEqual(titles, ["s"])

    pane.pick("d1", "file2")
    try await pane.pressReturn()
    XCTAssertEqual(pane.host.openedFiles.last, url("file2"))
    XCTAssertEqual(titles, ["s", "d1"])
    XCTAssertEqual(pane.applet.currentDirectory, "/s/d1")

    XCTAssertTrue(pane.applet.selectTab(id: first))
    pane.pick("d1", "d2")
    try await pane.pressReturn()
    XCTAssertEqual(pane.host.openedFiles.count, 2)
    XCTAssertEqual(pane.host.openedBatches.count, 1)
    XCTAssertEqual(titles, ["s", "d1", "d2", "d1"])
    XCTAssertEqual(pane.applet.currentDirectory, "/s/d2")
    XCTAssertTrue(pane.window.firstResponder === pane.table)
    XCTAssertTrue(pane.host.sent.isEmpty)
    XCTAssertTrue(pane.host.confirmations.isEmpty)

    XCTAssertTrue(pane.applet.selectTab(id: first))
    pane.pick("d1")
    try await pane.pressReturn()
    XCTAssertEqual(pane.applet.currentDirectory, "/s/d1")
    XCTAssertEqual(pane.applet.publishedTabs.count, 4)
  }

  /// Catches Enter or a double-click that opens nothing, a held Return that walks down through
  /// folders, a Return with a modifier taken from the menu, and a double-click on the header
  /// opening the pick.
  func testReturnEnterAndADoubleClickOpen() async throws {
    let folders = tree()
    let pane = pane(lister: folders.lister)
    await pane.open()

    pane.pick("notes.txt")

    try pane.press("\r", keyCode: 36, isRepeat: true)
    for modifiers in [NSEvent.ModifierFlags.command, .option, .control] {
      try pane.press("\r", keyCode: 36, modifiers: modifiers)
    }
    pane.view.listing.openClicked(row: -1)
    XCTAssertEqual(pane.host.openedFiles, [])

    try pane.press("\r", keyCode: 36)
    try pane.press("\u{3}", keyCode: 76, modifiers: .numericPad)
    pane.view.listing.openClicked(row: 2)

    XCTAssertEqual(pane.host.openedFiles.count, 3)
    XCTAssertEqual(pane.table.doubleAction.map(NSStringFromSelector), "doubleClicked:")
    XCTAssertTrue(pane.table.target === pane.view.listing)
  }

  /// Catches arrow keys that no longer move the pick, type-select that matches a time or a size in
  /// place of a name, and a pick by either that Return does not see.
  func testArrowsAndTypedLettersPickRows() async throws {
    let folders = tree()
    let pane = pane(lister: folders.lister)
    await pane.open()

    let down = String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!)
    let up = String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!)
    let arrows: NSEvent.ModifierFlags = [.function, .numericPad]

    try pane.press(down, keyCode: 125, modifiers: arrows)
    try pane.press(down, keyCode: 125, modifiers: arrows)
    XCTAssertEqual(pane.picked, ["beta"])

    try pane.press(up, keyCode: 126, modifiers: arrows)
    XCTAssertEqual(pane.picked, ["alpha"])
    XCTAssertEqual(pane.tab.pickedEntries.map(\.name), ["alpha"])

    try pane.press("n", keyCode: 45)
    XCTAssertEqual(pane.picked, ["notes.txt"])
    XCTAssertEqual(pane.tab.pickedEntries.map(\.name), ["notes.txt"])

    let columns = pane.table.tableColumns
    let typed = columns.map {
      pane.view.listing.tableView(pane.table, typeSelectStringFor: $0, row: 0)
    }
    XCTAssertEqual(typed, ["alpha", nil, nil])
  }

  /// Catches a way out missing from a listing that stalls after its first rows.
  func testAListingStalledAfterItsFirstRowsCanBeLeft() async {
    let parked = ParkedRead()
    defer { parked.release() }

    let lister = FolderLister(read: { path, _, report in
      report(.opened(realPath: path))
      report(.entries([.file("early")]))
      if path == "/s/stalls" { parked.park() }
      return 0
    })
    let pane = pane(lister: lister)
    await pane.open()

    pane.tab.enter(.folder("stalls"))
    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)
    XCTAssertTrue(pane.tab.canGoBack)
    XCTAssertEqual(pane.tab.enclosingPath, "/s")

    pane.view.pathBar.back.performClick(nil)

    XCTAssertEqual(pane.applet.currentDirectory, "/s")
    parked.release()
    await pane.applet.settle()
  }
}
