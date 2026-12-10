import AppKit
import AppletKit
import XCTest

@testable import WindowKit

/// The window's Save, Don't Save, and Cancel question for the tabs an applet is about to close. The
/// sheet is real, on a window no one sees. The routing is proved with a confirmer in its place.
@MainActor
final class UnsavedHandoffTests: XCTestCase {
  private func window() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: -4000, y: -4000, width: 300, height: 200), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.orderFront(nil)

    return window
  }

  private let question = UnsavedQuestion(
    title: "Save the changes to 2 maps?", detail: "They are lost if you do not save.",
    labels: ["a.geojson", "b.geojson"])

  private func buttons(in sheet: NSWindow) -> [NSButton] {
    func collect(_ view: NSView) -> [NSButton] {
      (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(collect)
    }

    return sheet.contentView.map(collect) ?? []
  }

  private func texts(in sheet: NSWindow) -> String {
    func collect(_ view: NSView) -> [String] {
      ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(collect)
    }

    return (sheet.contentView.map(collect) ?? []).joined(separator: "\n")
  }

  private func answer(pressing title: String) async -> UnsavedAnswer {
    let host = window()
    let lifetime = LinkLifetime()

    defer { host.close() }

    let asking = Task { @MainActor in
      await UnsavedDialog.presentEnding(question, host, lifetime)
    }

    while host.attachedSheet == nil { await Task.yield() }

    let sheet = host.attachedSheet!

    buttons(in: sheet).first { $0.title == title }?.performClick(nil)

    return await asking.value
  }

  /// Catches a button that answers as another one. Save, Cancel, and Don't Save each map to their
  /// own answer.
  func testEachButtonAnswersAsItsName() async throws {
    let saved = await answer(pressing: "Save")
    let cancelled = await answer(pressing: "Cancel")
    let discarded = await answer(pressing: question.discardTitle)

    XCTAssertEqual(saved, .save)
    XCTAssertEqual(cancelled, .cancel)
    XCTAssertEqual(discarded, .discard)
  }

  /// Catches a question that names one file when two tabs hold edits. One sheet lists both labels.
  func testOneQuestionListsEveryTabWithEdits() async throws {
    let host = window()
    let lifetime = LinkLifetime()

    defer { host.close() }

    let asking = Task { @MainActor in
      await UnsavedDialog.presentEnding(question, host, lifetime)
    }

    while host.attachedSheet == nil { await Task.yield() }

    let text = texts(in: host.attachedSheet!)

    XCTAssertTrue(text.contains("a.geojson"), text)
    XCTAssertTrue(text.contains("b.geojson"), text)

    lifetime.end()

    _ = await asking.value
  }

  /// Catches a sheet that stays up after its origin ends, which a later click on Save would honor.
  func testEndingTheLifetimeClosesTheSheetAsACancel() async throws {
    let host = window()
    let lifetime = LinkLifetime()

    defer { host.close() }

    let asking = Task { @MainActor in
      await UnsavedDialog.presentEnding(question, host, lifetime)
    }

    while host.attachedSheet == nil { await Task.yield() }

    lifetime.end()

    let result = await asking.value

    XCTAssertEqual(result, .cancel)
    XCTAssertNil(host.attachedSheet)
  }

  /// Catches a question that shows for an origin that ended before it asked.
  func testAnEndedLifetimeShowsNoSheet() async throws {
    let host = window()
    let lifetime = LinkLifetime()

    defer { host.close() }

    lifetime.end()

    let result = await UnsavedDialog.presentEnding(question, host, lifetime)

    XCTAssertEqual(result, .cancel)
    XCTAssertNil(host.attachedSheet)
  }

  /// Catches a window that maps an answer wrongly, drops the labels, or asks for an origin that
  /// ended. The window carries the applet's question to the confirmer and maps its answer back.
  func testTheWindowCarriesTheQuestionAndMapsEachAnswer() async throws {
    let fixture = ScriptingFixture(directoryExists: { _ in true })
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let (controller, _) = try fixture.openWindow(enabled: false)
    let applet = try XCTUnwrap(fixture.made.first)
    var seen: [UnsavedQuestion] = []
    var next = UnsavedAnswer.save

    controller.endingUnsavedConfirmer = { asked, _, _ in
      seen.append(asked)
      return next
    }

    let ask = AppletUnsavedQuestion(
      title: question.title, detail: question.detail, labels: question.labels)

    for (given, expected) in [
      (UnsavedAnswer.save, AppletUnsavedAnswer.save),
      (.discard, .discard), (.cancel, .cancel),
    ] {
      next = given

      let result = await controller.applet(applet, askUnsaved: ask, lifetime: LinkLifetime())

      XCTAssertEqual(result, expected)
    }

    XCTAssertEqual(seen.map(\.labels), Array(repeating: ["a.geojson", "b.geojson"], count: 3))

    let ended = LinkLifetime()

    ended.end()
    seen = []

    let late = await controller.applet(applet, askUnsaved: ask, lifetime: ended)

    XCTAssertEqual(late, .cancel)
    XCTAssertTrue(seen.isEmpty, "a question for an ended origin reached the screen")
  }
}
