import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import StatusKit
import XCTest

@testable import TerminalApplet
@testable import TerminalSurface

private final class FocusableView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

/// A terminal tab starts its session once its directory is checked off the main thread. Every
/// blocking check here parks on a semaphore, so no test sleeps.
@MainActor
final class TerminalStartTests: XCTestCase {
  private var retained: [TerminalApplet] = []
  private var hosts: [RecordingHost] = []

  private func description(_ tabs: [TerminalDescription.Tab]) throws -> AppletDescription {
    try TerminalDescription(mode: .shell, tabs: tabs).appletDescription()
  }

  private func restored(
    _ tabs: [TerminalDescription.Tab], gate: DirectoryGate, engine: FakeEngine = FakeEngine()
  ) throws -> (TerminalApplet, FakeEngine, RecordingHost) {
    let host = RecordingHost()
    hosts.append(host)

    let applet = try TerminalApplet(
      engine: engine, restoring: description(tabs),
      directories: gate.resolver(home: "/synthetic/home"))
    applet.host = host
    retained.append(applet)
    return (applet, engine, host)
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

  // MARK: Off the main thread

  /// Catches a directory initializer, restore, or new tab that checks on the main thread. The check
  /// parks until the test opens it, and the test itself runs on the main actor, so a main-thread
  /// check would hang the wait for it. No session exists before the check answers.
  func testNoStartCheckRunsOnTheMainThread() async throws {
    let gate = DirectoryGate()
    let engine = FakeEngine()

    let (restoredApplet, _, _) = try restored(
      [.init(workingDirectory: "/synthetic/reported", startDirectory: "/synthetic/start")],
      gate: gate, engine: engine)

    let held = TerminalApplet(
      engine: engine, start: .held("/synthetic/held"),
      directories: gate.resolver(home: "/synthetic/home"))
    let program = try TerminalApplet(
      engine: engine, program: "htop", start: .held("/synthetic/held-program"),
      directories: gate.resolver(home: "/synthetic/home"))

    retained += [held, program]

    for applet in [restoredApplet, held, program] { applet.start(origin: .user) }

    for _ in 0..<3 {
      let parked = await gate.waitForCheck()
      XCTAssertTrue(parked, "a start never reached its check")
    }

    XCTAssertTrue(engine.sessions.isEmpty, "a session started before its check answered")

    held.openTab()

    gate.openAll()

    for applet in [restoredApplet, held, program] { await applet.settleStarts() }

    XCTAssertEqual(engine.sessions.count, 4)
    XCTAssertFalse(gate.checkedOnMainThread)
  }

  /// Catches a pane whose only tab waits for its folder and closes at once, which would leave a
  /// shell-less pane gone before the check answers.
  func testATabWaitingOnItsCheckCountsAsLive() async throws {
    let gate = DirectoryGate()
    let (applet, engine, host) = try restored([.init(workingDirectory: "/synthetic/a")], gate: gate)

    applet.start(origin: .user)

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    XCTAssertFalse(host.exited, "a pane whose tabs all wait closed")
    XCTAssertEqual(applet.tabCount, 1)

    gate.openAll()
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions.count, 1)
    XCTAssertFalse(host.exited)
  }

  // MARK: Late replies

  /// Catches a reply that starts a session for a tab or applet that closed meanwhile. The reply
  /// looks the tab up again by its ID.
  func testAReplyAfterTheTabOrTheAppletClosedStartsNoSession() async throws {
    let gate = DirectoryGate()

    let (applet, engine, _) = try restored(
      [.init(workingDirectory: "/synthetic/a"), .init(workingDirectory: "/synthetic/b")],
      gate: gate)

    applet.start(origin: .user)

    for _ in 0..<2 {
      let parked = await gate.waitForCheck()
      XCTAssertTrue(parked)
    }

    let closing = try XCTUnwrap(applet.tabs.first?.id)
    let result = await applet.closeTabs(ids: [closing])
    XCTAssertEqual(result, .closed)

    gate.openAll()
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions.count, 1, "the closed tab started a session")

    let secondGate = DirectoryGate()
    let (second, secondEngine, _) = try restored(
      [.init(workingDirectory: "/synthetic/c")], gate: secondGate)
    second.start(origin: .user)

    let parkedAgain = await secondGate.waitForCheck()
    XCTAssertTrue(parkedAgain)

    second.close()
    secondGate.openAll()
    await second.settleStarts()

