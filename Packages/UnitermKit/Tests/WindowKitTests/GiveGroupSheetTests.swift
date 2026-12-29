import AppKit
import XCTest

@testable import WindowKit

/// The real Give Group sheet, on a real window that no one sees. It proves which button gives the
/// group and that Escape and Return cancel, which a replaced confirmer can only imitate.
@MainActor
final class GiveGroupSheetTests: XCTestCase {
  private func window() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: -4000, y: -4000, width: 300, height: 200), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.orderFront(nil)

    return window
  }

  private var question: GiveGroupQuestion {
    let member = AdoptionRequestText.Member(
      kind: "Fake", title: "deck", mode: "Remote-controlled", passesKeys: false,
      tabs: (1...11).map { "tab \($0)" })

    return GiveGroupQuestion(
      controller: "presenter", offer: AdoptionRequestText.tabOffer([member]))
  }

  private func button(_ title: String, in view: NSView) -> NSButton? {
    if let button = view as? NSButton, button.title == title { return button }

    return view.subviews.lazy.compactMap { self.button(title, in: $0) }.first
  }

  /// Shows the sheet on `host`, runs `act` on it, and returns the answer.
  private func ask(on host: NSWindow, _ act: (NSWindow) throws -> Void) async throws -> Bool {
    let asking = Task { @MainActor in await GiveGroupSheet.present(question, host) }
    let shown = await waitUntil { host.attachedSheet != nil }

    XCTAssertTrue(shown, "the question put no sheet on the window")

    try act(try XCTUnwrap(host.attachedSheet))

    return await asking.value
  }

  /// Catches a sheet whose Give Group button does not give, or whose answer is read from the wrong
  /// button.
  func testTheGiveGroupButtonGives() async throws {
    let host = window()

    defer { host.close() }

    let gave = try await ask(on: host) { sheet in
      let content = try XCTUnwrap(sheet.contentView)

      try XCTUnwrap(self.button("Give Group", in: content)).performClick(nil)
    }

    XCTAssertTrue(gave)
  }

  /// Catches a sheet that Escape leaves up or reads as a yes, and a Return that gives the group.
  func testEscapeCancelsAndReturnStaysOnCancel() async throws {
    let host = window()

    defer { host.close() }

    let gave = try await ask(on: host) { sheet in
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: sheet.windowNumber, context: nil, characters: "\u{1B}",
          charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))

      XCTAssertEqual(sheet.defaultButtonCell?.title, "Cancel", "Return no longer cancels")

      _ = sheet.performKeyEquivalent(with: event)
    }

    XCTAssertFalse(gave)
    XCTAssertNil(host.attachedSheet)
  }

  /// Catches a question asked of a window that is not on screen, where no one could answer it. It
  /// gives nothing.
  func testAWindowThatIsNotShownGivesNothing() async {
    let gave = await GiveGroupSheet.present(question, nil)

    XCTAssertFalse(gave)
  }
}
