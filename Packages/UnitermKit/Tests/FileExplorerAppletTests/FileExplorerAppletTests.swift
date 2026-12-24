import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import SourceAccess
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// The explorer's folder: how a pane starts, what it reports while its check runs and after, and
/// what a program's read scope is checked against. These cannot show the pane on screen.
/// `FileExplorerUITests` does.
@MainActor
final class FileExplorerAppletTests: XCTestCase {
  private func savedFolder(_ applet: FileExplorerApplet) throws -> String {
    try FileExplorerDescription.restore(applet.describe()).folder
  }

  private func restored(
    _ folder: String, directories: DirectoryResolver
  ) -> FileExplorerApplet {
    FileExplorerApplet(
      restoring: .init(
        trees: [FileExplorerDescription.tree(folder: folder)], selected: 0, folders: [folder]),
      directories: directories, lister: .testing())
  }

  /// Catches a pane that does not start where the pane it came from was, or that has no folder
  /// when there was none.
  func testANewPaneStartsInItsDirectoryAndElseInHome() async {
    for (start, folder) in [
      (StartDirectory.resolved(.testing("/synthetic/project")), "/synthetic/project"),
      (.held("/synthetic/held"), "/synthetic/held"),
      (nil, "/synthetic/home"),
    ] {
      let applet = FileExplorerApplet(
        start: start, directories: .testing(), lister: .testing())

      applet.start(origin: .user)
      await applet.settle()

      XCTAssertEqual(applet.currentDirectory, folder)
      XCTAssertEqual(applet.folder.state, .shown, folder)
    }
  }

  /// Catches a pane with no last component that has no title, and one whose title is its whole
  /// path.
  func testTheTitleIsTheFoldersNameAndTheRootIsItself() {
    for (folder, title) in [("/synthetic/project", "project"), ("/", "/")] {
      let applet = FileExplorerApplet(
        start: .resolved(.testing(folder)), directories: .testing(), lister: .testing())

      XCTAssertEqual(applet.title, title)
    }
  }

  /// Catches a check that blocks the main thread, and a waiting pane that reports another folder
  /// than the one it was asked for or shows a program its folder.
  func testAPaneWhoseCheckHasNotAnsweredWaitsOffTheMainThread() async throws {
    let gate = DirectoryGate()
    defer { gate.openAll() }

    let applet = FileExplorerApplet(
      start: .held("/synthetic/share"), directories: gate.resolver(), lister: .testing())

    applet.start(origin: .user)

    let checking = await gate.waitForCheck()
    XCTAssertTrue(checking)
    XCTAssertFalse(gate.checkedOnMainThread)
    XCTAssertEqual(applet.folder.state, .checking)
    XCTAssertFalse(applet.explorer.waitingView.isHidden)
    XCTAssertEqual(applet.explorer.waitingView.folder, "/synthetic/share")
    XCTAssertEqual(applet.title, "share")
    XCTAssertEqual(applet.currentDirectory, "/synthetic/share")
    XCTAssertEqual(applet.userFileSource, UnreadableTabSource.path)
    XCTAssertEqual(try savedFolder(applet), "/synthetic/share")

    gate.openAll()
    await applet.settle()

    XCTAssertEqual(applet.folder.state, .shown)
    XCTAssertTrue(applet.explorer.waitingView.isHidden)
  }

  /// Catches a late answer that takes the pane back to the folder the user left.
  func testAReplyAfterTheHomeButtonChangesNothing() async throws {
    let gate = DirectoryGate()
    defer { gate.openAll() }

    let host = RecordingHost()
    let applet = FileExplorerApplet(
      start: .held("/synthetic/share"), directories: gate.resolver(), lister: .testing())
    applet.host = host
    applet.start(origin: .user)

    let checking = await gate.waitForCheck()
    XCTAssertTrue(checking)

    applet.explorer.waitingView.pressStartInHome()

    XCTAssertEqual(applet.currentDirectory, "/synthetic/home")
    XCTAssertEqual(applet.folder.state, .shown)
    XCTAssertGreaterThan(host.changes, 0)
    XCTAssertGreaterThan(host.tabChanges, 0)

    gate.openAll()
    await applet.settle()

    XCTAssertTrue(applet.explorer.waitingView.isHidden)

    XCTAssertEqual(applet.currentDirectory, "/synthetic/home")
    XCTAssertEqual(try savedFolder(applet), "/synthetic/home")
  }

