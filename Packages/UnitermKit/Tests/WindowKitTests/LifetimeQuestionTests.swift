import AppKit
import AppletKit
import XCTest

@testable import WindowKit

/// The window's questions that carry a lifetime. The sheet's own ending is proved against a real
/// window in `CloseDialogEndingTests`. These prove that the window routes such a question to the
/// ending confirmer, shows one at a time, and never shows one whose asker moved on while it waited.
@MainActor
final class LifetimeQuestionTests: XCTestCase {
  private func makeFixture() -> ScriptingFixture {
    let fixture = ScriptingFixture(directoryExists: { _ in true })
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private let request = AppletConfirmation(
    title: "Discard?", detail: "Unsaved.", confirmTitle: "Discard", cancelTitle: "Cancel")

  /// Holds each question the window shows until a test answers it, and records the order shown.
  @MainActor
  private final class Sheets {
    var shown: [String] = []
    var held: [CheckedContinuation<Bool, Never>] = []
    let signal = AsyncStream.makeStream(of: Void.self)

    func ask(_ question: CloseConfirmation, _ lifetime: LinkLifetime?) async -> Bool {
      shown.append(question.title)
      signal.continuation.yield()

      return await withCheckedContinuation { held.append($0) }
    }
  }

  /// Catches a second lifetime question that shows while the first is still up, which AppKit would
  /// queue where its asker could not end it. The second shows only once the first is answered.
  func testASecondQuestionWaitsForTheFirstToBeAnswered() async throws {
    let fixture = makeFixture()
    let (controller, _) = try fixture.openWindow(enabled: false)
    let applet = try XCTUnwrap(fixture.made.first)
    let sheets = Sheets()
    var signals = sheets.signal.stream.makeAsyncIterator()

    controller.endingConfirmer = { question, _, lifetime in await sheets.ask(question, lifetime) }

    let first = Task {
      await controller.applet(applet, confirm: request, lifetime: LinkLifetime())
    }

    await signals.next()

    let second = Task {
      await controller.applet(applet, confirm: request, lifetime: LinkLifetime())
    }

    for _ in 0..<60 { await Task.yield() }

    XCTAssertEqual(sheets.shown.count, 1, "the second question showed over the first")

    sheets.held.removeFirst().resume(returning: true)
    await signals.next()

    XCTAssertEqual(sheets.shown.count, 2)

    sheets.held.removeFirst().resume(returning: false)

    let answers = await (first.value, second.value)

    XCTAssertTrue(answers.0)
    XCTAssertFalse(answers.1)
  }

  /// Catches a waiting question that shows after its asker ended it. The superseded question never
  /// reaches the screen, so the user answers only the current one.
  func testAQuestionWhoseLifetimeEndedWhileWaitingNeverShows() async throws {
    let fixture = makeFixture()
    let (controller, _) = try fixture.openWindow(enabled: false)
    let applet = try XCTUnwrap(fixture.made.first)
    let sheets = Sheets()
    var signals = sheets.signal.stream.makeAsyncIterator()
    let superseded = LinkLifetime()

    controller.endingConfirmer = { question, _, lifetime in await sheets.ask(question, lifetime) }

    let first = Task {
      await controller.applet(applet, confirm: request, lifetime: LinkLifetime())
    }

    await signals.next()

    let waiting = Task {
      await controller.applet(applet, confirm: request, lifetime: superseded)
    }

    for _ in 0..<60 { await Task.yield() }

    superseded.end()

    let waitingAnswer = await waiting.value

    XCTAssertFalse(waitingAnswer)

    sheets.held.removeFirst().resume(returning: true)

    let firstAnswer = await first.value

    XCTAssertTrue(firstAnswer)
    XCTAssertEqual(sheets.shown.count, 1, "the superseded question reached the screen")
  }

  /// Catches a question that skips the ending confirmer, so ending its lifetime leaves its sheet
  /// up. The confirmer gets the same lifetime the asker passed.
  func testTheEndingConfirmerGetsTheAskersLifetime() async throws {
    let fixture = makeFixture()
    let (controller, _) = try fixture.openWindow(enabled: false)
    let applet = try XCTUnwrap(fixture.made.first)
    let lifetime = LinkLifetime()
    var seen: LinkLifetime?

    controller.endingConfirmer = { _, _, given in
      seen = given
      return true
    }

    let answer = await controller.applet(applet, confirm: request, lifetime: lifetime)

    XCTAssertTrue(answer)
    XCTAssertTrue(seen === lifetime)
  }

  /// Catches a question without a lifetime that is pulled into the queue or the ending confirmer.
  /// It asks as before, through the plain confirmer, and is never held behind another question.
  func testAQuestionWithoutALifetimeAsksAsBefore() async throws {
    let fixture = makeFixture()
    let (controller, _) = try fixture.openWindow(enabled: false)
    let applet = try XCTUnwrap(fixture.made.first)
    var plain = 0

    controller.confirmer = { _, _ in
      plain += 1
      return true
    }

    controller.endingConfirmer = { _, _, _ in
      XCTFail("a question with no lifetime reached the ending confirmer")
      return false
    }

    let answer = await controller.applet(applet, confirm: request)

    XCTAssertTrue(answer)
    XCTAssertEqual(plain, 1)
  }

  /// Catches a tab-close question that opens with the pane's name. Each of its sentences names its
  /// own tab, and the pane's name is the selected tab's title, so a close of that tab names it
  /// twice. It cannot show that the sentence itself names the right tab.
  func testATabCloseQuestionIsNotPrefixedWithThePaneName() async throws {
    let fixture = makeFixture()
    let (controller, _) = try fixture.openWindow(enabled: false)
    let applet = try XCTUnwrap(fixture.made.first)
    var shown: [CloseConfirmation] = []

    controller.confirmer = { question, _ in
      shown.append(question)
      return true
    }

    let reason = AppletTabCloseReason(
      tab: AppletTabID(epoch: 1, serial: 1), sentence: "\u{201C}build\u{201D} is running something."
    )
    let close = try XCTUnwrap(AppletTabClosing.confirmation(for: [reason], closing: 1))

    _ = await controller.applet(applet, confirm: close)

    XCTAssertEqual(shown.map(\.detail), ["\u{201C}build\u{201D} is running something."])
  }

  /// Catches a loss of the pane's name on every other question, which has no sentence of its own
  /// that names where it comes from.
  func testAnotherQuestionKeepsThePaneNamePrefix() async throws {
    let fixture = makeFixture()
    let (controller, _) = try fixture.openWindow(enabled: false)
    let applet = try XCTUnwrap(fixture.made.first)
    var shown: [CloseConfirmation] = []

    controller.confirmer = { question, _ in
      shown.append(question)
      return true
    }

    _ = await controller.applet(applet, confirm: request)

    XCTAssertEqual(
      shown.map(\.detail), ["Pane \u{201C}\(applet.title)\u{201D}. Unsaved."])
  }
}
