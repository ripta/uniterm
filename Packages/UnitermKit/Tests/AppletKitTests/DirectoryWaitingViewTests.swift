import AppKit
import DirectoryTestSupport
import XCTest

@testable import AppletKit

/// The view a pane shows while its folder is checked. It keeps the keyboard and drops every key.
@MainActor
final class DirectoryWaitingViewTests: XCTestCase {
  private let labels = DirectoryWaitingView.Labels(
    buttonTitle: "Go Home", viewIdentifier: "waiting-view", folderIdentifier: "waiting-folder",
    buttonIdentifier: "waiting-button")

  private func keyEvent(_ characters: String, keyCode: UInt16) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: keyCode))
  }

  /// Catches a view that says nothing of why a folder could not be checked, or that keeps saying it
  /// while the next check is out.
  func testAFailureChangesTheHeadingAndShowsTheReason() {
    let view = DirectoryWaitingView(labels: labels)
    let waiting = view.shownHeading

    view.failure = "The drive is not answering."

    XCTAssertEqual(view.shownHeading, DirectoryWaitingView.failedHeading)

    view.failure = nil

    XCTAssertEqual(view.shownHeading, waiting)
  }

  /// Catches a wait that names no drive, or one that takes the name from the heading of a failure.
  func testTheHeadingNamesTheDriveThatTheFolderWaitsOn() async {
    let view = DirectoryWaitingView(labels: labels)
    var name: String?

    view.driveOf = { _ in name }
    view.pause = { _ in name = "\u{201C}share\u{201D}" }
    view.folder = "/Users/a/link"

    XCTAssertEqual(view.shownHeading, "Waiting for this folder")

    for _ in 0..<100 where view.shownHeading == "Waiting for this folder" { await Task.yield() }

    XCTAssertEqual(view.shownHeading, "Waiting for this folder on \u{201C}share\u{201D}")

    view.failure = "Why."

    XCTAssertEqual(view.shownHeading, DirectoryWaitingView.failedHeading)

    name = nil
    view.pause = { _ in }
    view.failure = nil

    XCTAssertEqual(view.shownHeading, "Waiting for this folder")
  }

  /// Catches a view that comes into sight with words that were right only while it was out of it.
  func testAViewThatComesIntoSightAsksForTheDriveAgain() {
    let view = DirectoryWaitingView(labels: labels)
    var name: String?

    view.driveOf = { _ in name }
    view.pause = { _ in throw CancellationError() }
    view.folder = "/Users/a/link"
    name = "\u{201C}share\u{201D}"

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: .borderless,
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(view)

    XCTAssertEqual(view.shownHeading, "Waiting for this folder on \u{201C}share\u{201D}")

    view.isHidden = true
    name = "\u{201C}other\u{201D}"
    view.isHidden = false

    XCTAssertEqual(view.shownHeading, "Waiting for this folder on \u{201C}other\u{201D}")
  }

  /// Catches a panel that says nothing of a folder it could not check, says something of one that
  /// is not there, or lets a program's folder name carry control characters into the status bar.
  func testAPanelsNoticeNamesTheFolderAndWhy() {
    XCTAssertNil(OpenPanelRequest.notice(for: .noFolder))
    XCTAssertEqual(
      OpenPanelRequest.notice(for: .unchecked(path: "/dead", reason: "Why.")),
      "The folder \u{201C}/dead\u{201D} could not be checked. Why. "
        + "The panel opened in the home folder.")
    XCTAssertEqual(
      OpenPanelRequest.notice(for: .didNotAnswer("/dead"), openedIn: "the Desktop folder"),
      "The folder \u{201C}/dead\u{201D} did not answer in 2 seconds. "
        + "The panel opened in the Desktop folder.")

    let hostile = OpenPanelRequest.notice(for: .didNotAnswer("/dead\u{1B}[31m"))

    XCTAssertFalse(hostile?.contains("\u{1B}") ?? true)
  }

  /// Catches a shared view that shows one applet's words or identifiers in another.
  func testTheViewShowsTheLabelsItIsGiven() {
    let view = DirectoryWaitingView(labels: labels)

    XCTAssertEqual(view.startButton.title, "Go Home")
    XCTAssertEqual(view.startButton.accessibilityIdentifier(), "waiting-button")
    XCTAssertEqual(view.accessibilityIdentifier(), "waiting-view")
  }

  /// Catches a way out an applet adds that a key can press or that does nothing, and one that shows
  /// in a view whose applet added none.
  func testAnAddedWayOutSitsAboveHomeAndNoKeyPressesIt() throws {
    let view = DirectoryWaitingView(labels: labels)
    var presses = 0
    let plain = view.startButton.superview?.subviews.compactMap { $0 as? NSButton }
    XCTAssertEqual(plain, [view.startButton])

    let added = view.addAction(title: "Back", identifier: "waiting-back") { presses += 1 }

    XCTAssertEqual(
      (view.startButton.superview as? NSStackView)?.arrangedSubviews.compactMap {
        ($0 as? NSButton)?.title
      }, ["Back", "Go Home"])
    XCTAssertTrue(added.refusesFirstResponder)
    XCTAssertEqual(added.keyEquivalent, "")

    view.keyDown(with: try keyEvent("\r", keyCode: 36))
    XCTAssertEqual(presses, 0)

    added.performClick(nil)
    XCTAssertEqual(presses, 1)
  }

  /// Catches a waiting view that refuses the keyboard, which would leave typed keys to reach the
  /// shell of whatever pane held it before.
  func testTheViewAcceptsFirstResponderButNeverJoinsTheKeyLoop() {
    let view = DirectoryWaitingView(labels: labels)

    XCTAssertTrue(view.acceptsFirstResponder)
    XCTAssertFalse(view.canBecomeKeyView, "AppKit could pick the waiting view as a window's first")
  }

  /// Catches a folder label that shows program-chosen text as it is. The path comes from OSC 7, so
  /// control characters are cleaned and a long path is cut.
  func testTheFolderIsBoundedAndCleaned() {
    let view = DirectoryWaitingView(labels: labels)

    view.folder = "/Volumes/share\u{1B}[31m\nfake line\u{202E}"
    XCTAssertFalse(view.shownFolder.contains("\u{1B}"))
    XCTAssertFalse(view.shownFolder.contains("\n"))
    XCTAssertFalse(view.shownFolder.contains("\u{202E}"))
    XCTAssertTrue(view.shownFolder.hasPrefix("/Volumes/share"))

    view.folder = "/" + String(repeating: "a", count: 5_000)
    XCTAssertLessThanOrEqual(view.shownFolder.utf8.count, DirectoryWaitingView.maximumFolderBytes)
  }

  /// Catches a key that presses the button. Space and Return, and every other key, are dropped, and
  /// the button never takes the keyboard. Only an explicit press starts the shell in home.
  func testOnlyAnExplicitPressStartsInHome() throws {
    let view = DirectoryWaitingView(labels: labels)
    var presses = 0
    view.onStartInHome = { presses += 1 }

    XCTAssertTrue(view.startButton.refusesFirstResponder)
    XCTAssertEqual(view.startButton.keyEquivalent, "")

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer { window.close() }

    XCTAssertTrue(window.makeFirstResponder(view))

    for (characters, code) in [(" ", UInt16(49)), ("\r", UInt16(36)), ("x", UInt16(7))] {
      view.keyDown(with: try keyEvent(characters, keyCode: code))
      XCTAssertFalse(
        view.performKeyEquivalent(with: try keyEvent(characters, keyCode: code)), "\(code)")
    }

    XCTAssertEqual(presses, 0)

    view.startButton.performClick(nil)

    XCTAssertEqual(presses, 1)
  }
}