  /// Catches a new pane left on a folder that is gone, and a restored one that moves to home and
  /// forgets the folder the user had.
  func testAGoneFolderFallsHomeForANewPaneAndStaysForARestoredOne() async throws {
    let directories = DirectoryResolver.testing(exists: { $0 != "/synthetic/gone" })
    let new = FileExplorerApplet(
      start: .held("/synthetic/gone"), directories: directories, lister: .testing())
    let back = restored(
      "/synthetic/gone", directories: directories)
    let saved = back.describe()

    new.start(origin: .user)
    back.start(origin: .restore)
    await new.settle()
    await back.settle()

    XCTAssertEqual(new.currentDirectory, "/synthetic/home")
    XCTAssertTrue(new.explorer.message.isHidden)

    XCTAssertEqual(back.folder.state, .shown)
    XCTAssertEqual(back.tab.listing?.state, .failed(ENOENT))
    XCTAssertEqual(back.title, "gone")
    XCTAssertEqual(back.currentDirectory, "/synthetic/gone")
    XCTAssertEqual(back.userFileSource, UnreadableTabSource.path)
    XCTAssertEqual(back.describe(), saved)
    XCTAssertFalse(back.explorer.message.isHidden)
    XCTAssertTrue(back.explorer.message.stringValue.contains("/synthetic/gone"))
    XCTAssertTrue(back.explorer.waitingView.isHidden)
  }

  /// Catches a focus that keeps the old real path when a link is pointed elsewhere, and a failed
  /// listing that leaves the old one standing.
  func testFocusTakesTheRealPathAgain() async {
    let answer = Mutex<String?>("/synthetic/real-one")
    let fails = Mutex(false)
    let host = RecordingHost()
    let applet = FileExplorerApplet(
      start: .resolved(.testing("/synthetic/link")), directories: .testing(),
      lister: FolderLister(read: { _, _, report in
        guard !fails.withLock({ $0 }) else { return ENOENT }

        report(.opened(realPath: answer.withLock { $0 }))
        return 0
      }))
    applet.host = host
    applet.start(origin: .user)
    await applet.settle()

    XCTAssertEqual(applet.userFileSource, "/synthetic/real-one")
    XCTAssertEqual(applet.currentDirectory, "/synthetic/link")

    answer.withLock { $0 = "/synthetic/real-two" }
    applet.focus()
    await applet.settle()

    XCTAssertEqual(applet.userFileSource, "/synthetic/real-two")

    let changes = host.changes
    fails.withLock { $0 = true }
    applet.focus()
    await applet.settle()

    XCTAssertEqual(applet.userFileSource, UnreadableTabSource.path)
    XCTAssertGreaterThan(host.changes, changes)
    applet.close()
  }

  /// Catches a program told about a folder before it is listed, after the system gave no real path
  /// for it, or through a link inside its scope that leads outside it.
  func testAReadScopeIsCheckedAgainstTheResolvedFolder() async throws {
    let base = try makeRealFolder()
    let scopeFolder = base + "/scope"
    let manager = FileManager.default

    for folder in [scopeFolder + "/inside", base + "/outside"] {
      try manager.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    try manager.createSymbolicLink(
      atPath: scopeFolder + "/link", withDestinationPath: base + "/outside")

    let access = ReadAccess(scope: try ReadScope(directories: [scopeFolder]))

    func shown(_ folder: String, lister: FolderLister) async -> Bool {
      let applet = FileExplorerApplet(
        start: .resolved(.testing(folder)), directories: .testing(), lister: lister)

      applet.start(origin: .user)
      await applet.settle()

      return access.mayShow(source: applet.userFileSource)
    }

    let inside = await shown(scopeFolder + "/inside", lister: FolderLister())
    let linked = await shown(scopeFolder + "/link", lister: FolderLister())
    let failed = await shown(scopeFolder + "/inside", lister: .testing(realPath: { _ in nil }))

    XCTAssertTrue(inside)
    XCTAssertFalse(linked)
    XCTAssertFalse(failed)

    let parked = ParkedRead()
    defer { parked.release() }

    let pending = FileExplorerApplet(
      start: .resolved(.testing(scopeFolder + "/inside")), directories: .testing(),
      lister: FolderLister(read: parked.read()))
    pending.start(origin: .user)

    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)
    XCTAssertFalse(access.mayShow(source: pending.userFileSource))

    parked.release()
    await pending.settle()

    XCTAssertTrue(access.mayShow(source: pending.userFileSource))
  }

