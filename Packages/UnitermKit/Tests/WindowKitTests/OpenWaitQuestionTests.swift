import AppKit
import PaneModel
import XCTest

@testable import AppletKit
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
      // Only the look may run out of patience, so the read is never one that waits.
      fixture.expiringPatiences = 1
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
      // Only the look may run out of patience, so the read is never one that waits.
      fixture.expiringPatiences = 1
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

  /// Catches a quick file placed while an earlier file's question is up. A window with a sheet takes
  /// no new pane, so the file lands in a window of its own.
  func testAQuickFileWaitsForTheQuestionBeforeItIsPlaced() async throws {
    for program in [false, true] {
      let fixture = try StuckFixture(prepares: true)
      addTeardownBlock { @MainActor in fixture.cleanUp() }
      fixture.reading.asks = true
      fixture.reading.hold()
      fixture.healthy = 3
      // The looks never run out of patience, and the third file's read is still awaited when the
      // first file's question goes up.
      fixture.lastingPatiences = [1]
      fixture.holdsPatienceAt = 3
      let window = try fixture.routing.windows.open()
      // Room for every pane, so only a sheet sends a file to another window.
      window.window?.setContentSize(NSSize(width: 2400, height: 1600))
      fixture.sheetWindow = window.window
      fixture.holdsQuestion = "Open a.txt?"
      let files = try ["a.txt", "b.png", "c.txt"].map { try fixture.routing.textFile($0) }
      let anchor = fixture.routing.windows.launchAnchor()

      let open = Task { @MainActor in
        let report =
          program
          ? await fixture.opener.open(files, from: anchor)
          : await fixture.opener.openNearest(files, from: anchor)
        await report.waiting?.value
      }

      try await wait("the third read is waited for") { fixture.patiences == 3 }
      fixture.reading.release("a.txt")
      try await wait("the first question") { !fixture.asked.isEmpty }
      XCTAssertNotNil(window.window?.attachedSheet)
      fixture.holdsPatience = false
      // Long enough for the quick file to be placed, were it not waiting for the question.
      try await Task.sleep(for: .milliseconds(200))

      XCTAssertEqual(fixture.controllers.map(\.paneIDs.count), [1], "program: \(program)")

      fixture.holdsQuestion = nil
      // A user's files split the window. A program's batch opens in a new one.
      let before = program ? [1, 2] : [3]
      try await wait("the first two are placed") {
        fixture.controllers.map(\.paneIDs.count) == before
      }
      fixture.reading.release("c.txt")
      await open.value

      XCTAssertEqual(
        fixture.controllers.map(\.paneIDs.count), program ? [1, 3] : [4], "program: \(program)")
      XCTAssertEqual(fixture.mostQuestionsUp, 1, "program: \(program)")
    }
  }

  /// Catches uniterm's own move of the focus, as it places the quick files of an open, counting as
  /// the user moving on for a question that comes later.
  func testPlacingAQuickFileDoesNotHoldALaterQuestion() async throws {
    for program in [false, true] {
      let fixture = try StuckFixture(prepares: true)
      addTeardownBlock { @MainActor in fixture.cleanUp() }
      fixture.reading.asks = true
      fixture.reading.hold()
      fixture.healthy = 2
      fixture.lastingPatiences = [1]
      let window = try fixture.routing.windows.open()
      let files = try ["a.txt", "b.png"].map { try fixture.routing.textFile($0) }
      let anchor = fixture.routing.windows.launchAnchor()

      let report =
        program
        ? await fixture.opener.open(files, from: anchor)
        : await fixture.opener.openNearest(files, from: anchor)
      XCTAssertEqual(
        fixture.controllers.map(\.paneIDs.count), program ? [1, 1] : [2], "program: \(program)")

      fixture.reading.release()
      await report.waiting?.value

      XCTAssertEqual(fixture.asked, ["Open a.txt?"], "program: \(program)")
      XCTAssertEqual(
        fixture.controllers.map(\.paneIDs.count), program ? [1, 2] : [3], "program: \(program)")
    }
  }

  /// Catches a key pressed while a late file's tab is still being added, which uniterm then forgets
  /// and puts the next question over.
  func testAKeyWhileALateTabIsAddedHoldsTheNextQuestion() async throws {
    let fixture = try StuckFixture(prepares: true)
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    fixture.reading.asks = true
    fixture.reading.hold()
    fixture.healthy = 2
    fixture.lastingPatiences = [1]
    let window = try fixture.routing.windows.open()
    let viewer = FileTabApplet()
    _ = try XCTUnwrap(window.placeRouted(viewer, beside: window.focusedPane))
    let (gate, opening) = AsyncStream.makeStream(of: Void.self)
    viewer.sourceAdds.startDirectory = { _ in
      for await _ in gate {}

      return .directory("/")
    }
    viewer.sourceAdds.enqueue(
      URL(fileURLWithPath: "/held"), lookingWith: viewer.sourceStartLookup
    ) { _, _ in }
    let files = try ["a.txt", "d.txt"].map { try fixture.routing.textFile($0) }
    let anchor = fixture.routing.windows.launchAnchor()

    let report = await fixture.opener.openNearest(files, from: anchor)
    fixture.reading.release("a.txt")
    try await wait("the late tab waits to be added") { viewer.sourceAdds.waiting == 2 }

    fixture.clock = 10
    fixture.secondsSinceKey = 5
    fixture.reading.release("d.txt")
    try await Task.sleep(for: .milliseconds(200))
    opening.finish()
    await report.waiting?.value

    XCTAssertEqual(fixture.asked, ["Open a.txt?"])
    XCTAssertEqual(window.openWaits.readyText, "\u{201C}d.txt\u{201D} is ready to open.")
  }

  /// Catches a slow read of a file whose look answered at once, after which the question's sheet
  /// still comes up over what the user typed meanwhile.
  func testAKeyDuringTheReadOfAQuickFileHoldsItsQuestion() async throws {
    let fixture = try StuckFixture(prepares: true)
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    fixture.reading.asks = true
    fixture.reading.hold()
    fixture.healthy = 1
    // Only the look may run out of patience, so the read is never one that waits.
    fixture.expiringPatiences = 1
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
