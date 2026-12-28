import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import FileWatching
import FileWatchingTestSupport
import SourceTestSupport
import XCTest

@testable import TextViewerApplet

/// What a page does about a watch that cannot be set up, one that is given up, and one that uniterm
/// ended. A written looking answers for the watch, while the file is read from disk.
@MainActor
final class TextWatchTests: XCTestCase {
  private let looking = ScriptedFileLooking()
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("uniterm-text-watch-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let made: URL = folder
    addTeardownBlock { try? FileManager.default.removeItem(at: made) }
  }

  private func opened(_ host: RecordingHost) async throws -> (TextViewerApplet, URL) {
    let file = folder.appendingPathComponent("a.md", isDirectory: false)

    try Data("one\n".utf8).write(to: file)

    var lookups = SourceLookups.testing()
    lookups.watching = looking

    let applet = TextViewerApplet(
      startDirectory: folder.path, settings: Harness.settings(),
      directories: DirectoryResolver.testing(), sources: SourceResolver(lookups: lookups))

    applet.watchPolicy = Harness.silentWatch
    applet.host = host
    addTeardownBlock { @MainActor in applet.close() }
    try applet.replaceSource(with: file, startDirectory: folder.path)

    let shown = await Harness.settled(applet)

    XCTAssertTrue(shown)

    return (applet, file)
  }

  /// Gives the pane the keyboard, in a window that counts as the key one.
  private func giveKeyboard(to applet: TextViewerApplet) async {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    addTeardownBlock { @MainActor in window.close() }

    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
    applet.container.windowIsKey = { _ in true }
    applet.view.addSubview(field)
    window.contentView?.addSubview(applet.view)
    window.makeFirstResponder(field)
    await applet.container.pendingKeyboardCheck?.value
  }

  /// A pane with `a.md` shown and `b.md` hidden, both watched.
  private func twoTabs() async throws -> (TextViewerApplet, a: URL, b: URL) {
    let (applet, a) = try await opened(RecordingHost())
    let b = folder.appendingPathComponent("b.md", isDirectory: false)

    try Data("two\n".utf8).write(to: b)
    applet.addTab(opening: SourceFile(b), startDirectory: folder.path, for: nil)

    let watching = await watched(b.path, 1)
    XCTAssertTrue(watching)

    applet.select(applet.tabs[0])
    await settleWatches(applet)

    return (applet, a, b)
  }

  private func settleWatches(_ applet: TextViewerApplet) async {
    for tab in applet.tabs { await tab.watcher?.settle() }
  }

  private func end(_ path: URL, in applet: TextViewerApplet) async {
    looking.send(.lost(.ended), from: path.path)
    await settleWatches(applet)
  }

  /// Catches a hidden tab that recovers by itself and holds its drive's helper, and a selection
  /// that does not bring its watch back.
  func testOnlyTheShownTabRecoversByItself() async throws {
    let (applet, a, b) = try await twoTabs()

    await giveKeyboard(to: applet)
    await end(b, in: applet)

    XCTAssertEqual(looking.watched(b.path), 1)

    await end(a, in: applet)

    XCTAssertEqual(looking.watched(a.path), 2)

    applet.select(applet.tabs[1])
    await settleWatches(applet)

    XCTAssertEqual(looking.watched(b.path), 2)
  }

  /// Catches an arrival at the pane that brings back the watch of a tab nobody sees.
  func testTheKeyboardBringsBackTheShownTabsWatchAlone() async throws {
    let (applet, a, b) = try await twoTabs()

    await end(a, in: applet)
    await end(b, in: applet)
    await giveKeyboard(to: applet)
    await settleWatches(applet)

    XCTAssertEqual(looking.watched(a.path), 2)
    XCTAssertEqual(looking.watched(b.path), 1)
  }

  /// Catches a window that only comes back on screen and brings back a watch, with no user there
  /// and no pace.
  func testAWindowThatComesBackBringsBackNoEndedWatch() async throws {
    let (applet, a, _) = try await twoTabs()

    await end(a, in: applet)
    applet.leaveScreen()
    applet.returnToScreen()
    await settleWatches(applet)

    XCTAssertEqual(looking.watched(a.path), 1)
  }