  /// Catches a waiting view that appears or goes without the keyboard the pane held, and one that
  /// takes the keyboard another view holds.
  func testTheKeyboardFollowsTheWaitingView() async throws {
    for paneHoldsKeyboard in [true, false] {
      let gate = DirectoryGate()
      defer { gate.openAll() }

      let applet = FileExplorerApplet(
        start: .held("/synthetic/share"), directories: gate.resolver(), lister: .testing())
      let elsewhere = NSTextView(frame: NSRect(x: 0, y: 300, width: 400, height: 100))
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless],
        backing: .buffered, defer: true)
      let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))

      window.isReleasedWhenClosed = false
      window.contentView = content
      applet.view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
      content.addSubview(applet.view)
      content.addSubview(elsewhere)

      let before: NSView = paneHoldsKeyboard ? applet.explorer : elsewhere
      XCTAssertTrue(window.makeFirstResponder(before))

      applet.start(origin: .user)

      let checking = await gate.waitForCheck()
      XCTAssertTrue(checking)
      XCTAssertTrue(
        window.firstResponder === (paneHoldsKeyboard ? applet.explorer.waitingView : elsewhere),
        "while checking, pane holds keyboard: \(paneHoldsKeyboard)")

      gate.openAll()
      await applet.settle()

      XCTAssertTrue(
        window.firstResponder
          === (paneHoldsKeyboard ? applet.explorer.listing.tableView : elsewhere),
        "once shown, pane holds keyboard: \(paneHoldsKeyboard)")

      window.close()
    }
  }

  /// Catches explorer checks parked on dead paths that hold back a terminal's directory check. The
  /// app gives the explorer a resolver of its own, which `scripts/check-resolved-directory.sh`
  /// holds it to. This shows what that buys.
  func testExplorerChecksParkedOnDeadPathsDoNotDelayATerminalsCheck() async {
    let gate = DirectoryGate()
    defer { gate.openAll() }

    let explorers = gate.resolver()
    let terminals = DirectoryResolver.testing()
    let count = DirectoryResolver.defaultMaximumChecksInFlight + 1
    let panes = (0..<count).map {
      restored(
        "/synthetic/dead-\($0)", directories: explorers)
    }

    for pane in panes { pane.start(origin: .restore) }

    for _ in 0..<explorers.maximumChecksInFlight {
      let parked = await gate.waitForCheck()
      XCTAssertTrue(parked)
    }

    XCTAssertEqual(gate.checkedPaths.count, explorers.maximumChecksInFlight)

    let answered = await terminals.check("/synthetic/project")

    XCTAssertEqual(answered?.path, "/synthetic/project")
    XCTAssertTrue(panes.allSatisfy { $0.folder.state == .checking })

    gate.openAll()
    for pane in panes { await pane.settle() }
  }

  /// Catches a closed pane's folder check that still waits for a slot and starts a kernel call once
  /// one frees. A call already in the kernel cannot be ended, and a waiting one can.
  func testAClosedPanesWaitingCheckNeverStarts() async {
    await assertWaitingCheckNeverStarts { $0.close() }
  }

  /// Catches the check of a folder the Home press replaced, started once a slot frees.
  func testAWaitingCheckTheHomeButtonReplacedNeverStarts() async {
    await assertWaitingCheckNeverStarts { $0.explorer.waitingView.pressStartInHome() }
  }

  /// Parks one check, queues a pane's behind it, gives that pane up, and frees the slot. A third
  /// pane's check waits behind the given-up one, so it starts next only when that one is gone.
  private func assertWaitingCheckNeverStarts(
    after giveUp: (FileExplorerApplet) -> Void, file: StaticString = #filePath, line: UInt = #line
  ) async {
    let gate = DirectoryGate()
    defer { gate.openAll() }

    let directories = DirectoryResolver(
      exists: gate.check, home: "/synthetic/home", maximumChecksInFlight: 1)
    let panes = ["/synthetic/parked", "/synthetic/given-up", "/synthetic/next"].map {
      FileExplorerApplet(
        start: .held($0), directories: directories, lister: .testing())
    }

    panes[0].start(origin: .user)
    let isParked = await gate.waitForCheck()
    XCTAssertTrue(isParked, file: file, line: line)

    panes[1].start(origin: .user)
    let entered = await gate.waitForCheck(timeout: 0.5)
    XCTAssertFalse(entered, file: file, line: line)

    giveUp(panes[1])
    panes[2].start(origin: .user)
    gate.open()

    let nextStarted = await gate.waitForCheck()
    XCTAssertTrue(nextStarted, file: file, line: line)
    XCTAssertEqual(
      gate.checkedPaths, ["/synthetic/parked", "/synthetic/next"], file: file, line: line)

    gate.openAll()
    for pane in panes { await pane.settle() }
  }

  /// Catches a closed pane that takes another pane's wait for the same folder away with its own.
  func testClosingOnePaneLeavesAnotherWaitingOnTheSameFolder() async {
    let gate = DirectoryGate()
    defer { gate.openAll() }

    let directories = DirectoryResolver(
      exists: gate.check, home: "/synthetic/home", maximumChecksInFlight: 1)
    let parked = restored(
      "/synthetic/parked", directories: directories)
    let closing = restored(
      "/synthetic/shared", directories: directories)
    let staying = restored(
      "/synthetic/shared", directories: directories)

    parked.start(origin: .restore)
    let isParked = await gate.waitForCheck()
    XCTAssertTrue(isParked)

    closing.start(origin: .restore)
    staying.start(origin: .restore)
    let entered = await gate.waitForCheck(timeout: 0.5)
    XCTAssertFalse(entered)

    closing.close()
    gate.openAll()
    await parked.settle()
    await staying.settle()

    XCTAssertEqual(staying.folder.state, .shown)
    XCTAssertEqual(gate.checkedPaths, ["/synthetic/parked", "/synthetic/shared"])
  }
}
