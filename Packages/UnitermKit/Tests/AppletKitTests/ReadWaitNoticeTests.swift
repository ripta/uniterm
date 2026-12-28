import AppKit
import XCTest

@testable import AppletKit

/// What a viewer says while its read waits for a place on a drive.
@MainActor
final class ReadWaitNoticeTests: XCTestCase {
  /// Stands in for the half second, so a test says when it has passed.
  @MainActor
  private final class Patience {
    private let (passes, pass) = AsyncStream.makeStream(of: Void.self)
    private(set) var asked = 0

    var wait: @MainActor () async -> Void {
      { [weak self] in await self?.next() }
    }

    private func next() async {
      asked += 1
      var iterator = passes.makeAsyncIterator()
      await iterator.next()
    }

    func elapse() { pass.yield() }
  }

  private func settle(_ what: String, _ done: () -> Bool) async {
    for _ in 0..<10_000 where !done() { await Task.yield() }

    XCTAssertTrue(done(), what)
  }

  private func notice(_ patience: Patience, said: @escaping (String) -> Void) -> ReadWaitNotice {
    let notice = ReadWaitNotice()
    notice.patience = patience.wait
    notice.announce = said

    return notice
  }

  /// Catches words shown before the wait is long enough to matter, words said twice, and words that
  /// stay once the wait is over.
  func testItSaysTheDriveAfterItsPatienceOnceAndGoesWithTheWait() async {
    let patience = Patience()
    var said: [String] = []
    let notice = notice(patience) { said.append($0) }
    let window = NSWindow()
    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(notice)

    let first = notice.waiting(for: "\u{201C}Share\u{201D}")
    let second = notice.waiting(for: "\u{201C}Share\u{201D}")
    XCTAssertNil(notice.text)

    await settle("the patience runs") { patience.asked == 1 }
    patience.elapse()
    await settle("the words") { notice.text != nil }

    let words = "Waiting for \u{201C}Share\u{201D}. Other files on it are still being read."
    XCTAssertEqual(notice.text, words)

    first()
    XCTAssertEqual(notice.text, words)

    second()
    XCTAssertNil(notice.text)
    XCTAssertEqual(said, [words])
    XCTAssertFalse(notice.acceptsFirstResponder)
  }

  /// Catches a wait for an answer that claims other reads hold it up, one that hides the words of a
  /// read in line, and words for a file whose drive has no name.
  func testAWaitForAnAnswerNamesOnlyTheDrive() async {
    let patience = Patience()
    let notice = notice(patience) { _ in }

    let unnamed = notice.waitingForAnswer(from: nil)
    XCTAssertEqual(patience.asked, 0)
    unnamed()

    let answer = notice.waitingForAnswer(from: "\u{201C}Share\u{201D}")
    await settle("the patience runs") { patience.asked == 1 }
    patience.elapse()
    await settle("the words") { notice.text != nil }
    XCTAssertEqual(notice.text, "Waiting for \u{201C}Share\u{201D}.")

    let turn = notice.waiting(for: "\u{201C}Share\u{201D}")
    XCTAssertEqual(
      notice.text, "Waiting for \u{201C}Share\u{201D}. Other files on it are still being read.")

    turn()
    XCTAssertEqual(notice.text, "Waiting for \u{201C}Share\u{201D}.")

    answer()
    XCTAssertNil(notice.text)
  }

  /// Catches a wait that ended in time and still brings the words up.
  func testAWaitThatEndsInTimeSaysNothing() async {
    let patience = Patience()
    var said: [String] = []
    let notice = notice(patience) { said.append($0) }

    let over = notice.waiting(for: "\u{201C}Share\u{201D}")
    await settle("the patience runs") { patience.asked == 1 }
    over()
    patience.elapse()

    for _ in 0..<100 { await Task.yield() }

    XCTAssertNil(notice.text)
    XCTAssertEqual(said, [])
  }
}