  /// Catches a tab that a program's close puts in the pane and that is taken for one the user
  /// chose, which starts the pace of its recoveries and its count of crashes over.
  func testATabShownByACloseComesBackAndRestartsNothing() async throws {
    let (applet, a, b) = try await twoTabs()

    await giveKeyboard(to: applet)
    applet.select(applet.tabs[1])
    await settleWatches(applet)
    await end(b, in: applet)
    await end(b, in: applet)

    XCTAssertEqual(looking.watched(b.path), 2)

    applet.select(applet.tabs[0])
    await settleWatches(applet)

    let renewals = looking.renewals
    _ = await applet.closeTabs(ids: [applet.tabs[0].id])
    await settleWatches(applet)

    XCTAssertEqual(looking.watched(a.path), 1)
    XCTAssertEqual(looking.watched(b.path), 3)
    XCTAssertEqual(looking.renewals, renewals)

    await end(b, in: applet)

    XCTAssertEqual(looking.watched(b.path), 3)
  }

  /// Catches a load that started unseen whose watch stays behind once its tab is shown.
  func testAnAsideLoadsWatchIsAskedAheadOnceItsTabShows() async throws {
    let (applet, _, _) = try await twoTabs()
    let c = folder.appendingPathComponent("c.md", isDirectory: false)
    let tab = applet.tabs[1]

    try Data("three\n".utf8).write(to: c)
    looking.hold(c.path)

    let load = tab.beginAsideLoad(of: c, startDirectory: folder.path)

    func background() -> [Bool] {
      looking.calls.filter { $0.path == c.path && $0.kind == .watch }.map(\.ask.isBackground)
    }

    let asked = await Harness.eventually { background() == [true] }
    XCTAssertTrue(asked, "\(background())")

    applet.select(tab)

    let askedAgain = await Harness.eventually { background() == [true, false] }
    XCTAssertTrue(askedAgain, "\(background())")

    looking.release(c.path)
    load.cancel()
  }

  private func segments(_ applet: TextViewerApplet) -> [String] {
    applet.selected.segmentsForState().compactMap(\.text)
  }

  private func watched(_ path: String, _ count: Int) async -> Bool {
    await Harness.eventually { self.looking.watched(path) == count }
  }

  /// Catches a page held back by a watch that cannot be set up, and one that does not say that such
  /// a file is not followed.
  func testAPageShowsWhenItsWatchCannotBeSetUp() async throws {
    let file = folder.appendingPathComponent("a.md", isDirectory: false)
    looking.answerWatch(of: file.path, with: .refused(EACCES))

    let (applet, _) = try await opened(RecordingHost())

    XCTAssertEqual(applet.selected.content.body, .markdown)

    let said = await Harness.eventually {
      self.segments(applet).contains("Not following changes")
    }

    XCTAssertTrue(said, "\(segments(applet))")
    XCTAssertFalse(segments(applet).contains("Moved or deleted"))
  }

  /// Catches a watch given up without a word, a page it calls removed for it, and a Reload that does
  /// not watch again.
  func testAGivenUpWatchSaysSoAndReloadFollowsAgain() async throws {
    let host = RecordingHost()
    let (applet, file) = try await opened(host)

    let watching1 = await watched(file.path, 1)
    XCTAssertTrue(watching1)

    looking.send(.lost(.givenUp("It kept stopping.")), from: file.path)

    let said = await Harness.eventually {
      self.segments(applet).contains("Not following changes")
    }

    XCTAssertTrue(said, "\(segments(applet))")
    XCTAssertFalse(segments(applet).contains("Moved or deleted"))
    XCTAssertTrue(
      host.sent.contains { $0.text.contains("Choose Reload in the View menu") }, "\(host.sent)")

    applet.reload()

    let watching2 = await watched(file.path, 2)
    XCTAssertTrue(watching2)

    let cleared = await Harness.eventually {
      !self.segments(applet).contains("Not following changes")
    }

    XCTAssertTrue(cleared)
  }

  /// Catches a file called removed because uniterm ended the helper that watched it, and a watch
  /// that does not come back when the pane is looked at.
  func testAnEndedWatchReportsNoRemovalAndReturnsWithTheKeyboard() async throws {
    let (applet, file) = try await opened(RecordingHost())

    let watching3 = await watched(file.path, 1)
    XCTAssertTrue(watching3)

    looking.send(.lost(.ended), from: file.path)

    await applet.selected.watcher?.settle()

    XCTAssertFalse(segments(applet).contains("Moved or deleted"))
    XCTAssertEqual(looking.watched(file.path), 1)

    applet.selected.keyboardArrived()

    let watching4 = await watched(file.path, 2)
    XCTAssertTrue(watching4)
  }
}
