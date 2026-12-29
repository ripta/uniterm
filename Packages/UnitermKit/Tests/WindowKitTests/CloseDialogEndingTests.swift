import AppKit
import AppletKit
import XCTest

@testable import WindowKit

/// The real hand-off sheet, on a real window that no one sees. It proves that ending an origin
/// closes the sheet as a cancel, which fixture confirmers can only imitate.
@MainActor
final class CloseDialogEndingTests: XCTestCase {
  private func window() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: -4000, y: -4000, width: 300, height: 200), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.orderFront(nil)

    return window
  }

  private let question = CloseConfirmation(
    title: "Open?", detail: "A link.", confirmTitle: "Open", cancelTitle: "Cancel")

  /// Catches a sheet that stays up after its origin ends, which a later click on Open would honor.
  func testEndingTheLifetimeClosesTheSheetAsACancel() async throws {
    let host = window()
    let lifetime = LinkLifetime()

    defer { host.close() }

    let asking = Task { @MainActor in
      await CloseDialog.presentEnding(question, host, lifetime)
    }

    let shown = await waitUntil { host.attachedSheet != nil }

    XCTAssertTrue(shown, "the question put no sheet on the window")

    lifetime.end()

    let answer = await asking.value

    XCTAssertFalse(answer)
    XCTAssertNil(host.attachedSheet)
  }

  /// Presses Escape on the sheet of `host`. False when the sheet stayed.
  private func pressEscape(on host: NSWindow) async throws -> Bool {
    let shown = await waitUntil { host.attachedSheet != nil }

    XCTAssertTrue(shown, "the question put no sheet on the window")

    let sheet = try XCTUnwrap(host.attachedSheet)
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: sheet.windowNumber, context: nil, characters: "\u{1B}",
        charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))

    XCTAssertEqual(sheet.defaultButtonCell?.title, "Cancel", "Return no longer cancels")

    _ = sheet.performKeyEquivalent(with: event)

    return await waitUntil { host.attachedSheet == nil }
  }

  /// Catches a close question that Escape does not cancel, or one where Return stops meaning
  /// Cancel.
  func testEscapeCancelsTheQuestionsAndReturnStaysOnCancel() async throws {
    let host = window()
    let lifetime = LinkLifetime()

    defer { host.close() }

    let asking = Task { @MainActor in
      await CloseDialog.presentEnding(question, host, lifetime)
    }
    let closed = try await pressEscape(on: host)

    XCTAssertTrue(closed, "Escape left the close question up")

    lifetime.end()

    let confirmed = await asking.value

    XCTAssertFalse(confirmed)

    let waiting = LinkLifetime()
    let asked = Task { @MainActor in
      await CloseDialog.presentSaveWait(question, host, waiting)
    }
    let ended = try await pressEscape(on: host)

    XCTAssertTrue(ended, "Escape left the save wait up")

    waiting.end()

    let response = await asked.value

    XCTAssertEqual(response, .cancel)
  }

  /// Catches a question that shows for an origin that ended before it asked.
  func testAnEndedLifetimeShowsNoSheet() async throws {
    let host = window()
    let lifetime = LinkLifetime()

    defer { host.close() }

    lifetime.end()

    let answer = await CloseDialog.presentEnding(question, host, lifetime)

    XCTAssertFalse(answer)
    XCTAssertNil(host.attachedSheet)
  }
}
