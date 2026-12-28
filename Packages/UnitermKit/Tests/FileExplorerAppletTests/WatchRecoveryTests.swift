import AppKit
import AppletKit
import FileWatching
import FileWatchingTestSupport
import LookupPool
import LookupTestSupport
import LookupWire
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// What a pane does when its watch is lost with its helper. These cannot show that a real window
/// stops being key, since a test's window never is.
@MainActor
final class WatchRecoveryTests: XCTestCase {
  private var panes: [ExplorerPane] = []
  private let streams = FakeFolderStreams()
  private let scheduler = ManualScheduler()
  private let clock = FakeClock()
  private let disk = Disk()

  /// The window the user is in.
  private var key: NSWindow?

  private lazy var helpers = FakeLookups(list: disk.list, watching: streams.watching)
  private lazy var lister = FolderLister(
    looking: LookupPool.fake(helpers, stuckAfter: .seconds(2), schedule: clock.schedule))

  override func tearDown() async throws {
    disk.release()

    for pane in panes {
      pane.applet.close()
      pane.window.close()
    }
    panes = []
  }

  private func open(_ folder: String, lister other: FolderLister? = nil) async -> ExplorerPane {
    let pane = ExplorerPane(folder, lister: other ?? lister, scheduler: scheduler)
    pane.applet.windowIsKey = { [weak self] window in self?.key === window }
    panes.append(pane)
    key = pane.window
    await pane.open()

    return pane
  }

  private func settle() async {
    for pane in panes { await pane.applet.settle() }
  }

  /// Ends the helper as the pool does a stuck one: a listing that does not return is withdrawn, and
  /// nothing else is waited for.
  private func endHelper() async {
    let ended = helpers.ended
    let stuck = lister.list("/stuck")
    let isParked = await disk.stuck.waitUntilParked()
    XCTAssertTrue(isParked)

    stuck.cancel()
    lister.settle()
    clock.advance(.seconds(2))

    await until("the stuck helper was never ended") { helpers.ended > ended }
    await settle()
  }

  /// Waits for what another queue does, and fails once it has plainly not happened.
  private func until(_ failure: String, _ done: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(10)

    while !done() {
      guard ContinuousClock.now < deadline else { return XCTFail(failure) }

      try? await Task.sleep(for: .milliseconds(1))
    }
  }

  /// Catches a hidden tab of the focused pane taking itself for the one the user looks at, so it
  /// starts listings nobody sees.
  func testAHiddenTabOfTheFocusedPaneDoesNotRecover() async {
    let pane = await open("/t")
    XCTAssertNotNil(pane.applet.openTab(startingIn: .testing("/s"), for: nil, byGroupOwner: false))
    await settle()
    XCTAssertEqual(streams.live.sorted(), ["/s", "/t"])

    await endHelper()

    XCTAssertEqual(disk.count("/s"), 2)
    XCTAssertEqual(disk.count("/t"), 1)
    XCTAssertEqual(streams.live, ["/s"])
  }

  /// Catches a pane the user is not in that starts a helper by itself, the focused one left without
  /// its watch, and an unfocused one that stays without it once focused.
  func testOnlyTheFocusedPaneSetsItsWatchUpAgainByItself() async {
    let other = await open("/t")
    let focused = await open("/s")
    XCTAssertEqual(streams.live.sorted(), ["/s", "/t"])

    await endHelper()

    XCTAssertEqual(disk.count("/s"), 2)
    XCTAssertEqual(disk.count("/t"), 1)
    XCTAssertEqual(streams.live, ["/s"])
    XCTAssertEqual(helpers.started, 2)

    key = other.window
    other.applet.focus()
    await settle()

    XCTAssertEqual(disk.count("/t"), 2)
    XCTAssertEqual(streams.live.sorted(), ["/s", "/t"])
    _ = focused
  }

  /// Catches helpers started again with nobody in any pane.
  func testNoPaneStartsAHelperWhileTheUserIsInNone() async {
    let first = await open("/s")
    let second = await open("/t")
    key = nil

    await endHelper()

    XCTAssertEqual(helpers.started, 1)
    XCTAssertEqual(disk.count("/s"), 1)
    XCTAssertEqual(disk.count("/t"), 1)
    XCTAssertEqual(first.names, ["s"])
    XCTAssertEqual(second.names, ["t"])
  }

