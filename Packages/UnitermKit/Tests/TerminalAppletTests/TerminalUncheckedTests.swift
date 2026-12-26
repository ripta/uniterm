import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import XCTest

@testable import TerminalApplet
@testable import TerminalSurface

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

    applet.start(origin: .user)
    applet.focus()
    await looks.waitForAsked(1)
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
