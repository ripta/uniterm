import AppKit
import AppletKit
import DirectoryTestSupport
import PaneModel
import XCTest

@testable import WindowKit

/// Reopen Closed over fake applets that keep closed-tab lists as a terminal does. The window owns
/// the stamps and the walk. The applets own their lists and report success or failure.
@MainActor
final class ReopenClosedTests: XCTestCase {
  private var fixtures: [UndoFixture] = []

  override func tearDown() async throws {
    for fixture in fixtures {
      fixture.cleanUp()
    }

    fixtures = []
  }

  private func makeFixture() throws -> UndoFixture {
    let fixture = try UndoFixture()
    fixtures.append(fixture)
    return fixture
  }

  private func id(_ value: UInt64) -> NodeID { NodeID(rawValue: value) }

  private func close(_ fixture: UndoFixture, pane: UInt64) {
    fixture.controller.paneArea.focus(id(pane))
    fixture.controller.dispatch(.close)
  }

  private func burnStamps(_ fixture: UndoFixture, _ count: Int) {
    for _ in 0..<count { _ = fixture.controller.issueCloseStamp() }
  }

  private func lastMessage(_ fixture: UndoFixture) -> String? {
    fixture.controller.statusCenter.history.last?.text
  }

  private func shrink(_ fixture: UndoFixture) throws {
    let window = try XCTUnwrap(fixture.controller.window)
    window.setContentSize(NSSize(width: 300, height: 640))
    window.contentView?.layoutSubtreeIfNeeded()
  }

  // MARK: Ordering

