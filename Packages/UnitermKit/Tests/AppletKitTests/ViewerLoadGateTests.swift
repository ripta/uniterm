import XCTest

@testable import AppletKit

/// The gate that bounds how many reads or decodes a viewer's tabs run at once. The viewers' own
/// tests prove that they go through it. This is the one owner of its ordering rule.
@MainActor
final class ViewerLoadGateTests: XCTestCase {
  /// Catches a drop of many files that starts every read at once, and a freed slot that goes to an
  /// older hidden load while the selected tab waits. The gate runs its limit and no more, and a
  /// freed slot goes to the selected tab's load first, then to the oldest.
  func testTheLoadGateRunsItsLimitAndServesTheSelectedTabFirst() {
    let gate = ViewerLoadGate(limit: 2)
    var order: [String] = []
    var selected = "none"

    for name in ["a", "b", "c", "d", "e"] {
      gate.request(isSelected: { selected == name }, admitted: { order.append(name) })
    }

    XCTAssertEqual(order, ["a", "b"])
    XCTAssertEqual(gate.running, 2)
    XCTAssertEqual(gate.waitingCount, 3)

    selected = "e"
    gate.leave()

    XCTAssertEqual(order, ["a", "b", "e"], "a freed slot skipped the selected tab")

    selected = "none"
    gate.leave()

    XCTAssertEqual(order, ["a", "b", "e", "c"], "a freed slot skipped the oldest waiter")
    XCTAssertEqual(gate.running, 2)

    gate.leave()
    gate.leave()
    gate.leave()

    XCTAssertEqual(order, ["a", "b", "e", "c", "d"])
    XCTAssertEqual(gate.running, 0)
    XCTAssertEqual(gate.waitingCount, 0)
  }

  /// Catches a closed tab that stays in the line, and one that takes a slot on its way out, which
  /// nothing gives back.
  func testACancelledWaiterLeavesTheLineAndTakesNoSlot() async throws {
    let gate = ViewerLoadGate(limit: 1)
    try await gate.enter(isSelected: { false })

    let (waits, waiting) = AsyncStream.makeStream(of: Void.self)
    gate.onWaiting = { waiting.yield() }

    let closed = Task { @MainActor in try await gate.enter(isSelected: { false }) }
    var queued = waits.makeAsyncIterator()
    await queued.next()

    closed.cancel()

    let ended = expectation(description: "the cancelled wait ends")
    Task {
      do {
        try await closed.value
        XCTFail("a cancelled waiter was admitted")
      } catch {
        XCTAssertTrue(error is CancellationError)
      }

      ended.fulfill()
    }

    await fulfillment(of: [ended], timeout: 10)
    XCTAssertEqual(gate.waitingCount, 0)
    XCTAssertEqual(gate.running, 1)

    gate.leave()
    XCTAssertEqual(gate.running, 0)
  }
}
