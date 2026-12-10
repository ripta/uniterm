import XCTest

@testable import TableData

/// The gate that starts loads, on its own and with no file behind it. Every assertion reads a
/// count or an order, and each runs at once on the main actor.
@MainActor
final class TableLoadGateTests: XCTestCase {
  private final class Starts {
    var order: [String] = []
  }

  private func ask(
    _ gate: TableLoadGate, _ name: String, into starts: Starts, resume: Bool = false,
    selected: Bool = false
  ) -> TableLoadGate.Ticket {
    gate.request(
      isResume: resume, isSelected: { selected }, start: { starts.order.append(name) })
  }

  /// Catches a gate that lets every load start at once. With two places, the third request waits
  /// until one of the first two finishes.
  func testAtMostTheLimitOfLoadsRunAtOnce() {
    let gate = TableLoadGate(loads: 2, resumes: 1)
    let starts = Starts()

    let first = ask(gate, "a", into: starts)
    _ = ask(gate, "b", into: starts)
    _ = ask(gate, "c", into: starts)

    XCTAssertEqual(starts.order, ["a", "b"])
    XCTAssertEqual(gate.active, 2)
    XCTAssertEqual(gate.waiting, 1)

    gate.finish(first)

    XCTAssertEqual(starts.order, ["a", "b", "c"])
    XCTAssertEqual(gate.waiting, 0)
  }

  /// Catches a selected load that waits behind older hidden ones, and a finish that frees a place
  /// twice. The selected request starts first. Finishing a ticket again changes nothing.
  func testTheSelectedLoadStartsFirstAndAFinishFreesOnePlaceOnce() {
    let gate = TableLoadGate(loads: 1, resumes: 1)
    let starts = Starts()

    let running = ask(gate, "a", into: starts)
    _ = ask(gate, "hidden", into: starts)
    _ = ask(gate, "shown", into: starts, selected: true)

    gate.finish(running)
    gate.finish(running)

    XCTAssertEqual(starts.order, ["a", "shown"])
    XCTAssertEqual(gate.active, 1)
    XCTAssertEqual(gate.waiting, 1)
  }

  /// Catches a withdrawn request that still starts. A ticket finished while it waits never runs,
  /// and takes no place.
  func testAWaitingRequestCanBeWithdrawn() {
    let gate = TableLoadGate(loads: 1, resumes: 1)
    let starts = Starts()

    let running = ask(gate, "a", into: starts)
    let withdrawn = ask(gate, "b", into: starts)
    _ = ask(gate, "c", into: starts)

    gate.finish(withdrawn)
    gate.finish(running)

    XCTAssertEqual(starts.order, ["a", "c"])
  }

  /// Catches a burst of resumes when the level returns to normal. At most one resume runs at a
  /// time, and an ordinary load passes a resume that waits for the lane.
  func testOnlyOneResumeRunsAtATime() {
    let gate = TableLoadGate(loads: 4, resumes: 1)
    let starts = Starts()

    let firstResume = ask(gate, "r1", into: starts, resume: true)
    _ = ask(gate, "r2", into: starts, resume: true, selected: true)
    _ = ask(gate, "plain", into: starts)

    XCTAssertEqual(starts.order, ["r1", "plain"])
    XCTAssertEqual(gate.active, 2)
    XCTAssertEqual(gate.waiting, 1)

    gate.finish(firstResume)

    XCTAssertEqual(starts.order, ["r1", "plain", "r2"])
  }
}
