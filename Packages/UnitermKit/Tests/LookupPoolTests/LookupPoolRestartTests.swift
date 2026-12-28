import Foundation
import LookupWire
import XCTest

@testable import LookupPool

/// The wait before a drive's helper is started again after crashes in a row. Every time here is the
/// fake clock's.
final class LookupPoolRestartTests: XCTestCase {
  private let tick = Duration.milliseconds(1)

  /// Catches a helper that crashes again and again started again without end at full speed, and a
  /// wait that grows without bound.
  func testEachFurtherCrashInARowWaitsTwiceAsLongUpToEightSeconds() {
    let rig = Rig()
    let waits: [Duration] = [
      .zero, .milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(8),
      .seconds(8),
    ]

    _ = rig.info("/Volumes/share/first")

    for (index, wait) in waits.enumerated() {
      crash(rig, index)
      _ = rig.info("/Volumes/share/\(index)")

      if wait > .zero {
        rig.advance(wait - tick)
        XCTAssertEqual(rig.helpers.count, index + 1, "crash \(index + 1) started early")
        rig.advance(tick)
      }

      XCTAssertEqual(rig.helpers.count, index + 2, "crash \(index + 1) started late")
    }
  }

  /// Catches a wait that starts when a lookup is next asked and not at the crash, and one that
  /// starts a helper nothing waits for.
  func testTheWaitRunsFromTheCrashAndStartsNothingByItself() {
    let rig = Rig()

    crashIdle(rig, times: 2)
    rig.advance(.milliseconds(400))
    XCTAssertEqual(rig.helpers.count, 2)

    _ = rig.info("/Volumes/share/a")
    XCTAssertEqual(rig.helpers.count, 2)
    rig.advance(.milliseconds(100))
    XCTAssertEqual(rig.helpers.count, 3)

    crash(rig, 2)
    XCTAssertEqual(rig.helpers.count, 3, "the lookup was sent again at once")
    rig.advance(.seconds(1))
    XCTAssertEqual(rig.helpers.count, 4)
  }

  /// Catches crashes counted as in a row for ever, or forgotten although the helper had not run for
  /// long enough. A helper runs from its greeting.
  func testTheCountStartsOverOnceAHelperHasRunForTenSeconds() {
    for (runs, waits) in [(Duration.seconds(10) - tick, true), (.seconds(10), false)] {
      let rig = Rig()

      crashIdle(rig, times: 1)
      _ = rig.info("/Volumes/share/a")

      let helper = rig.greeted(1)

      rig.advance(runs)
      helper.exit()
      rig.pool.settle()

      XCTAssertEqual(rig.helpers.count, waits ? 2 : 3, "after \(runs)")
    }

    let rig = Rig()

    crashIdle(rig, times: 1)
    _ = rig.info("/Volumes/share/a")
    rig.advance(.seconds(20))
    crash(rig, 1)

    XCTAssertEqual(rig.helpers.count, 2, "the time before the greeting counted")
  }

  /// Catches one drive's crashes holding back another.
  func testAnotherDriveDoesNotWait() {
    let rig = Rig()

    crashIdle(rig, times: 2)

    let other = rig.info("/Volumes/other/a")
    let local = rig.info("/Users/a")

    XCTAssertEqual(rig.helpers.count, 4)
    XCTAssertEqual(other.all + local.all, [])
  }

  /// Catches the local disk left out of the wait.
  func testTheStartupDiskWaitsToo() {
    let rig = Rig()

    crashIdle(rig, times: 2, at: "/Users/a")
    _ = rig.info("/Users/b")

    XCTAssertEqual(rig.helpers.count, 2)
    rig.advance(.milliseconds(500))
    XCTAssertEqual(rig.helpers.count, 3)
  }

