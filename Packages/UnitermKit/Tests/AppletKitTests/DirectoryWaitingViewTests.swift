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
