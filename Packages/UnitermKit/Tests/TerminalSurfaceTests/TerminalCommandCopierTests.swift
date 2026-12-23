import AppKit
import XCTest
import os

@testable import TerminalSurface

/// How a copy gathers its pieces and when it writes. The reader is scripted, so these say nothing of
/// what a terminal holds, which `TerminalCommandTests` reads from real shells.
@MainActor
final class TerminalCommandCopierTests: XCTestCase {
  private var pasteboard: NSPasteboard!

  override func setUp() async throws {
    pasteboard = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))
    pasteboard.clearContents()
    pasteboard.setString("before", forType: .string)
  }

  override func tearDown() async throws {
    pasteboard.releaseGlobally()
  }

  private let number = TerminalCommandNumber(rawValue: 1)

  private enum NewerCopy: Sendable {
    case waits
    case reads
  }

  private var clipboard: String? { pasteboard.string(forType: .string) }

  private func piece(_ text: String, next: UInt64 = 0, trimmed: Bool = false)
    -> Result<TerminalCommandText, TerminalCommandReadError>
  {
    .success(
      TerminalCommandText(
        text: text, next: next == 0 ? nil : TerminalCommandReadPosition(rawValue: next),
        isTrimmed: trimmed))
  }

  private func copy(
    _ reader: ScriptedReader, part: TerminalCommandPart = .output,
    with copier: TerminalCommandCopier? = nil
  ) async -> TerminalCommandCopyOutcome {
    let copier = copier ?? TerminalCommandCopier(pasteboard: pasteboard)

    return await copier.copy(number, part: part, from: reader).value
  }

  /// Catches pieces joined out of order or twice, and blank lines left at the end. Blank lines in
  /// the middle stay.
  func testPiecesAreJoinedAndTrailingBlankLinesLeftOut() async {
    let reader = ScriptedReader([piece("one\n\n", next: 1), piece("two\n\n\n")])

    let outcome = await copy(reader)

    XCTAssertEqual(outcome, .copied(trimmed: false))
    XCTAssertEqual(clipboard, "one\n\ntwo")
    XCTAssertEqual(reader.asked.map { $0?.rawValue }, [nil, 1])
  }

  /// Catches an output whose start is gone copied with no word said.
  func testAnOutputTrimmedFromTheStartSaysSo() async {
    let outcome = await copy(ScriptedReader([piece("left\n", trimmed: true)]))

    XCTAssertEqual(outcome, .copied(trimmed: true))
    XCTAssertEqual(clipboard, "left")
  }

  /// Catches the text already gathered kept when scrollback dropped the row to go on from. The
  /// piece after that starts again at the oldest row left, so keeping the earlier text repeats it.
  func testAPieceThatStartsAgainDropsWhatWasGathered() async {
    let reader = ScriptedReader([
      piece("one\ntwo\n", next: 1), piece("two\nthree\n", next: 2, trimmed: true),
      piece("four\n"),
    ])

    let outcome = await copy(reader)

    XCTAssertEqual(outcome, .copied(trimmed: true))
    XCTAssertEqual(clipboard, "two\nthree\nfour")
  }

  /// Catches an output of nothing, or only blank lines, that empties the clipboard.
  func testAnOutputOfNothingWritesNothing() async {
    for text in ["", "\n\n\n"] {
      let outcome = await copy(ScriptedReader([piece(text)]))

      XCTAssertEqual(outcome, .nothingToCopy)
      XCTAssertEqual(clipboard, "before")
    }
  }

  /// Catches a failed read that writes what it had, and one reported as something else.
  func testAReadThatFailsWritesNothing() async {
    for (error, expected) in [
      (TerminalCommandReadError.gone, TerminalCommandCopyOutcome.gone),
      (.lineUnknown, .lineUnknown), (.failed, .failed),
    ] {
      let outcome = await copy(ScriptedReader([piece("part\n", next: 1), .failure(error)]))

      XCTAssertEqual(outcome, expected)
      XCTAssertEqual(clipboard, "before", "\(error)")
    }
  }

  /// Catches a copy that overwrites what the user copied after asking for it.
  func testAClipboardWrittenSinceTheCopyBeganIsLeftAlone() async {
    let reader = ScriptedReader([piece("output\n")])
    let gate = reader.holdFirstRead()
    let copier = TerminalCommandCopier(pasteboard: pasteboard)
    let copying = copier.copy(number, part: .output, from: reader)

    await gate.reached()
    pasteboard.clearContents()
    pasteboard.setString("later", forType: .string)
    gate.release()
    let outcome = await copying.value

    XCTAssertEqual(outcome, .clipboardChanged)
    XCTAssertEqual(clipboard, "later")
  }

  /// Catches an older copy that writes over a newer one, or goes on reading once replaced. It also
  /// catches a newer copy that reads while the older one still does, whose late first piece would
  /// take the terminal's one place from it.
  ///
  /// It proves that the copier calls its wait before the newer read. It does not prove that the
  /// default wait awaits the older reading, since the test passes a wait of its own. Telling that a
  /// wait did not return early takes a time limit.
  func testANewerCopyCancelsTheOlder() async {
    let old = ScriptedReader([piece("old\n", next: 1), piece("rest\n")])
    let new = ScriptedReader([piece("new\n")])
    let gate = old.holdFirstRead()
    let (progress, continuation) = AsyncStream.makeStream(of: NewerCopy.self)
    let copier = TerminalCommandCopier(
      pasteboard: pasteboard,
      awaitPrevious: { previous in
        continuation.yield(.waits)
        _ = await previous.value
      })
    let first = copier.copy(number, part: .output, from: old)

    await gate.reached()
    new.onNextRead { continuation.yield(.reads) }
    let second = copier.copy(number, part: .output, from: new)

    // The older read is still held. The newer copy either starts to wait for it or reads beside it,
    // and whichever it does first says which.
    var steps = progress.makeAsyncIterator()
    let step = await steps.next()
    XCTAssertEqual(step, .waits, "the newer copy read beside the older one")
    gate.release()

    let outcomes = (await first.value, await second.value)

    XCTAssertEqual(outcomes.0, .superseded)
    XCTAssertEqual(outcomes.1, .copied(trimmed: false))
    XCTAssertEqual(clipboard, "new")
    XCTAssertEqual(old.asked.count, 1, "the replaced copy went on reading")
  }

  /// Catches a copier that keeps the text of a finished copy, which can be as large as the scrollback,
  /// until the next one.
  func testAFinishedCopysTextIsLetGo() async {
    let copier = TerminalCommandCopier(pasteboard: pasteboard)

    let outcome = await copy(ScriptedReader([piece("output\n")]), with: copier)

    XCTAssertEqual(outcome, .copied(trimmed: false))
    XCTAssertFalse(copier.keepsText)
  }

  /// Catches a piece read on the main thread, which an output as large as the scrollback would stall.
  func testEveryPieceIsReadOffTheMainThread() async {
    let reader = ScriptedReader([piece("one\n", next: 1), piece("two\n")])

    let outcome = await copy(reader)

    XCTAssertEqual(outcome, .copied(trimmed: false))
    XCTAssertEqual(reader.readOnMain, [false, false])
  }

  /// Catches a write after the session closed, whether it closed during the read or after the last
  /// piece.
  func testAClosedSessionWritesNothing() async {
    for closesDuringTheRead in [true, false] {
      let reader = ScriptedReader(
        closesDuringTheRead ? [piece("one\n", next: 1), .failure(.gone)] : [piece("one\n")])
      let gate = reader.holdFirstRead()
      let copier = TerminalCommandCopier(pasteboard: pasteboard)
      let copying = copier.copy(number, part: .output, from: reader)

      await gate.reached()
      reader.close()
      gate.release()
      let outcome = await copying.value

      XCTAssertEqual(outcome, .closed)
      XCTAssertEqual(clipboard, "before")
    }
  }

  // MARK: The gate

  /// Catches a close that returns while a call is still inside the object, which the caller then
  /// frees under it, and a call that runs once the close has returned.
  func testCloseWaitsForTheCallInFlight() async {
    let gate = HandleGate(7)
    let inside = DispatchSemaphore(value: 0)
    let leave = DispatchSemaphore(value: 0)
    let finished = OSAllocatedUnfairLock(initialState: false)
    let closed = OSAllocatedUnfairLock(initialState: false)

    let call = Task.detached {
      _ = gate.withHandle { _ in
        inside.signal()
        leave.wait()
        finished.withLock { $0 = true }
      }
    }

    await signalled(inside)

    let close = Task.detached {
      gate.close()
      closed.withLock { $0 = true }
      return finished.withLock { $0 }
    }

    // Marked before the wait, so the close is on its way or already waiting.
    while !gate.isClosed { await Task.yield() }

    XCTAssertFalse(closed.withLock { $0 }, "close returned with a call inside")
    leave.signal()

    let sawTheCallFinish = await close.value
    await call.value

    XCTAssertTrue(sawTheCallFinish)
    XCTAssertNil(gate.withHandle { $0 })
  }
}

