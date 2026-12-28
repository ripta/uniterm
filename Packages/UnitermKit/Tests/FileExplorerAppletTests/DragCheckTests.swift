import Foundation
import LookupPool
import LookupTestSupport
import LookupWire
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// The look at a drag's files, over lookups that answer when the test says.
final class DragCheckTests: XCTestCase {
  private let folder = LookupPath("/s")!

  private func check(
    _ looking: ScriptedLooking, names: [String] = ["a", "b", "c"],
    waiting: @escaping DragWaiting
  ) -> DragCheck {
    DragCheck(
      looking: looking, folder: folder, names: names.map { Data($0.utf8) }, patience: 30,
      waiting: waiting)
  }

  /// Waits until the check has its answer, which the test's script gives it at once.
  private let answered: DragWaiting = { done, _ in
    XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
  }

  /// A deadline that the test has passed by the time it waits.
  private let passed: DragWaiting = { _, _ in }

  /// Catches a drag's lookups that a pane would wait for, that would take any place of the drive, or
  /// that go where a link does not lead.
  func testEachLookupAsksAsADragAndWithNoPane() {
    let looking = ScriptedLooking { lookup in
      if case .reach = lookup { return .yes(.reached(at: LookupPath("/r")!, elsewhere: [0, 2])) }

      return .yes(.info(.folder, at: LookupPath("/r")!))
    }

    XCTAssertEqual(check(looking, waiting: answered).wait(), .answered)
    XCTAssertEqual(looking.asked, ["reach /s", "info /r/a", "info /r/c"])
    XCTAssertEqual(looking.askers, [.noPane, .noPane, .noPane])
    XCTAssertEqual(looking.priorities, [.drag, .drag, .drag])
  }

  /// Catches a failure that says nothing about a file passing for an answer, or blamed on another.
  func testALookupThatCouldNotBeMadeRefusesAndNamesItsRow() {
    let looking = ScriptedLooking { lookup in
      if case .reach = lookup { return .yes(.reached(at: LookupPath("/s")!, elsewhere: [1])) }

      return .unchecked(.failed(EIO))
    }

    XCTAssertEqual(
      check(looking, waiting: answered).wait(), .unchecked(.failed(EIO), .rows([1])))
  }

  /// Catches a name the helper could not look at laid to the folder, or passing for an answer.
  func testANameTheHelperCouldNotLookAtRefusesAndIsNamed() {
    let looking = ScriptedLooking { _ in .yes(.unreached(row: 2, code: EIO)) }

    XCTAssertEqual(
      check(looking, waiting: answered).wait(), .unchecked(.failed(EIO), .rows([2])))
  }

  /// Catches a drive already known not to answer worded as a failure of its own.
  func testADriveKnownNotToAnswerIsLate() {
    let looking = ScriptedLooking { _ in .unchecked(.driveNotAnswering) }

    XCTAssertEqual(check(looking, waiting: answered).wait(), .late(.folder))
  }

  /// Catches a drive's name turning a drive known not to answer into another failure.
  func testADriveKnownNotToAnswerIsLateWhenItIsNamed() {
    let looking = ScriptedLooking { _ in
      .unchecked(.onDrive("\u{201C}s\u{201D}", .driveNotAnswering))
    }

    XCTAssertEqual(check(looking, waiting: answered).wait(), .late(.folder))
  }

  /// Catches a lookup that stays out after its drag gave up, rows named that answered, and a lookup
  /// started for an answer that came after the deadline.
  func testWhatHasNotAnsweredAtTheDeadlineIsWithdrawnAndNamed() {
    let looking = ScriptedLooking { lookup in
      switch lookup {
      case .reach: .yes(.reached(at: LookupPath("/s")!, elsewhere: [0, 1, 2]))
      case .info(let path, _) where path.text == "/s/b": .yes(.info(.folder, at: path))
      default: nil
      }
    }

    let some = check(looking, waiting: passed)
    looking.waitForLookups(4)
    some.settle()

    XCTAssertEqual(some.wait(), .late(.rows([0, 2])))
    XCTAssertEqual(looking.withdrawn, 4)

    let silent = ScriptedLooking { _ in nil }
    let none = check(silent, waiting: passed)
    silent.waitForLookups(1)

    XCTAssertEqual(none.wait(), .late(.folder))
    XCTAssertEqual(silent.withdrawn, 1)

    silent.answer(.yes(.reached(at: folder, elsewhere: [0])))
    none.settle()
    XCTAssertEqual(silent.asked, ["reach /s"])
  }
}

/// Answers what its script says, and records each lookup. A script that says nothing leaves the
/// lookup unanswered.
private final class ScriptedLooking: FolderLooking, @unchecked Sendable {
  private struct State {
    var asked: [String] = []
    var askers: [LookupAsker] = []
    var priorities: [LookupPriority] = []
    var delivers: [@Sendable (LookupEvent) -> Void] = []
    var withdrawn = 0
  }

  private final class Ticket: FolderTicket {
    let onWithdraw: @Sendable () -> Void

    init(_ onWithdraw: @escaping @Sendable () -> Void) {
      self.onWithdraw = onWithdraw
    }

    func withdraw() { onWithdraw() }
    func setPriority(_ priority: LookupPriority) {}
    func skipRestartWait() {}
  }

  private let script: @Sendable (Lookup) -> LookupAnswer?
  private let state = Mutex(State())
  private let looked = DispatchSemaphore(value: 0)

  init(_ script: @escaping @Sendable (Lookup) -> LookupAnswer?) {
    self.script = script
  }

  var asked: [String] { state.withLock { $0.asked } }
  var askers: [LookupAsker] { state.withLock { $0.askers } }
  var priorities: [LookupPriority] { state.withLock { $0.priorities } }
  var withdrawn: Int { state.withLock { $0.withdrawn } }

  func look(
    up lookup: Lookup, for asker: LookupAsker, priority: LookupPriority,
    deliver: @escaping @Sendable (LookupEvent) -> Void
  ) -> any FolderTicket {
    let name =
      switch lookup {
      case .reach(let folder, _): "reach \(folder.text ?? "?")"
      case .info(let path, _): "info \(path.text ?? "?")"
      default: "other"
      }

    state.withLock {
      $0.asked.append(name)
      $0.askers.append(asker)
      $0.priorities.append(priority)
      $0.delivers.append(deliver)
    }

    if let answer = script(lookup) { deliver(.finished(answer)) }

    looked.signal()

    return Ticket { [self] in state.withLock { $0.withdrawn += 1 } }
  }

  /// Returns once that many lookups were asked for.
  func waitForLookups(_ count: Int) {
    for _ in 0..<count {
      XCTAssertEqual(looked.wait(timeout: .now() + 10), .success, "a lookup was never asked for")
    }
  }

  /// Answers the first lookup asked, whether or not it was withdrawn.
  func answer(_ answer: LookupAnswer) {
    state.withLock { $0.delivers.first }?(.finished(answer))
  }

  func settle() {}

  func makeFolderWatch(
    deliver: @escaping @Sendable (LookupWatchEvent) -> Void
  ) -> LookupWatchHandle {
    LookupPool.fake(FakeLookups(list: { _, _, _ in 0 })).makeFolderWatch(deliver: deliver)
  }

  func volume(of path: LookupPath) -> MountedVolume? { nil }
}

extension LookupInfo {
  fileprivate static var folder: LookupInfo { FakeLookups.folder("/s") }
}
