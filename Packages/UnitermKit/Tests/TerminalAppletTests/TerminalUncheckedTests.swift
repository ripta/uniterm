import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import PaneModel
import XCTest

@testable import TerminalApplet
@testable import TerminalSurface
@testable import WindowKit

/// A terminal whose folder could not be checked keeps waiting, says why, and offers Try Again. It
/// never starts a shell somewhere else by itself.
///
/// Every lookup here waits for the test's answer, so no test sleeps.
@MainActor
final class TerminalUncheckedTests: XCTestCase {
  private var retained: [TerminalApplet] = []
  private var hosts: [RecordingHost] = []
  private let looks = HeldLooks()
  private let engine = FakeEngine()

  private func restored(_ tabs: [TerminalDescription.Tab]) throws -> TerminalApplet {
    let host = RecordingHost()
    hosts.append(host)

    let applet = try TerminalApplet(
      engine: engine,
      restoring: TerminalDescription(mode: .shell, tabs: tabs).appletDescription(),
      directories: looks.resolver(home: "/synthetic/home"))
    applet.host = host
    retained.append(applet)

    return applet
  }

  private func window(holding applet: TerminalApplet) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))

    window.contentView = root
    root.addSubview(applet.view)
    applet.view.frame = root.bounds
    addTeardownBlock { @MainActor in window.close() }

    return window
  }

  /// A started pane whose one tab could not be checked, with the keyboard.
  private func unchecked(_ path: String = "/dead/share") async throws -> (TerminalApplet, NSWindow)
  {
    let applet = try restored([.init(workingDirectory: path, startDirectory: "/synthetic/start")])
    let window = window(holding: applet)
    let asked = looks.asked.count

    applet.start(origin: .user)
    applet.focus()
    await looks.waitForAsked(asked + 1)
    looks.answer(path, .unchecked("The drive is not answering."))
    await applet.settleStarts()

    return (applet, window)
  }

  /// Catches a shell that starts in the next folder of the hint or in home, a pane that does not say
  /// why it waits, and a saved tab that loses the folder it asked for.
  func testAFolderThatCouldNotBeCheckedStartsNoShellAndSaysWhy() async throws {
    let (applet, window) = try await unchecked()

    XCTAssertEqual(engine.sessions.count, 0)
    XCTAssertEqual(looks.asked.map(\.path), ["/dead/share"])
    XCTAssertFalse(applet.waitingView.isHidden)
    XCTAssertEqual(applet.waitingView.shownHeading, DirectoryWaitingView.failedHeading)
    XCTAssertEqual(applet.waitingView.shownFolder, "/dead/share")
    XCTAssertEqual(applet.waitingView.failure, "The drive is not answering.")
    XCTAssertTrue(applet.canTryAgain)
    XCTAssertTrue(window.firstResponder === applet.waitingView)

    let saved = try TerminalDescription.decode(applet.describe())
    XCTAssertEqual(saved.tabs[0].workingDirectory, "/dead/share")
    XCTAssertEqual(saved.tabs[0].startDirectory, "/synthetic/start")
  }

  /// Catches a terminal's check that asks as anyone else, which would give up its places on a drive.
  func testATerminalsCheckAsksAsATerminalAndKeepsTheRestartWait() async throws {
    _ = try await unchecked()

    XCTAssertEqual(looks.asked, [FolderQuestion(path: "/dead/share", asker: .terminal)])
  }

  /// Catches a Try Again that keeps to the wait before a new helper, shows the old failure while it
  /// waits, or starts no shell once the folder answers.
  func testTryAgainSkipsTheRestartWaitAndStartsTheShell() async throws {
    let (applet, window) = try await unchecked()

    applet.tryAgain()
    await looks.waitForAsked(2)

    XCTAssertEqual(looks.asked.last?.skipsRestartWait, true)
    XCTAssertNil(applet.waitingView.failure)
    XCTAssertFalse(applet.canTryAgain)

    looks.answer("/dead/share", .folder)
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions.map(\.launch.workingDirectory.path), ["/dead/share"])
    XCTAssertTrue(applet.waitingView.isHidden)
    XCTAssertTrue(window.firstResponder === engine.sessions[0].view)
  }

  /// Catches a focus that does not check again, one that skips the wait before a new helper, and one
  /// that stacks a second check on the first.
  func testGainingTheKeyboardChecksAgainWithoutSkippingTheRestartWait() async throws {
    let (applet, _) = try await unchecked()

    applet.focus()
    applet.focus()
    await looks.waitForAsked(2)

    XCTAssertEqual(looks.asked.count, 2)
    XCTAssertEqual(looks.asked.last?.skipsRestartWait, false)
    XCTAssertEqual(
      applet.waitingView.failure, "The drive is not answering.", "the reason stays while it checks")

    looks.answer("/dead/share", .unchecked("Still dead."))
    await applet.settleStarts()

    XCTAssertEqual(applet.waitingView.failure, "Still dead.")
    XCTAssertEqual(looks.asked.count, 2, "the failure itself started another check")
  }

  /// Catches a tab whose folder turns out to be gone, which falls back as it does at a first check.
  func testAFolderFoundGoneOnTryAgainFallsBackByTheHint() async throws {
    let (applet, _) = try await unchecked()

    applet.tryAgain()
    await looks.waitForAsked(2)
    looks.answer("/dead/share", .notFolder)
    await looks.waitForAsked(3)
    looks.answer("/synthetic/start", .folder)
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions.map(\.launch.workingDirectory.path), ["/synthetic/start"])
  }

  func testStartInHomeStartsTheShellInHome() async throws {
    let (applet, _) = try await unchecked()

    applet.pressStartInHome()

    XCTAssertEqual(engine.sessions.map(\.launch.workingDirectory.path), ["/synthetic/home"])
    XCTAssertFalse(applet.canTryAgain)
  }

  /// Catches a pane the user is not in that VoiceOver reads over, and one it never reads.
  func testTheReasonIsAnnouncedOnceToTheUserInThePane() async throws {
    let applet = try restored([.init(workingDirectory: "/dead/share")])
    let window = window(holding: applet)
    var said: [String] = []

    applet.postAnnouncement = { said.append($0) }
    applet.start(origin: .user)
    applet.focus()
    await looks.waitForAsked(1)
    looks.answer("/dead/share", .unchecked("Why."))
    await applet.settleStarts()
    applet.focus()
    await looks.waitForAsked(2)
    looks.answer("/dead/share", .unchecked("Why."))
    await applet.settleStarts()

    XCTAssertEqual(said, ["This folder could not be checked. /dead/share. Why."])
    withExtendedLifetime(window) {}
  }

  /// Catches a check that uniterm makes by itself and that starts a shell in home, such as after a
  /// drive was unmounted, when the user pressed nothing.
  func testAFocusCheckThatFindsNoFolderStartsNoShell() async throws {
    let (applet, window) = try await unchecked()

    applet.focus()
    await looks.waitForAsked(2)
    looks.answer("/dead/share", .notFolder)
    await looks.waitForAsked(3)
    looks.answer("/synthetic/start", .notFolder)
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions.count, 0, "a shell started by itself")
    XCTAssertEqual(applet.waitingView.shownHeading, "This folder is gone")
    XCTAssertEqual(applet.waitingView.shownFolder, "/dead/share")
    XCTAssertTrue(applet.canTryAgain)
    XCTAssertFalse(applet.waitingView.isHidden)
    XCTAssertTrue(window.firstResponder === applet.waitingView)
  }

  /// Catches a focus that a program moves back and forth and that starts a check each time. Try
  /// Again starts the count over.
  func testChecksFromFocusAreSpacedByGrowingWaits() async throws {
    var time = SuspendingClock.now
    let (applet, _) = try await unchecked()
    applet.now = { time }

    func focus(checking: Bool, _ message: String) async {
      let asked = looks.asked.count
      applet.focus()

      XCTAssertEqual(applet.checksOut, checking ? 1 : 0, message)

      guard applet.checksOut == 1 else { return }

      await looks.waitForAsked(asked + 1)
      looks.answer("/dead/share", .unchecked("Why."))
      await applet.settleStarts()
    }

    await focus(checking: true, "the first focus did not check")
    await focus(checking: false, "a second check started at once")

    time += .seconds(1)
    await focus(checking: true, "no check after 1 second")

    time += .seconds(1)
    await focus(checking: false, "the wait did not grow")

    time += .seconds(1)
    await focus(checking: true, "no check after 2 seconds")

    for _ in 0..<6 {
      time += .seconds(8)
      await focus(checking: true, "the wait grew past 8 seconds")
    }

    let asked = looks.asked.count
    applet.tryAgain()
    await looks.waitForAsked(asked + 1)
    looks.answer("/dead/share", .unchecked("Why."))
    await applet.settleStarts()

    await focus(checking: true, "Try Again did not start the count over")
  }

  /// Catches a failure that is taken for read while the user was elsewhere, and so never read.
  func testAFailureInAPaneWithoutTheKeyboardIsReadWhenItGetsIt() async throws {
    for click in [false, true] {
      let applet = try restored([.init(workingDirectory: "/dead/\(click)")])
      let window = window(holding: applet)
      var said: [String] = []
      let asked = looks.asked.count

      applet.postAnnouncement = { said.append($0) }
      applet.start(origin: .user)
      await looks.waitForAsked(asked + 1)
      looks.answer("/dead/\(click)", .unchecked("Why."))
      await applet.settleStarts()

      XCTAssertEqual(said, [], "read to a user who is elsewhere")

      if click {
        XCTAssertTrue(window.makeFirstResponder(applet.waitingView))
      } else {
        applet.focus()
      }

      XCTAssertEqual(said, ["This folder could not be checked. /dead/\(click). Why."])
      applet.close()
    }
  }

  /// A click as the window delivers it: the view under the pointer takes the keyboard when it
  /// accepts it, and then gets the press, which travels up to the pane's frame.
  private func click(_ point: NSPoint, in window: NSWindow) throws {
    let content = try XCTUnwrap(window.contentView)
    let hit = try XCTUnwrap(content.hitTest(content.superview?.convert(point, from: nil) ?? point))

    if hit.acceptsFirstResponder { XCTAssertTrue(window.makeFirstResponder(hit)) }

    hit.mouseDown(
      with: try XCTUnwrap(
        NSEvent.mouseEvent(
          with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: 1)))
  }

  /// Catches a click on the blank part of the waiting view that takes the keyboard with no new
  /// check, since the view has it before the pane's frame sees the press. A shell that the check
  /// starts takes the keyboard from the view the user clicked.
  func testAClickOnTheBlankPartOfTheWaitingViewChecksAgain() async throws {
    let applet = try restored([.init(workingDirectory: "/dead/share")])
    let frame = PaneFrameView(
      paneID: NodeID(rawValue: 1), applet: applet,
      frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(frame)
    addTeardownBlock { @MainActor in window.close() }

    applet.start(origin: .user)
    await looks.waitForAsked(1)
    looks.answer("/dead/share", .unchecked("Why."))
    await applet.settleStarts()
    window.contentView?.layoutSubtreeIfNeeded()

    let blank = applet.waitingView.convert(NSPoint(x: 8, y: 8), to: nil)
    try click(blank, in: window)

    XCTAssertTrue(window.firstResponder === applet.waitingView)
    XCTAssertEqual(applet.checksOut, 1, "the click did not check")
    guard applet.checksOut == 1 else { return }

    await looks.waitForAsked(2)
    XCTAssertEqual(looks.asked.last?.skipsRestartWait, false)
    looks.answer("/dead/share", .folder)
    await applet.settleStarts()

    XCTAssertTrue(window.firstResponder === engine.sessions.first?.view)
  }

  /// The waits between checks, held until a test ends them.
  @MainActor
  private final class HeldPauses {
    private(set) var asked: [Duration] = []
    private(set) var dropped = 0
    private var held: [AsyncStream<Void>.Continuation] = []

    func pause(_ wait: Duration) async throws {
      let (stream, end) = AsyncStream<Void>.makeStream()

      asked.append(wait)
      held.append(end)

      for await _ in stream {}

      if Task.isCancelled { dropped += 1 }

      try Task.checkCancellation()
    }

    func endAll() {
      for end in held { end.finish() }

      held = []
    }
  }

  private func settle(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() { await Task.yield() }
  }

  /// Catches a check that falls inside the spacing and is dropped, while the user stays in the
  /// pane, and one that stacks a second wait on the first.
  func testAFocusInsideTheWaitChecksOnceWhenTheWaitEnds() async throws {
    var time = SuspendingClock.now
    let (applet, window) = try await unchecked()
    let pauses = HeldPauses()
    applet.now = { time }
    applet.pause = { try await pauses.pause($0) }

    applet.focus()
    await looks.waitForAsked(2)
    looks.answer("/dead/share", .unchecked("Why."))
    await applet.settleStarts()

    time += .milliseconds(400)
    applet.focus()
    applet.focus()
    await settle { !pauses.asked.isEmpty }

    XCTAssertEqual(pauses.asked, [.milliseconds(600)])
    XCTAssertEqual(looks.asked.count, 2, "a check ran inside the wait")

    time += .milliseconds(600)
    pauses.endAll()
    await settle { applet.checksOut == 1 }

    XCTAssertEqual(applet.checksOut, 1, "no check at the end of the wait")
    guard applet.checksOut == 1 else { return }

    await looks.waitForAsked(3)
    XCTAssertEqual(looks.asked.last?.skipsRestartWait, false)
    looks.answer("/dead/share", .unchecked("Why."))
    await applet.settleStarts()

    XCTAssertEqual(pauses.asked.count, 1, "the answer asked for another wait")
    withExtendedLifetime(window) {}
  }

  /// Catches a wait that still checks once the pane lost the keyboard, or once the user's own Try
  /// Again took its place.
  func testTheWaitingCheckIsDroppedWhenThePaneLosesTheKeyboard() async throws {
    for byTryAgain in [false, true] {
      let time = SuspendingClock.now
      let (applet, window) = try await unchecked("/dead/\(byTryAgain)")
      let pauses = HeldPauses()
      let asked = looks.asked.count
      applet.now = { time }
      applet.pause = { try await pauses.pause($0) }

      applet.focus()
      await looks.waitForAsked(asked + 1)
      looks.answer("/dead/\(byTryAgain)", .unchecked("Why."))
      await applet.settleStarts()
      applet.focus()
      await settle { !pauses.asked.isEmpty }

      if byTryAgain {
        applet.tryAgain()
        await looks.waitForAsked(asked + 2)
        looks.answer("/dead/\(byTryAgain)", .unchecked("Why."))
        await applet.settleStarts()
      } else {
        XCTAssertTrue(window.makeFirstResponder(nil))
      }

      await settle { pauses.dropped == 1 }

      XCTAssertEqual(pauses.asked.count, 1)
      XCTAssertEqual(pauses.dropped, 1, "the wait was not dropped")

      pauses.endAll()
      await applet.settleStarts()

      XCTAssertEqual(applet.checksOut, 0)
      applet.close()
    }
  }

  // MARK: Programs

  private func restoredProgram() throws -> (TerminalApplet, NSWindow) {
    let host = RecordingHost()
    hosts.append(host)

    let applet = try TerminalApplet(
      engine: engine,
      restoring: TerminalDescription(
        mode: .program, command: "make deploy", tabs: [.init(workingDirectory: "/dead/share")]
      ).appletDescription(),
      directories: looks.resolver(home: "/synthetic/home"))
    applet.host = host
    retained.append(applet)

    return (applet, window(holding: applet))
  }

  /// Catches a restored program that runs because a check nobody asked for found its folder. The
  /// user asked for it once, and that check failed.
  func testAnAutomaticCheckNeverStartsAProgram() async throws {
    let (applet, window) = try restoredProgram()
    var said: [String] = []

    applet.postAnnouncement = { said.append($0) }
    applet.start(origin: .user)
    applet.runPendingProgram()
    await looks.waitForAsked(1)
    looks.answer("/dead/share", .unchecked("Why."))
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions.count, 0)

    applet.focus()
    await looks.waitForAsked(2)
    looks.answer("/dead/share", .folder)
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions.count, 0, "the program ran by itself")
    XCTAssertFalse(applet.waitingView.isHidden)
    XCTAssertEqual(applet.waitingView.shownHeading, "This folder answers again")
    XCTAssertEqual(applet.waitingView.failure, "Choose Try Again to run the program.")
    XCTAssertTrue(applet.canTryAgain)
    XCTAssertTrue(window.firstResponder === applet.waitingView)
    XCTAssertEqual(
      said.last,
      "This folder answers again. /dead/share. Choose Try Again to run the program.")

    applet.tryAgain()
    await looks.waitForAsked(3)
    looks.answer("/dead/share", .folder)
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions.map(\.launch.workingDirectory.path), ["/dead/share"])
  }

  /// Catches the same for the check that runs at the end of a wait.
  func testTheCheckAtTheEndOfAWaitNeverStartsAProgram() async throws {
    var time = SuspendingClock.now
    let (applet, window) = try restoredProgram()
    let pauses = HeldPauses()
    applet.now = { time }
    applet.pause = { try await pauses.pause($0) }

    applet.start(origin: .user)
    applet.runPendingProgram()
    await looks.waitForAsked(1)
    looks.answer("/dead/share", .unchecked("Why."))
    await applet.settleStarts()

    applet.focus()
    await looks.waitForAsked(2)
    looks.answer("/dead/share", .unchecked("Why."))
    await applet.settleStarts()

    applet.focus()
    await settle { !pauses.asked.isEmpty }
    time += .seconds(1)
    pauses.endAll()
    await settle { applet.checksOut == 1 }
    await looks.waitForAsked(3)
    looks.answer("/dead/share", .folder)
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions.count, 0, "the program ran by itself")
    withExtendedLifetime(window) {}
  }

  // MARK: Withdrawal

  private func waiting(_ paths: [String]) async throws -> TerminalApplet {
    let applet = try restored(paths.map { .init(workingDirectory: $0) })
    applet.start(origin: .user)
    await looks.waitForAsked(paths.count)

    return applet
  }

  func testClosingAWaitingTabWithdrawsItsCheck() async throws {
    let applet = try await waiting(["/dead/a", "/dead/b"])

    _ = await applet.closeCurrentTab()
    await looks.waitForWithdrawn(1)

    XCTAssertEqual(looks.withdrawn.count, 1)
  }

  func testClosingThePaneWithdrawsEveryCheck() async throws {
    let applet = try await waiting(["/dead/a", "/dead/b"])

    applet.close()
    await looks.waitForWithdrawn(2)

    XCTAssertEqual(looks.withdrawn.sorted(), ["/dead/a", "/dead/b"])
  }

  func testStartInHomeWithdrawsTheCheck() async throws {
    let applet = try await waiting(["/dead/a"])

    applet.pressStartInHome()
    await looks.waitForWithdrawn(1)

    XCTAssertEqual(engine.sessions.map(\.launch.workingDirectory.path), ["/synthetic/home"])
  }

  // MARK: Reopen

  /// Catches a reopened tab whose folder could not be checked that starts in home, or loses the
  /// output it closed with, also when it is closed again before it starts.
  func testAReopenedTabWhoseFolderCouldNotBeCheckedWaitsAndKeepsItsOutput() async throws {
    let applet = try restored([
      .init(workingDirectory: "/synthetic/a"), .init(workingDirectory: "/synthetic/b"),
    ])
    applet.start(origin: .user)
    await looks.waitForAsked(2)
    looks.answer("/synthetic/a", .folder)
    looks.answer("/synthetic/b", .folder)
    await applet.settleStarts()

    engine.sessions[0].scrollback = "seen\n"
    engine.sessions[1].scrollback = "seen\n"
    _ = await applet.closeCurrentTab()

    for _ in 0..<2 {
      let stamp = try XCTUnwrap(applet.closedTabStamps.first)

      guard case .directory(_, let hint) = applet.beginReopen(stamp: stamp) else {
        return XCTFail("a terminal's tab reopens in a folder")
      }

      let result = applet.reopenTab(
        stamp: stamp, startingIn: .unchecked(hint, path: "/synthetic/a", reason: "Why."),
        select: true)

      guard case .reopened = result else { return XCTFail("the tab did not reopen") }

      XCTAssertEqual(engine.sessions.count, 2, "a shell started")
      XCTAssertEqual(applet.waitingView.failure, "Why.")
      XCTAssertEqual(applet.tabs[applet.selectedTabIndex].pendingReplay?.text, "seen\n")

      _ = await applet.closeCurrentTab()
    }
  }
}