/// Waits for a semaphore on a queue of its own, so no task's thread blocks on it.
private func signalled(_ semaphore: DispatchSemaphore) async {
  await withCheckedContinuation { continuation in
    DispatchQueue.global().async {
      semaphore.wait()
      continuation.resume()
    }
  }
}

/// Answers each read with the next scripted piece. It can hold the first read until the test lets it
/// go on.
private final class ScriptedReader: TerminalCommandReader, @unchecked Sendable {
  final class Hold: Sendable {
    private let arrived = DispatchSemaphore(value: 0)
    private let gate = DispatchSemaphore(value: 0)

    func reached() async {
      await signalled(arrived)
    }

    func release() { gate.signal() }

    fileprivate func block() {
      arrived.signal()
      gate.wait()
    }
  }

  private struct State {
    var answers: [Result<TerminalCommandText, TerminalCommandReadError>]
    var asked: [TerminalCommandReadPosition?] = []
    var hold: Hold?
    var onNextRead: (@Sendable () -> Void)?
    var readOnMain: [Bool] = []
    var closed = false
  }

  private let state: OSAllocatedUnfairLock<State>

  init(_ answers: [Result<TerminalCommandText, TerminalCommandReadError>]) {
    state = OSAllocatedUnfairLock(uncheckedState: State(answers: answers))
  }

