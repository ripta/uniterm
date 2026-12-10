import XCTest

@testable import ImageViewerModel

final class PaneQueueAndBackdropTests: XCTestCase {
  private func request(_ id: UInt32, _ kind: DecodeRequest.Kind = .still) -> DecodeRequest {
    DecodeRequest(id: id, source: 1, maxPixel: 100, frame: 0, kind: kind)
  }

  /// Catches a hidden tab's request going before the selected tab's. With a hidden still and a
  /// selected tile waiting, the tile goes first and the still after.
  func testTheSelectedChannelGoesBeforeAHiddenOne() {
    var queue = PaneRequestQueue()

    queue.selected = 2

    XCTAssertNotNil(queue.submit(request(1), channel: 2))
    XCTAssertNil(queue.submit(request(2), channel: 1))
    XCTAssertNil(queue.submit(request(3, .tile), channel: 2))

    XCTAssertEqual(queue.finish()?.request, request(3, .tile))
    XCTAssertEqual(queue.finish()?.request, request(2))
    XCTAssertNil(queue.finish())
    XCTAssertTrue(queue.isIdle)
  }

  /// Catches a newer request of one tab replacing a waiting request of another. Each channel keeps
  /// one waiting slot, so both requests are sent in the end.
  func testEachChannelKeepsItsOwnWaitingSlot() {
    var queue = PaneRequestQueue()

    queue.selected = 1

    _ = queue.submit(request(1), channel: 1)
    _ = queue.submit(request(2), channel: 1)
    _ = queue.submit(request(3), channel: 2)
    _ = queue.submit(request(4), channel: 1)

    XCTAssertEqual(queue.pending(of: 1), request(4), "a tab's newest request replaces its own")
    XCTAssertEqual(queue.pending(of: 2), request(3), "and never another tab's")
  }

  /// Catches a hidden channel the selected one starves. A hidden request passed over eight times
  /// goes before the selected channel's next request, so a program's `show` into a hidden tab
  /// cannot wait out its own time bound behind an animation.
  func testAHiddenRequestPassedOverTooOftenGoesNext() {
    var queue = PaneRequestQueue()

    queue.selected = 1

    _ = queue.submit(request(100), channel: 1)
    _ = queue.submit(request(200), channel: 2)

    var sent: [UInt32] = []

    for turn in 0..<PaneRequestQueue.agingBound + 2 {
      _ = queue.submit(request(UInt32(turn) + 1), channel: 1)

      guard let next = queue.finish() else { break }

      sent.append(next.request.id)
    }

    XCTAssertEqual(sent.firstIndex(of: 200), PaneRequestQueue.agingBound)
  }

  /// Catches the aging count restarting when a hidden tab replaces its own waiting request.
  func testReplacingAWaitingRequestKeepsItsPlaceInLine() {
    var queue = PaneRequestQueue()

    queue.selected = 1

    _ = queue.submit(request(1), channel: 1)
    _ = queue.submit(request(2), channel: 2)
    _ = queue.submit(request(3), channel: 3)
    _ = queue.submit(request(4), channel: 2)

    queue.selected = nil

    XCTAssertEqual(queue.finish()?.request, request(4), "channel 2 waited first")
    XCTAssertEqual(queue.finish()?.request, request(3))
  }

  /// Catches a prefetch queued for a channel that shows more than a fit.
  func testAZoomedChannelNeverPrefetches() {
    var queue = PaneRequestQueue()

    _ = queue.submit(request(1), channel: 1)
    queue.setZoomedPastFit(true, channel: 2)

    XCTAssertNil(queue.submit(request(2, .prefetch), channel: 2))
    XCTAssertNil(queue.pending(of: 2))

    queue.setZoomedPastFit(false, channel: 2)
    _ = queue.submit(request(3, .prefetch), channel: 2)
    XCTAssertEqual(queue.pending(of: 2), request(3, .prefetch))

    queue.setZoomedPastFit(true, channel: 2)
    XCTAssertNil(queue.pending(of: 2), "turning the zoom on drops a waiting prefetch")
  }

  /// Catches a closed tab's waiting request still being sent, and its decode in flight being
  /// forgotten while the helper still runs it.
  func testRemovingAChannelDropsItsWaitingRequestAndKeepsTheOneInFlight() {
    var queue = PaneRequestQueue()

    _ = queue.submit(request(1), channel: 1)
    _ = queue.submit(request(2), channel: 1)
    queue.remove(channel: 1)

    XCTAssertEqual(queue.inFlight?.request, request(1))
    XCTAssertNil(queue.pending(of: 1))
    XCTAssertNil(queue.finish())
  }

  /// Catches backdrops that give way in the wrong order. The tab selected longest ago releases
  /// first, whatever order the tabs registered in.
  @MainActor
  func testHiddenBackdropsReleaseLeastRecentlySelectedFirst() {
    let registry = HiddenBackdrops()
    let tabs = (0..<3).map { _ in NSObject() }
    let stamps = tabs.map { _ in registry.stamp() }
    var released: [Int] = []

    for index in [2, 0, 1] {
      registry.register(tabs[index], stamp: stamps[index]) { released.append(index) }
    }

    XCTAssertTrue(registry.releaseOldest())
    XCTAssertTrue(registry.releaseOldest())
    XCTAssertTrue(registry.releaseOldest())
    XCTAssertFalse(registry.releaseOldest())
    XCTAssertEqual(released, [0, 1, 2])
  }

  /// Catches a selected tab whose backdrop is still offered for release.
  @MainActor
  func testAnUnregisteredBackdropIsNeverReleased() {
    let registry = HiddenBackdrops()
    let tab = NSObject()
    var released = false

    registry.register(tab, stamp: registry.stamp()) { released = true }
    registry.unregister(tab)

    XCTAssertFalse(registry.releaseOldest())
    XCTAssertFalse(released)
  }

  /// Catches two tabs of one pane sharing a handle number, which a `wait` could not tell apart.
  func testTablesThatShareNumbersNeverRepeatAHandle() {
    let numbers = HandleNumbers()
    var first = ImageHandleTable(numbers: numbers)
    var second = ImageHandleTable(numbers: numbers)

    let ids = [
      first.open(.show), second.open(.show), first.open(.zoom), second.open(.step),
    ]

    XCTAssertEqual(Set(ids.compactMap { $0 }).count, 4)
    XCTAssertNil(first.entry(second.entries[0].id))
  }
}