    XCTAssertTrue(secondEngine.sessions.isEmpty, "a closed applet started a session")
  }

  /// Catches a reply that arrives after the Start in Home Folder press and starts a second shell.
  func testAReplyAfterStartInHomeStartsNoSecondSession() async throws {
    let gate = DirectoryGate()
    let (applet, engine, _) = try restored([.init(workingDirectory: "/synthetic/dead")], gate: gate)

    applet.start(origin: .user)

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    applet.pressStartInHome()

    XCTAssertEqual(engine.sessions.count, 1)
    XCTAssertEqual(engine.sessions[0].launch.workingDirectory.path, "/synthetic/home")

    gate.openAll()
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions.count, 1, "the late reply started a second session")
  }

  /// Catches a launch that passes libghostty no home, or one that passes the process's own. A
  /// directory that checked out, and a reported directory that was gone, both hand over the
  /// resolver's home as the fallback. The injected home differs from `HOME`, so a launch that read
  /// the environment would fail.
  func testEveryStartPassesTheResolversHomeAsItsFallback() async throws {
    let engine = FakeEngine()

    let applet = try TerminalApplet(
      engine: engine,
      restoring: description([
        .init(workingDirectory: "/synthetic/live"),
        .init(workingDirectory: "/synthetic/gone", startDirectory: "/synthetic/live"),
      ]), directories: .testing(home: "/synthetic/home", exists: { $0 == "/synthetic/live" }))
    retained.append(applet)

    applet.start(origin: .user)
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions.count, 2)

    for session in engine.sessions {
      XCTAssertEqual(session.launch.workingDirectory.path, "/synthetic/live")
      XCTAssertEqual(session.launch.fallbackDirectory.path, "/synthetic/home")
      XCTAssertNotEqual(session.launch.fallbackDirectory.path, NSHomeDirectory())
    }
  }

  /// Catches a Start in Home Folder press whose launch carries no fallback. Home is the directory
  /// and the fallback both, so a failed chdir has nowhere else to go but `/`.
  func testStartInHomePassesHomeAsTheFallbackToo() async throws {
    let gate = DirectoryGate(parking: { $0 == "/synthetic/dead" })
    let (applet, engine, _) = try restored([.init(workingDirectory: "/synthetic/dead")], gate: gate)

    applet.start(origin: .user)

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    applet.pressStartInHome()

    XCTAssertEqual(engine.sessions[0].launch.workingDirectory.path, "/synthetic/home")
    XCTAssertEqual(engine.sessions[0].launch.fallbackDirectory.path, "/synthetic/home")

    gate.openAll()
    await applet.settleStarts()
  }

  // MARK: What a waiting tab holds

  /// Catches a waiting tab that saves or reports a directory it never started in. While it waits it
  /// keeps what it was asked for. Once its shell starts, both are the directory the shell started in.
  func testAWaitingTabKeepsItsAskedDirectoryUntilItStarts() async throws {
    let gate = DirectoryGate(parking: { $0 == "/synthetic/dead" })

    let resolver = DirectoryResolver(
      exists: gate.check, home: "/synthetic/home")

    let engine = FakeEngine()
    let applet = try TerminalApplet(
      engine: engine,
      restoring: description([
        .init(workingDirectory: "/synthetic/dead", startDirectory: "/synthetic/start")
      ]), directories: resolver)
    retained.append(applet)

    applet.start(origin: .user)

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    XCTAssertEqual(applet.currentDirectory, "/synthetic/dead")

    let waiting = try TerminalDescription.decode(applet.describe())
    XCTAssertEqual(waiting.tabs[0].workingDirectory, "/synthetic/dead")
    XCTAssertEqual(waiting.tabs[0].startDirectory, "/synthetic/start")

    gate.openAll()
    await applet.settleStarts()

    XCTAssertEqual(applet.currentDirectory, "/synthetic/dead")

    let started = try TerminalDescription.decode(applet.describe())
    XCTAssertEqual(started.tabs[0].workingDirectory, "/synthetic/dead")
    XCTAssertEqual(started.tabs[0].startDirectory, "/synthetic/dead")
  }

  /// Catches a started tab that reports the directory it was asked for when the check fell back.
  /// The reported directory is gone, so the shell starts in the starting directory, and the tab
  /// reports and saves that one.
  func testAStartedTabReportsTheDirectoryItsShellStartedIn() async throws {
    let engine = FakeEngine()
    let applet = try TerminalApplet(
      engine: engine,
      restoring: description([
        .init(workingDirectory: "/synthetic/gone", startDirectory: "/synthetic/start")
      ]), directories: .testing(home: "/synthetic/home", exists: { $0 == "/synthetic/start" }))
    retained.append(applet)

    applet.start(origin: .user)
    await applet.settleStarts()

    XCTAssertEqual(applet.currentDirectory, "/synthetic/start")

    let saved = try TerminalDescription.decode(applet.describe())
    XCTAssertEqual(saved.tabs[0].workingDirectory, "/synthetic/start")
    XCTAssertEqual(saved.tabs[0].startDirectory, "/synthetic/start")
  }

  // MARK: Failures

  /// Catches a waiting tab whose session fails to start and stays on screen forever, or a pane that
  /// stays open with no tab. A failing tab goes, and the last one takes its pane through the exit
  /// path, as a shell that exited at once does.
  func testAWaitingTabWhoseSessionFailsIsRemovedAndTheLastEndsThePane() async throws {
    struct Refused: LocalizedError { var errorDescription: String? { "the shell is missing" } }

    let engine = FakeEngine()
    engine.failure = Refused()

    let (applet, _, host) = try restored(
      [.init(workingDirectory: "/synthetic/a"), .init(workingDirectory: "/synthetic/b")],
      gate: DirectoryGate(parking: { _ in false }), engine: engine)

    applet.start(origin: .user)
    await applet.settleStarts()

    XCTAssertTrue(host.exited, "the pane stayed open with no tab that could start")
    XCTAssertEqual(host.posts.map(\.level), [.warning, .warning])
    XCTAssertTrue(host.posts.allSatisfy { $0.text.hasPrefix("The terminal could not start") })
    XCTAssertTrue(applet.closedTabStamps.isEmpty, "a failed start recorded a closed tab")
  }

  // MARK: Focus

  /// Catches a late start that takes the keyboard from wherever the user went. The waiting view held
  /// the keyboard, so the shell takes it. Another view held it, so nothing moves.
  func testALateStartTakesTheKeyboardOnlyWhenTheWaitingViewHeldIt() async throws {
    let gate = DirectoryGate()
    let (applet, engine, _) = try restored([.init(workingDirectory: "/synthetic/a")], gate: gate)
    let window = window(holding: applet)

    applet.start(origin: .user)
    applet.focus()

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    XCTAssertTrue(window.firstResponder === applet.waitingView, "the waiting view took no keyboard")

    gate.openAll()
    await applet.settleStarts()

    XCTAssertTrue(window.firstResponder === engine.sessions[0].view)

    let otherGate = DirectoryGate()
    let (moved, movedEngine, _) = try restored(
      [.init(workingDirectory: "/synthetic/b")], gate: otherGate)
    let movedWindow = self.window(holding: moved)
    let elsewhere = FocusableView()

    movedWindow.contentView?.addSubview(elsewhere)
    moved.start(origin: .user)
    moved.focus()

    let movedParked = await otherGate.waitForCheck()
    XCTAssertTrue(movedParked)

    movedWindow.makeFirstResponder(elsewhere)
    otherGate.openAll()
    await moved.settleStarts()

    XCTAssertEqual(movedEngine.sessions.count, 1)
    XCTAssertTrue(
      movedWindow.firstResponder === elsewhere,
      "the late start pulled the keyboard from another view")
  }

  /// Catches a late start that takes the keyboard because AppKit happened to make the waiting view
  /// first responder when its window opened. Only the host's request counts. A restored window
  /// whose focus is on another pane keeps it.
  func testAWaitingViewThatAppKitFocusedOnItsOwnDoesNotLetTheShellTakeTheKeyboard() async throws {
    let gate = DirectoryGate()
    let (applet, engine, _) = try restored([.init(workingDirectory: "/synthetic/a")], gate: gate)
    let window = window(holding: applet)

    applet.start(origin: .user)

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    window.makeFirstResponder(applet.waitingView)
    gate.openAll()
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions.count, 1)
    XCTAssertFalse(
      window.firstResponder === engine.sessions[0].view,
      "the shell took the keyboard with no request from the host")
  }

  /// Catches a tab a program opened that takes the keyboard from a view outside its pane. The
  /// user's own New Tab takes it.
  func testAProgramsTabNeverPullsTheKeyboardFromOutsideItsPane() async throws {
    let engine = FakeEngine()
    let applet = TerminalApplet(engine: engine, directories: .testing())
    retained.append(applet)

    let window = window(holding: applet)
    let elsewhere = FocusableView()

    window.contentView?.addSubview(elsewhere)
    applet.start(origin: .user)
    window.makeFirstResponder(elsewhere)

    let grant = AppletCaller(grant: "connection 7")
    let opened = applet.openTab(startingIn: .testing("/synthetic/tab"), for: grant)

    XCTAssertNotNil(opened)
    XCTAssertFalse(
      window.firstResponder === engine.sessions[1].view, "a program's tab took the keyboard")

    applet.openTab(startingIn: .testing("/synthetic/tab"), for: nil)

    XCTAssertTrue(window.firstResponder === engine.sessions[2].view, "the user's tab took none")
  }

  /// Catches a New Tab that shows nothing while its directory is checked. The tab appears at once,
  /// is selected, names the folder it waits on, and holds the keyboard.
  func testTheUsersNewTabAppearsAtOnceAndHoldsTheKeyboardWhileItWaits() async throws {
    let gate = DirectoryGate(parking: { $0 == "/synthetic/dead" })
    let engine = FakeEngine()

    let applet = TerminalApplet(
      engine: engine, start: .resolved(.testing("/synthetic/home")),
      directories: DirectoryResolver(exists: gate.check, home: "/synthetic/home"))
    retained.append(applet)

    let window = window(holding: applet)

    applet.start(origin: .user)
    engine.sessions[0].onEvent?(.workingDirectoryChanged("/synthetic/dead"))
    applet.openTab()

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    XCTAssertEqual(applet.tabCount, 2)
    XCTAssertEqual(applet.selectedTabIndex, 1)
    XCTAssertFalse(applet.waitingView.isHidden)
    XCTAssertEqual(applet.waitingView.shownFolder, "/synthetic/dead")
    XCTAssertTrue(window.firstResponder === applet.waitingView)

    gate.openAll()
    await applet.settleStarts()

    XCTAssertTrue(applet.waitingView.isHidden)
    XCTAssertTrue(window.firstResponder === engine.sessions[1].view)
  }
}