  func holdFirstRead() -> Hold {
    let hold = Hold()
    state.withLockUnchecked { $0.hold = hold }
    return hold
  }

  /// Runs `action` at the start of the next read.
  func onNextRead(_ action: @escaping @Sendable () -> Void) {
    state.withLockUnchecked { $0.onNextRead = action }
  }

  var asked: [TerminalCommandReadPosition?] { state.withLockUnchecked { $0.asked } }

  var readOnMain: [Bool] { state.withLockUnchecked { $0.readOnMain } }

  var isClosed: Bool { state.withLockUnchecked { $0.closed } }

  func close() { state.withLockUnchecked { $0.closed = true } }

  func read(
    _ number: TerminalCommandNumber, part: TerminalCommandPart,
    from position: TerminalCommandReadPosition?, maxRows: Int
  ) -> Result<TerminalCommandText, TerminalCommandReadError> {
    let onMain = Thread.isMainThread
    let (answer, hold) = state.withLockUnchecked { state in
      state.asked.append(position)
      state.readOnMain.append(onMain)
      state.onNextRead?()
      state.onNextRead = nil
      let hold = state.hold
      state.hold = nil
      return (state.answers.isEmpty ? .failure(.gone) : state.answers.removeFirst(), hold)
    }

    hold?.block()

    return answer
  }
}