  /// Catches a walk that orders by pane or by applet instead of by close. Tab closes at stamps 3 and
  /// 6 sit in one pane, and a pane close sits at 4. The tab at 6 fails to reopen, so the same press
  /// reopens the pane at 4. The failed tab keeps its place, the tab at 3 is untouched, and one
  /// message names the failure and what reopened instead.
  func testAFailedNewestTabFallsBackToThePaneBetweenTwoTabs() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)
    fixture.made[0].tabCount = 4

    burnStamps(fixture, 2)
    close(fixture, pane: 1)
    close(fixture, pane: 2)
    burnStamps(fixture, 1)
    close(fixture, pane: 1)

    XCTAssertEqual(fixture.made[0].closedTabStamps, [6, 3])
    XCTAssertEqual(fixture.controller.ledger.entries.map(\.stamp), [4])

    fixture.made[0].failingReopens = [6]
    await fixture.controller.reopenClosed()

    XCTAssertEqual(fixture.recorder.restored.map(\.title), ["Fake 1"])
    XCTAssertTrue(fixture.controller.ledger.entries.isEmpty)
    XCTAssertEqual(fixture.made[0].closedTabStamps, [6, 3])
    XCTAssertTrue(fixture.made[0].reopened.isEmpty)
    XCTAssertEqual(
      lastMessage(fixture),
      "The tab \u{201C}Fake 0 tab 1\u{201D} could not be reopened: the session did not start. "
        + "Reopened the pane \u{201C}Fake 1\u{201D} instead.")
  }

  /// Catches an older pane that reopens past a failed newer close and takes the wrong entry with
  /// it. Panes 4 and 2 close at stamps 1 and 2, and a tab at 3 fails. The press reopens pane 2's
  /// entry and leaves pane 4's.
  func testReopeningAnOlderPanePastAFailedCloseRemovesOnlyThatEntry() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(3)
    fixture.made[0].tabCount = 2

    close(fixture, pane: 4)
    close(fixture, pane: 2)
    close(fixture, pane: 1)
    fixture.made[0].failingReopens = [3]

    await fixture.controller.reopenClosed()

    XCTAssertEqual(fixture.recorder.restored.map(\.title), ["Fake 1"])
    XCTAssertEqual(fixture.controller.ledger.entries.map(\.stamp), [1])
    XCTAssertEqual(fixture.made[0].closedTabStamps, [3])
  }

  /// Catches a pane that is too large to fit blocking the tab closed after it. Pane 2 closes, then
  /// the window shrinks, then a tab closes. The first press reopens the tab and leaves the pane
  /// with no message. The second press cannot fit the pane, keeps it, and says so.
  func testATabClosedAfterAnUnfittablePaneReopensAndThePaneStays() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)
    fixture.made[0].tabCount = 2
    close(fixture, pane: 2)
    close(fixture, pane: 1)
    try shrink(fixture)
    let messages = fixture.controller.statusCenter.history.count

    await fixture.controller.reopenClosed()

    XCTAssertEqual(fixture.made[0].reopened, [2])
    XCTAssertEqual(fixture.controller.ledger.entries.count, 1)
    XCTAssertEqual(fixture.controller.statusCenter.history.count, messages)

    await fixture.controller.reopenClosed()

    XCTAssertEqual(fixture.controller.paneIDs, [id(1)])
    XCTAssertEqual(fixture.controller.ledger.entries.count, 1)
    XCTAssertTrue(fixture.recorder.restored.isEmpty, "the applet was built before the fit check")
    XCTAssertEqual(
      lastMessage(fixture),
      "The pane \u{201C}Fake 1\u{201D} does not fit in the window. "
        + "Make the window larger, then try again. Nothing was reopened.")
  }

  /// Catches a failed tab that moves focus or selection, or eats its entry, when nothing else
  /// reopens. The message says nothing reopened, and the entry keeps its stamp.
  func testWhenEveryCloseFailsNothingChangesAndTheMessageSaysSo() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)
    fixture.made[0].tabCount = 3
    fixture.made[0].selectedTabIndex = 1
    fixture.controller.paneArea.focus(id(1))
    fixture.controller.dispatch(.close)
    fixture.made[0].failingReopens = [1]
    let tabs = fixture.made[0].publishedTabs.snapshot()

    await fixture.controller.reopenClosed()

    XCTAssertEqual(fixture.controller.focusedPane, id(1))
    XCTAssertEqual(fixture.made[0].publishedTabs.snapshot(), tabs)
    XCTAssertEqual(fixture.made[0].closedTabStamps, [1])
    XCTAssertEqual(
      lastMessage(fixture),
      "The tab \u{201C}Fake 0 tab 2\u{201D} could not be reopened: the session did not start. "
        + "Nothing was reopened.")
  }

  /// Catches a focused-pane rule. A tab closes in pane 1, then pane 2 closes, and pane 1 has focus.
  /// The newest close is the pane, so the first press brings it back. The tab is next.
  func testAPaneClosedAfterATabInAnotherPaneComesBackFirst() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)
    fixture.made[0].tabCount = 2
    close(fixture, pane: 1)
    close(fixture, pane: 2)
    XCTAssertEqual(fixture.controller.focusedPane, id(1))

    await fixture.controller.reopenClosed()

    XCTAssertEqual(fixture.controller.paneIDs.count, 2)
    XCTAssertTrue(fixture.made[0].reopened.isEmpty)

    await fixture.controller.reopenClosed()

    XCTAssertEqual(fixture.made[0].reopened, [1])
    XCTAssertEqual(fixture.controller.focusedPane, id(1))
  }

  /// Catches a pane undo that drops the pane's closed tabs. Tab B closes, then its pane. The first
  /// press brings the pane back, and the second brings the tab back into it and focuses it.
  func testTwoPressesBringBackAPaneAndThenItsClosedTab() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)
    fixture.made[1].tabCount = 2
    close(fixture, pane: 2)
    fixture.controller.dispatch(.close)
    XCTAssertEqual(fixture.controller.paneIDs, [id(1)])

    await fixture.controller.reopenClosed()

    let reopened = try XCTUnwrap(fixture.recorder.restored.first)
    XCTAssertEqual(reopened.closedTabStamps, [1])
    XCTAssertEqual(fixture.controller.paneIDs.count, 2)

    fixture.controller.paneArea.focus(id(1))
    await fixture.controller.reopenClosed()

    XCTAssertEqual(reopened.reopened, [1])
    XCTAssertEqual(fixture.controller.focusedPane, fixture.controller.paneIDs[1])
  }

  /// Catches a reopened pane whose old stamps are renumbered. The pane returns with a tab closed at
  /// stamp 1. A tab closed since in pane 1 has stamp 3 and comes first, then the carried one.
  func testACarriedStampSortsAgainstClosesMadeSince() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)
    fixture.made[0].tabCount = 2
    fixture.made[1].tabCount = 2
    close(fixture, pane: 2)
    fixture.controller.dispatch(.close)
    await fixture.controller.reopenClosed()
    let reopened = try XCTUnwrap(fixture.recorder.restored.first)

    close(fixture, pane: 1)
    XCTAssertEqual(fixture.made[0].closedTabStamps, [3])

    await fixture.controller.reopenClosed()
    XCTAssertEqual(fixture.made[0].reopened, [3])
    XCTAssertTrue(reopened.reopened.isEmpty)

    await fixture.controller.reopenClosed()
    XCTAssertEqual(reopened.reopened, [1])
  }

  // MARK: Layout

  /// Catches a closed-tab list that reaches the saved layout or counts as a layout change. A tab
  /// closes in the applet. The saved description holds no undo part, and the change alone does not
  /// ask for a save. A title change, which the payload holds, still does.
  func testTheClosedTabListIsNotPartOfTheSavedLayout() throws {
    let fixture = try makeFixture()
    var layoutChanges = 0
    fixture.controller.onLayoutChange = { layoutChanges += 1 }
    _ = fixture.controller.savedWindow()

    fixture.made[0].closedTabs = [FakeApplet.ClosedTab(stamp: 1, title: "t")]
    fixture.controller.appletDidChange(fixture.made[0])

    XCTAssertEqual(layoutChanges, 0)

    let saved = try XCTUnwrap(fixture.controller.savedWindow())

    guard case .pane(id: _, applet: let description, control: _) = saved.tree else {
      return XCTFail("not a pane")
    }

    XCTAssertNil(description.undoState)

    fixture.made[0].title = "Renamed"
    fixture.controller.appletDidChange(fixture.made[0])

    XCTAssertEqual(layoutChanges, 1)
  }

  // MARK: Command

  /// Catches a Reopen item that stays on with nothing to reopen, which would let the reserved key
  /// fall through to the view. The item is off with nothing closed and on after a pane closes. It
  /// holds Cmd-Shift-T in File under a fixed title.
  func testTheReopenItemFollowsWhetherAnythingIsClosed() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)
    let harness = MenuHarness(fixture.controller)
    let item = try XCTUnwrap(harness.item(.reopenClosed))

    XCTAssertEqual(item.title, "Reopen Closed Tab or Pane")
    XCTAssertEqual(item.menu?.title, "File")
    XCTAssertEqual(item.keyEquivalent, "t")
    XCTAssertEqual(item.keyEquivalentModifierMask, [.command, .shift])
    XCTAssertFalse(harness.validate(.reopenClosed))

    fixture.controller.dispatch(.close)

    XCTAssertTrue(harness.validate(.reopenClosed))
    XCTAssertEqual(item.title, "Reopen Closed Tab or Pane")

    fixture.controller.dispatch(.reopenClosed)
    await fixture.controller.reopening?.value

    XCTAssertEqual(fixture.controller.paneIDs.count, 2)
    XCTAssertFalse(harness.validate(.reopenClosed))
  }

  // MARK: Waiting on the folder

  /// Closes the first pane's tab at the next stamp, and asks for the folder to be resolved on reopen.
  private func closeTabAwaiting(
    _ fixture: UndoFixture, applet index: Int = 0, pane: UInt64 = 1,
    hint: DirectoryHint = DirectoryHint(reported: "/synthetic/slow")
  ) -> UInt64 {
    fixture.made[index].tabCount = max(fixture.made[index].tabCount, 3)
    close(fixture, pane: pane)

    let stamp = fixture.made[index].closedTabs[0].stamp
    fixture.made[index].closedTabHints[stamp] = hint
    return stamp
  }

  /// Catches a reopen that opens a tab before its folder is checked, or one that checks twice. The
  /// check runs off the main thread, the entry leaves the reopen list while it waits, a second press
  /// starts no second reopen, and the tab then reopens in the resolved folder with no second check.
  func testAReopenChecksTheFolderFirstAndHidesTheEntryWhileItWaits() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)

    let gate = DirectoryGate(parking: { $0 == "/synthetic/slow" })
    fixture.controller.directories = gate.resolver(home: "/synthetic/home")
    let stamp = closeTabAwaiting(fixture)

    let first = Task { await fixture.controller.reopenClosed() }

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked, "the reopen never reached its check")

    XCTAssertTrue(fixture.made[0].reopened.isEmpty, "a tab opened before its folder was checked")
    XCTAssertEqual(fixture.made[0].closedTabStamps, [], "the entry stayed in the reopen list")
    XCTAssertEqual(fixture.made[0].holdingReopens, [stamp])

    await fixture.controller.reopenClosed()

    XCTAssertTrue(fixture.made[0].reopened.isEmpty, "a second press reopened the held entry")
    XCTAssertEqual(gate.checkedPaths, ["/synthetic/slow"], "the folder was checked twice")

    gate.openAll()
    await first.value

    XCTAssertEqual(fixture.made[0].reopened, [stamp])
    XCTAssertEqual(fixture.made[0].reopenedDirectories[stamp]??.path, "/synthetic/slow")
    XCTAssertEqual(gate.checkedPaths, ["/synthetic/slow"], "the reopen checked the folder again")
    XCTAssertFalse(gate.checkedOnMainThread)
  }

  /// Catches a reopen of a folder that could not be checked that lands in home, or says nothing.
  func testAReopenOverAFolderThatCouldNotBeCheckedHandsTheReasonToTheApplet() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)

    let looks = HeldLooks()
    fixture.controller.directories = looks.resolver(home: "/synthetic/home")
    let stamp = closeTabAwaiting(fixture)

    let reopen = Task { await fixture.controller.reopenClosed() }

    await looks.waitForAsked(1)
    XCTAssertEqual(looks.asked.first?.asker, .terminal)
    looks.answer("/synthetic/slow", .unchecked("Why."))
    await reopen.value

    let hint = try XCTUnwrap(fixture.made[0].closedTabHints[stamp])

    XCTAssertEqual(
      fixture.made[0].reopenedFolders[stamp],
      .unchecked(hint, path: "/synthetic/slow", reason: "Why."))

    let said = try XCTUnwrap(fixture.controller.statusCenter.history.last?.text)
    XCTAssertTrue(said.contains("could not be checked. Why."), said)
  }

  /// Catches a pane that closes while a reopen waits on its folder, whose lookup goes on.
  func testClosingThePaneWithdrawsAWaitingReopen() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)

    let looks = HeldLooks()
    fixture.controller.directories = looks.resolver()
    _ = closeTabAwaiting(fixture)

    let reopen = Task { await fixture.controller.reopenClosed() }

    await looks.waitForAsked(1)
    fixture.controller.closePane(fixture.controller.focusedPane, appletEnded: false)

    await looks.waitForWithdrawn(1)
    await reopen.value
  }

  /// Catches a reopen that waits on a dead mount with nothing on screen. After a moment the status
  /// bar says the reopen waits for its folder, and a reopen that answers at once says nothing.
  func testASlowFolderPostsAWaitingMessageAndAFastOneDoesNot() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)

    let gate = DirectoryGate(parking: { $0 == "/synthetic/slow" })
    fixture.controller.directories = gate.resolver(home: "/synthetic/home")

    let (graceStream, grace) = AsyncStream<Void>.makeStream()
    fixture.controller.reopenGrace = {
      var iterator = graceStream.makeAsyncIterator()
      _ = await iterator.next()
    }

    let stamp = closeTabAwaiting(fixture)
    fixture.made[0].closedTabs[0] = .init(stamp: stamp, title: "evil\u{1B}[31m name")

    let call = Task { await fixture.controller.reopenClosed() }
    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    grace.yield()

    for _ in 0..<100 where lastMessage(fixture)?.contains("waits for its folder") != true {
      await Task.yield()
    }

    let message = try XCTUnwrap(lastMessage(fixture))
    XCTAssertTrue(message.contains("waits for its folder"), message)
    XCTAssertFalse(message.contains("\u{1B}"))

    gate.openAll()
    await call.value

    let quiet = try makeFixture()
    quiet.openPanes(2)
    quiet.controller.reopenGrace = { try? await Task.sleep(for: .seconds(3600)) }
    _ = closeTabAwaiting(quiet, hint: DirectoryHint(reported: "/synthetic/fast"))
    let before = quiet.controller.statusCenter.history.count

    await quiet.controller.reopenClosed()

    XCTAssertEqual(quiet.made[0].reopened.count, 1)
    XCTAssertEqual(quiet.controller.statusCenter.history.count, before)
  }

  /// Catches a failed reopen that loses its entry or stops the walk. The newer close fails after its
  /// folder answers. It keeps its place in the list, and the walk goes on to the next older one.
  func testAFailedReopenKeepsItsEntryAndTheWalkGoesOn() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)
    fixture.controller.directories = .testing(home: "/synthetic/home")

    let older = closeTabAwaiting(fixture, hint: DirectoryHint(reported: "/synthetic/older"))
    let newer = closeTabAwaiting(fixture, hint: DirectoryHint(reported: "/synthetic/newer"))
    fixture.made[0].failingReopens = [newer]

    await fixture.controller.reopenClosed()

    XCTAssertEqual(fixture.made[0].reopened, [older])
    XCTAssertEqual(fixture.made[0].closedTabStamps, [newer], "the failed entry left the list")
    XCTAssertTrue(fixture.made[0].holdingReopens.isEmpty)
    XCTAssertTrue(lastMessage(fixture)?.contains("could not be reopened") == true)
  }

  /// Catches a reopen that takes the selection and the keyboard from a pane the user moved to while
  /// the folder was checked. With the focus where it was at the press, the tab is selected and its
  /// pane is focused. With the focus elsewhere, the tab comes back and neither moves.
  func testAWaitedReopenTakesFocusAndSelectionOnlyWhenFocusDidNotMove() async throws {
    for moves in [false, true] {
      let fixture = try makeFixture()
      fixture.openPanes(3)

      let gate = DirectoryGate(parking: { $0 == "/synthetic/slow" })
      fixture.controller.directories = gate.resolver(home: "/synthetic/home")
      let stamp = closeTabAwaiting(fixture)

      fixture.controller.paneArea.focus(id(2))
      let call = Task { await fixture.controller.reopenClosed() }

      let parked = await gate.waitForCheck()
      XCTAssertTrue(parked)

      let third = fixture.controller.paneIDs[2]

      if moves {
        fixture.controller.paneArea.focus(third)
        XCTAssertEqual(fixture.controller.focusedPane, third, "the user's move did not land")
      }

      gate.openAll()
      await call.value

      XCTAssertEqual(fixture.made[0].reopenedSelection[stamp], !moves, "moved: \(moves)")
      XCTAssertEqual(fixture.controller.focusedPane, moves ? third : id(1), "moved: \(moves)")
    }
  }

  /// Catches a reopen that finishes into a pane that closed during the check. The hold ends, nothing
  /// reopens, and the walk stops.
  func testAReopenIntoAPaneThatClosedMeanwhileEndsTheHold() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)

    let gate = DirectoryGate(parking: { $0 == "/synthetic/slow" })
    fixture.controller.directories = gate.resolver(home: "/synthetic/home")
    let stamp = closeTabAwaiting(fixture, applet: 1, pane: 2)

    let call = Task { await fixture.controller.reopenClosed() }
    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    fixture.controller.paneArea.focus(id(2))
    fixture.made[1].tabCount = 1
    fixture.controller.closePane(id(2), appletEnded: true)

    gate.openAll()
    await call.value

    XCTAssertTrue(fixture.made[1].reopened.isEmpty)
    XCTAssertEqual(fixture.made[1].endedReopens, [stamp])
  }

  /// Catches a walk that works from the list it took at the press. After the folder answers the
  /// closes are collected again, so a close made while the check waited is seen, and an older close
  /// is reached when the held one fails.
  func testTheWalkCollectsTheClosesAgainAfterTheCheckAnswers() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)

    let gate = DirectoryGate(parking: { $0 == "/synthetic/slow" })
    fixture.controller.directories = gate.resolver(home: "/synthetic/home")

    let older = closeTabAwaiting(fixture, hint: DirectoryHint(reported: "/synthetic/fast"))
    let newer = closeTabAwaiting(fixture)
    fixture.made[0].failingReopens = [newer]

    let call = Task { await fixture.controller.reopenClosed() }
    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    gate.openAll()
    await call.value

    XCTAssertEqual(fixture.made[0].reopened, [older], "the walk never reached the older close")
    XCTAssertEqual(fixture.made[0].closedTabStamps, [newer])
  }

  /// Catches a walk that stops because its pane went away during a check and drops the failure an
  /// earlier tab already collected. The newer tab fails, the older tab's folder waits, and its pane
  /// closes. The message still names the failed tab.
  func testAnEarlierFailureIsPostedWhenALaterCheckEndsTheWalk() async throws {
    let fixture = try makeFixture()
    fixture.openPanes(2)

    let gate = DirectoryGate(parking: { $0 == "/synthetic/slow" })
    fixture.controller.directories = gate.resolver(home: "/synthetic/home")

    _ = closeTabAwaiting(fixture, applet: 1, pane: 2)
    let newer = closeTabAwaiting(
      fixture, applet: 1, pane: 2, hint: DirectoryHint(reported: "/synthetic/fast"))
    fixture.made[1].failingReopens = [newer]

    let call = Task { await fixture.controller.reopenClosed() }
    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    fixture.controller.paneArea.focus(id(2))
    fixture.made[1].tabCount = 1
    fixture.controller.closePane(id(2), appletEnded: true)

    gate.openAll()
    await call.value

    let message = try XCTUnwrap(lastMessage(fixture))
    XCTAssertTrue(message.contains("could not be reopened"), message)
  }
}