  /// Catches a helper started while the one that crashed has not exited, and one that is never
  /// started when the exit and the wait end in the other order.
  func testTheWaitAndTheEndedHelpersExitAreBothNeeded() {
    for exitsFirst in [true, false] {
      let rig = Rig()

      crashIdle(rig, times: 1)
      _ = rig.info("/Volumes/share/a")

      let helper = rig.greeted(1)

      helper.emit(.closed)

      if exitsFirst { helper.emit(.exited(SIGKILL)) } else { rig.advance(.milliseconds(500)) }

      XCTAssertEqual(rig.helpers.count, 2, "exits first: \(exitsFirst)")

      if exitsFirst { rig.advance(.milliseconds(500)) } else { helper.emit(.exited(SIGKILL)) }

      XCTAssertEqual(rig.helpers.count, 3, "exits first: \(exitsFirst)")
    }
  }

  /// Catches a request that can wait refused while a helper is started again, a terminal's check
  /// that gets around the wait, and one that is never sent afterwards.
  func testAPaneATerminalAndARequestWithNoPaneAllWait() {
    let rig = Rig()

    crashIdle(rig, times: 2)

    let asked = [
      rig.info("/Volumes/share/pane"),
      rig.info("/Volumes/share/terminal", for: .terminalCheck),
      rig.info("/Volumes/share/none", for: .noPane),
    ]

    XCTAssertEqual(rig.helpers.count, 2)
    XCTAssertEqual(asked.flatMap(\.all), [])

    rig.advance(.milliseconds(500))

    XCTAssertEqual(
      Set(rig.sent(rig.greeted(2)).map(\.summary)),
      ["info /Volumes/share/pane", "info /Volumes/share/terminal", "info /Volumes/share/none"])
  }

  /// Catches a drag that holds the main thread through a wait that is at least as long as the drag
  /// waits, and one refused after a first crash, which has no wait.
  func testADragIsRefusedRatherThanKeptThroughAWait() {
    let rig = Rig()

    // The fifth waits for a place, so it is refused from the queue.
    let out = (0..<5).map { drag(rig, "/Volumes/share/d\($0)") }

    crash(rig, 0)
    XCTAssertEqual(out.flatMap(\.all), [], "a first crash refused a drag")

    crash(rig, 1)
    XCTAssertEqual(out.map(\.all), Array(repeating: ["unchecked restarting"], count: 5))

    XCTAssertEqual(drag(rig, "/Volumes/share/late").all, ["unchecked restarting"])
    rig.advance(.milliseconds(500))
    XCTAssertEqual(rig.helpers.count, 2, "a refused drag started a helper")
  }

  /// Catches a wait got around by leaving the folder and asking again.
  func testAWithdrawnLookupAskedAgainStillWaits() {
    let rig = Rig()

    crashIdle(rig, times: 2)

    for _ in 0..<3 { rig.withdraw(rig.info("/Volumes/share/a")) }

    _ = rig.info("/Volumes/share/a")
    XCTAssertEqual(rig.helpers.count, 2)
    rig.advance(.milliseconds(500))
    XCTAssertEqual(rig.helpers.count, 3)
  }

  /// Catches the user's own request held by the wait, one that forgets the crashes, and a request
  /// whose link leads to a drive that waits.
  func testALookupTheUserAskedForByNameDoesNotWait() {
    let rig = Rig()

    crashIdle(rig, times: 2)

    let asked = rig.info("/Volumes/share/a")

    asked.ticket?.skipRestartWait()
    XCTAssertEqual(rig.helpers.count, 3)

    crash(rig, 2)
    rig.advance(.seconds(1) - tick)
    XCTAssertEqual(rig.helpers.count, 3, "the crashes were forgotten")

    let linked = rig.info("/Users/link")

    linked.ticket?.skipRestartWait()

    let local = rig.greeted(3)

    local.reply(
      .info(
        request: rig.sent(local)[0].request,
        info: .fake(.link, target: "/Volumes/share/target")))

    XCTAssertEqual(rig.helpers.count, 5, "the link's drive still waited")
  }