  /// Catches a drive that sticks each time ending and starting helpers in a loop, and a focused pane
  /// left stale once the wait is over.
  func testTheFocusedPaneWaitsBeforeItRecoversAgain() async {
    let pane = await open("/s")

    await endHelper()
    XCTAssertEqual(disk.count("/s"), 2)

    await endHelper()
    scheduler.advance(by: ExplorerTab.recoveryRenewal - 1)
    await settle()
    XCTAssertEqual(disk.count("/s"), 2)
    XCTAssertEqual(helpers.started, 2)

    scheduler.advance(by: 1)
    await settle()
    XCTAssertEqual(disk.count("/s"), 3)
    XCTAssertEqual(streams.live, ["/s"])
    _ = pane
  }

  /// Catches a delayed recovery made for a pane the user has left meanwhile.
  func testAPaneLeftBeforeTheWaitIsOverDoesNotRecover() async {
    let pane = await open("/s")

    await endHelper()
    await endHelper()

    XCTAssertTrue(pane.window.makeFirstResponder(nil))
    await settle()
    scheduler.advance(by: ExplorerTab.recoveryRenewal)
    await settle()

    XCTAssertEqual(disk.count("/s"), 2)
    XCTAssertEqual(helpers.started, 2)
  }

  /// Catches a listing nobody asked for that keeps its pane waiting on the drive after the user left,
  /// by the keyboard or by the window, so its helper is never ended.
  func testLeavingThePaneWithdrawsTheListingThatRecoversItsWatch() async {
    await recoveryIsWithdrawn(leavingWindow: false)
  }

  /// The same for a window that stops being key.
  func testLeavingTheWindowWithdrawsTheListingThatRecoversItsWatch() async {
    await recoveryIsWithdrawn(leavingWindow: true)
  }

  private func recoveryIsWithdrawn(leavingWindow leavesWindow: Bool) async {
    let pane = await open("/s")
    let lists = disk.count("/s")
    let ended = helpers.ended

    disk.holds("/s", true)
    let stuck = lister.list("/stuck")
    var isParked = await disk.stuck.waitUntilParked()
    XCTAssertTrue(isParked)
    stuck.cancel()
    lister.settle()
    clock.advance(.seconds(2))
    isParked = await disk.held.waitUntilParked()
    XCTAssertTrue(isParked, "no recovery")

    if leavesWindow {
      key = nil
      NotificationCenter.default.post(
        name: NSWindow.didResignKeyNotification, object: pane.window)
    } else {
      XCTAssertTrue(pane.window.makeFirstResponder(nil))
    }

    await settle()
    clock.advance(.seconds(2))
    await until("the recovering listing still holds its helper") { helpers.ended >= ended + 2 }
    await settle()

    XCTAssertEqual(pane.names, ["s"], "the rows went")
    XCTAssertEqual(disk.count("/s"), lists + 1)

    disk.holds("/s", false)
    key = pane.window
    pane.applet.focus()
    await settle()

    XCTAssertEqual(disk.count("/s"), lists + 2, "focus did not list again")
    XCTAssertEqual(streams.live, ["/s"])
  }

  /// Catches the listing that follows a recovery, for a change that came during it, keeping its
  /// helper after the user left.
  func testLeavingThePaneWithdrawsTheListingThatFollowsARecovery() async {
    let pane = await open("/s")
    let ended = helpers.ended

    disk.holds("/s", true)
    let stuck = lister.list("/stuck")
    var isParked = await disk.stuck.waitUntilParked()
    XCTAssertTrue(isParked)
    stuck.cancel()
    lister.settle()
    clock.advance(.seconds(2))
    isParked = await disk.held.waitUntilParked()
    XCTAssertTrue(isParked, "no recovery")

    streams.change("a", in: "/s")
    lister.settle()
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    disk.held.releaseOne()
    isParked = await disk.held.waitUntilParked()
    XCTAssertTrue(isParked, "no listing followed")

    XCTAssertTrue(pane.window.makeFirstResponder(nil))
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    await Task { @MainActor in }.value
    lister.settle()
    clock.advance(.seconds(2))

    await until("the following listing still holds its helper") { helpers.ended >= ended + 2 }
    XCTAssertEqual(pane.names, ["s"], "the rows went")
  }

