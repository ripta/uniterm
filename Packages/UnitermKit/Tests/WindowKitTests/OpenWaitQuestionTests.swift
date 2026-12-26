import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// A file whose type reads it before any pane opens, and may then ask a question. The read can be
/// slow, and the user works on while it runs.
@MainActor
final class OpenWaitQuestionTests: XCTestCase {
  private struct Scene {
    let fixture: StuckFixture
    let window: MainWindowController
    let origin: NodeID
    let open: Task<RoutedOpenReport, Never>
  }

  private func wait(
    _ what: String, until done: @MainActor () -> Bool, file: StaticString = #filePath,
    line: UInt = #line
  ) async throws {
    for _ in 0..<500 where !done() {
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertTrue(done(), what, file: file, line: line)
  }

  /// Starts an open of a file whose look answers late, and returns once its read has started and
  /// waits.
  private func reading(program: Bool, asks: Bool) async throws -> Scene {
    let fixture = try StuckFixture(prepares: true)
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    fixture.reading.asks = asks
    fixture.reading.hold()

    let window = try fixture.routing.windows.open()
    let origin = window.focusedPane
    fixture.routing.windows.noteKey(window)
    let file = try fixture.stuck("one.txt")
    let anchor = fixture.routing.windows.launchAnchor()

    let open = Task { @MainActor in
      let report =
        program
        ? await fixture.opener.open([file], from: anchor)
        : await fixture.opener.openNearest([file], from: anchor)
      await report.waiting?.value

      return report
    }

    try await wait("the banner shows") { !window.openWaits.isEmpty }
    fixture.slow.comeBack()
    try await wait("the read starts") { !fixture.reading.started.isEmpty }

    return Scene(fixture: fixture, window: window, origin: origin, open: open)
  }

  private func type(in fixture: StuckFixture) {
    fixture.clock = 30
    fixture.secondsSinceKey = 1
  }

  /// Catches a file that takes the keyboard from a user who typed while it was read, because the
  /// read counted as a question of uniterm's own.
  func testTypingDuringASlowReadKeepsTheKeyboard() async throws {
    for program in [false, true] {
      let scene = try await reading(program: program, asks: false)

      type(in: scene.fixture)
      scene.fixture.reading.release()
      _ = await scene.open.value

      XCTAssertEqual(scene.window.paneIDs.count, 2, "program: \(program)")
      XCTAssertEqual(scene.window.focusedPane, scene.origin, "program: \(program)")
    }
  }

  /// Catches a question's sheet that comes up over what the user is typing, where Return answers it.
  func testAQuestionForAUserWhoMovedOnWaitsInTheBanner() async throws {
    for program in [false, true] {
      let scene = try await reading(program: program, asks: true)
      let fixture = scene.fixture

      type(in: fixture)
      fixture.reading.release()
      _ = await scene.open.value

      XCTAssertEqual(fixture.asked, [], "program: \(program)")
      XCTAssertEqual(
        scene.window.openWaits.readyText, "\u{201C}one.txt\u{201D} is ready to open.",
        "program: \(program)")

      scene.window.openWaits.chooseFirst()

      try await wait("the file opens") { scene.window.paneIDs.count == 2 }
      XCTAssertEqual(fixture.asked, ["Open one.txt?"], "program: \(program)")
      XCTAssertNotEqual(scene.window.focusedPane, scene.origin, "program: \(program)")
    }
  }

  /// Catches a question held back from a user who did nothing, and an answer to it that counts as
  /// the user moving on.
  func testAQuestionForAUserWhoDidNothingIsAskedAtOnce() async throws {
    for program in [false, true] {
      let scene = try await reading(program: program, asks: true)

      scene.fixture.clock = 30
      scene.fixture.reading.release()
      _ = await scene.open.value

      XCTAssertEqual(scene.fixture.asked, ["Open one.txt?"], "program: \(program)")
      XCTAssertNotEqual(scene.window.focusedPane, scene.origin, "program: \(program)")
    }
  }

  /// Catches the same file taking the keyboard with no question to ask, on either way an open is
  /// made.
  func testAKeyDuringTheReadOfAQuickFileKeepsTheKeyboard() async throws {
    for program in [false, true] {
      let fixture = try StuckFixture(prepares: true)
      addTeardownBlock { @MainActor in fixture.cleanUp() }
      fixture.reading.hold()
      fixture.healthy = 1
      let window = try fixture.routing.windows.open()
      let origin = window.focusedPane
      let file = try fixture.routing.textFile("quick.txt")
      let anchor = fixture.routing.windows.launchAnchor()

      let open = Task { @MainActor in
        program
          ? await fixture.opener.open([file], from: anchor)
          : await fixture.opener.openNearest([file], from: anchor)
      }

      try await wait("the read starts") { !fixture.reading.started.isEmpty }
      type(in: fixture)
      fixture.reading.release()
      _ = await open.value

      XCTAssertEqual(window.paneIDs.count, 2, "program: \(program)")
      XCTAssertEqual(window.focusedPane, origin, "program: \(program)")
    }
  }

  /// Catches one rule for a file whose look was late and another for one that answered at once: a
  /// move with no key, during a read, is moving on for both.
  func testAMoveDuringTheReadOfAQuickFileCountsAsMovingOn() async throws {
    for (program, asks) in [(false, false), (false, true), (true, false), (true, true)] {
      let fixture = try StuckFixture(prepares: true)
      addTeardownBlock { @MainActor in fixture.cleanUp() }
      fixture.reading.asks = asks
      fixture.reading.hold()
      fixture.healthy = 1
      let window = try fixture.routing.windows.open()
      let first = window.focusedPane
      _ = try XCTUnwrap(window.placeRouted(FakeApplet(), beside: first))
      let file = try fixture.routing.textFile("quick.txt")
      let anchor = fixture.routing.windows.launchAnchor()

      let open = Task { @MainActor in
        program
          ? await fixture.opener.open([file], from: anchor)
          : await fixture.opener.openNearest([file], from: anchor)
      }

      try await wait("the read starts") { !fixture.reading.started.isEmpty }
      window.paneArea.focus(first, keyboard: true)
      fixture.reading.release()
      _ = await open.value

      let label = "program: \(program), asks: \(asks)"
      XCTAssertEqual(window.focusedPane, first, label)
      XCTAssertEqual(fixture.asked, [], label)
      XCTAssertEqual(
        window.openWaits.readyText,
        asks ? "\u{201C}quick.txt\u{201D} is ready to open." : nil, label)
    }
  }

  /// Catches a slow read of a file whose look answered at once, after which the question's sheet
  /// still comes up over what the user typed meanwhile.
  func testAKeyDuringTheReadOfAQuickFileHoldsItsQuestion() async throws {
    let fixture = try StuckFixture(prepares: true)
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    fixture.reading.asks = true
    fixture.reading.hold()
    fixture.healthy = 1
    let window = try fixture.routing.windows.open()
    let file = try fixture.routing.textFile("quick.txt")
    let anchor = fixture.routing.windows.launchAnchor()

    let open = Task { @MainActor in
      await fixture.opener.openNearest([file], from: anchor)
    }

    try await wait("the read starts") { !fixture.reading.started.isEmpty }
    type(in: fixture)
    fixture.reading.release()
    _ = await open.value

    XCTAssertEqual(fixture.asked, [])
    XCTAssertEqual(window.openWaits.readyText, "\u{201C}quick.txt\u{201D} is ready to open.")
  }
}