  /// Catches a request that says from the start that the user asked for it, as a Try Again does,
  /// held by the wait all the same.
  func testALookupStartedAsTheUsersOwnDoesNotWait() throws {
    let rig = Rig()

    crashIdle(rig, times: 2)

    _ = rig.pool.start(
      .info(try XCTUnwrap(LookupPath("/Volumes/share/a")), followsLink: true), for: .noPane,
      skippingRestartWait: true
    ) { _ in }

    XCTAssertEqual(rig.helpers.count, 3)
  }

  /// Catches calls held for a drive that is gone until its wait is over, and a share mounted again
  /// held by what the old one did.
  func testAnUnmountDuringAWaitMovesWhatWaitsAtOnce() {
    let rig = Rig()

    crashIdle(rig, times: 2)

    let held = rig.info("/Volumes/share/a")

    rig.mounts.table = [.root, .data]

    _ = rig.info("/Users/b")

    let local = rig.greeted(2)

    XCTAssertEqual(
      Set(rig.sent(local).map(\.summary)), ["info /Volumes/share/a", "info /Users/b"])
    XCTAssertEqual(held.all, [])

    rig.mounts.table = [.root, .data, .share]
    _ = rig.info("/Users/c")
    _ = rig.info("/Volumes/share/d")

    XCTAssertEqual(rig.helpers.count, 4)
  }

  /// Catches a quit that leaves a wait to start a helper.
  func testQuitDuringAWaitStartsNothing() {
    let rig = Rig()

    crashIdle(rig, times: 2)

    let held = rig.info("/Volumes/share/a")

    rig.pool.endAll()
    rig.advance(.seconds(10))

    XCTAssertEqual(held.all, ["unchecked quitting"])
    XCTAssertEqual(rig.helpers.count, 2)
  }

  /// Catches a helper that never served, or one uniterm ended on purpose, counted as a crash, and
  /// one that clears the crashes before it.
  func testOnlyACrashOfAHelperThatServedCounts() {
    let rig = Rig()

    crashIdle(rig, times: 1)
    _ = rig.info("/Volumes/share/never")
    rig.helpers[1].exit()
    rig.pool.settle()

    let stuck = rig.info("/Volumes/share/stuck")

    XCTAssertEqual(rig.helpers.count, 3)

    let third = rig.greeted(2)

    rig.withdraw(stuck)
    rig.advance(LookupPoolLimits().stuckAfter)
    XCTAssertTrue(third.isKilled)
    third.exit()

    _ = rig.info("/Volumes/share/a")
    XCTAssertEqual(rig.helpers.count, 4, "an ended helper started a wait")

    crash(rig, 3)
    rig.advance(.milliseconds(500) - tick)
    XCTAssertEqual(rig.helpers.count, 4)
    rig.advance(tick)
    XCTAssertEqual(rig.helpers.count, 5, "it was not the second crash in a row")
  }

  // MARK: Support

  private func crash(_ rig: Rig, _ index: Int) {
    rig.greeted(index).exit()
    rig.pool.settle()
  }

  /// Ends helpers that hold no lookup, so nothing is sent again. The drive's wait is over after
  /// each but the last.
  private func crashIdle(_ rig: Rig, times: Int, at path: String = "/Volumes/share/idle") {
    var wait = Duration.zero

    for _ in 0..<times {
      rig.advance(wait)

      let count = rig.helpers.count
      let found = rig.info(path)
      let helper = rig.greeted(count)

      helper.reply(.info(request: rig.sent(helper)[0].request, info: .fake()))
      rig.pool.settle()
      XCTAssertEqual(found.all.count, 1)
      helper.exit()
      rig.pool.settle()

      wait = wait == .zero ? .milliseconds(500) : wait * 2
    }
  }

  private func drag(_ rig: Rig, _ folder: String) -> Recorder {
    rig.ask(
      .reach(in: LookupPath(folder)!, names: [Data("a".utf8)]), for: .noPane, priority: .drag)
  }
}