  /// Catches a watch that keeps ending its helper going on with nothing said, and a message with no
  /// way to try again.
  func testAWatchGivenUpSaysSoAndOffersAnotherTry() async throws {
    let pane = await open("/s")

    helpers.crash()
    await settle()
    XCTAssertEqual(disk.count("/s"), 2)
    XCTAssertEqual(streams.live, ["/s"])

    helpers.crash()
    await settle()

    XCTAssertEqual(disk.count("/s"), 2)
    XCTAssertEqual(helpers.started, 2)
    XCTAssertEqual(
      pane.view.message.stringValue,
      "\u{201C}/s\u{201D} could not be checked. The lookup helper kept stopping, so this folder "
        + "could not be watched or checked.")
    XCTAssertFalse(pane.view.problemRetry.isHidden)

    pane.view.problemRetry.performClick(nil)
    await settle()

    XCTAssertEqual(pane.names, ["s"])
    XCTAssertEqual(streams.live, ["/s"])
  }

  /// Catches a focus that gets around the wait for a helper started again, and a Try Again or Reload
  /// that is held by it.
  func testAReloadDuringAWaitStartsTheHelperAtOnceAndAFocusDoesNot() async throws {
    let pane = await open("/s")
    let tab = try XCTUnwrap(pane.applet.tabs.first)

    helpers.crash()
    await settle()
    helpers.crash()
    await settle()
    XCTAssertEqual(helpers.started, 2)

    tab.refreshForFocus()
    await Task { @MainActor in }.value
    lister.settle()
    XCTAssertEqual(helpers.started, 2, "a focus ended the wait")

    tab.reload()
    lister.settle()
    XCTAssertEqual(helpers.started, 3)

    await settle()
    XCTAssertEqual(pane.names, ["s"])
  }

  /// Catches a tab, shown or hidden, in the focused pane or another, that a helper's crash leaves
  /// unlisted or unwatched.
  func testEveryTabIsListedAndWatchedAgainAfterARealHelperDies() async throws {
    let folders = try [makeRealFolder(), makeRealFolder(), makeRealFolder()]
    let pool = liveLookupPool()
    let live = FolderLister(looking: pool)
    let first = await open(folders[0], lister: live)
    XCTAssertNotNil(
      first.applet.openTab(startingIn: .testing(folders[1]), for: nil, byGroupOwner: false))
    await first.applet.settle()
    _ = first.applet.selectTab(id: first.applet.publishedTabs.all[0].id)
    let second = await open(folders[2], lister: live)
    let tabs = first.applet.tabs + second.applet.tabs

    func shows(_ name: String, after change: () throws -> Void) async throws {
      let shown = tabs.map { tab in
        let expectation = expectation(description: "\(name) in \(tab.folder.path)")
        expectation.assertForOverFulfill = false
        let onChange = tab.onChange
        tab.onChange = { [weak tab] old in
          onChange?(old)

          if tab?.listing?.entries.contains(where: { $0.name == name }) == true {
            expectation.fulfill()
          }
        }

        return expectation
      }

      try change()
      await fulfillment(of: shown, timeout: 20)
    }

    func add(_ name: String) throws {
      for folder in folders {
        XCTAssertTrue(FileManager.default.createFile(atPath: folder + "/" + name, contents: nil))
      }
    }

    let helper = try XCTUnwrap(pool.helperProcessIDs.first)

    try await shows("after-the-crash") {
      XCTAssertEqual(kill(helper, SIGKILL), 0)
      try add("after-the-crash")
    }
    XCTAssertNotEqual(pool.helperProcessIDs, [helper])
    await settle()
    try await shows("watched-again") { try add("watched-again") }
  }
}

/// The folders of these tests. Each holds one file of its own name. `/stuck` never returns, and a
/// folder that is held waits the same way.
private final class Disk: Sendable {
  private struct State {
    var listed: [String] = []
    var held: Set<String> = []
  }

  private let state = Mutex(State())
  let stuck = ParkedRead()
  let held = ParkedRead()

  func count(_ path: String) -> Int { state.withLock { $0.listed.filter { $0 == path }.count } }

  func holds(_ path: String, _ holds: Bool) {
    state.withLock { state in
      if holds { state.held.insert(path) } else { state.held.remove(path) }
    }
  }

  func release() {
    stuck.release()
    held.release()
  }

  var list: FakeListing {
    { [self] path, _, report in
      let isHeld = state.withLock { state in
        state.listed.append(path)

        return state.held.contains(path)
      }

      report(.opened(realPath: path))

      if path == "/stuck" {
        stuck.park()
      } else if isHeld {
        held.park()
      }

      report(.entries([FolderEntry.file((path as NSString).lastPathComponent).looked]))

      return 0
    }
  }
}
