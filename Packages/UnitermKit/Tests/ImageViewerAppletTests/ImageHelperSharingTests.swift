import ImageTestSupport
import ImageViewerModel
import ImageWire
import XCTest

@testable import ImageViewerApplet

/// Drives two tabs' clients on one connection against a real helper. Each test names the way a pane
/// with several tabs would go wrong if the tabs did not share the helper well.
@MainActor
final class ImageHelperSharingTests: XCTestCase {
  private var folder: URL!
  private var clients: [ImageHelperClient] = []

  override func setUp() async throws {
    folder = try ImageFixtures.makeFolder()
  }

  override func tearDown() async throws {
    for client in clients { client.shutdown() }

    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private func makePair() -> (ImageHelperClient, EventLog, ImageHelperClient, EventLog) {
    let first = ImageHelperClient(
      settings: Harness.settings(), budget: ImageHelperBudget(limit: 8 << 30, floor: 1 << 30))
    let second = ImageHelperClient(connection: first.connection)

    clients = [first, second]

    return (first, EventLog(first), second, EventLog(second))
  }

  private func isOpened(_ event: HelperEvent) -> Bool {
    if case .opened = event { return true }

    return false
  }

  private func isImage(_ event: HelperEvent) -> Bool {
    if case .image = event { return true }

    return false
  }

  /// Catches a tab that starts a helper of its own. Two tabs of a pane decode through one process,
  /// and each hears only the reply to its own open.
  func testTabsOfOnePaneShareOneHelperProcess() async throws {
    let (first, firstLog, second, secondLog) = makePair()

    first.open(try openedFile(ImageFixtures.png(width: 200, height: 100), in: folder))
    second.select()
    second.open(
      try openedFile(ImageFixtures.png(width: 80, height: 40), named: "b.png", in: folder))

    await firstLog.until(isOpened)
    await secondLog.until(isOpened)

    XCTAssertEqual(first.processID, second.processID)
    XCTAssertEqual(first.activePumps, 1)
    XCTAssertEqual(firstLog.opened?.width, 200)
    XCTAssertEqual(secondLog.opened?.width, 80)

    first.decode(maxPixel: 0, frame: 0, kind: .still)
    await firstLog.until(isImage)

    XCTAssertEqual(firstLog.images.count, 1)
    XCTAssertTrue(secondLog.images.isEmpty, "a tab never receives another tab's pixels")
  }

  /// Catches a hidden tab's open going to the helper while the selected tab's first decode is
  /// outstanding. With the open held, the helper cannot drop the selected tab's source before its
  /// still runs. The open goes once the still has been answered.
  func testAHiddenTabsOpenWaitsForTheSelectedTabsStill() async throws {
    let (first, firstLog, second, secondLog) = makePair()

    first.open(try openedFile(ImageFixtures.png(width: 200, height: 100), in: folder))
    await firstLog.until(isOpened)

    first.decode(maxPixel: 0, frame: 0, kind: .still)

    let source = second.open(
      try openedFile(ImageFixtures.png(width: 80, height: 40), named: "b.png", in: folder))

    XCTAssertNotNil(source, "the ID comes back at once")
    XCTAssertEqual(first.connection.deferredOpenCount, 1)
    XCTAssertFalse(second.holds(source: try XCTUnwrap(source)))

    await secondLog.until(isOpened)

    XCTAssertEqual(first.connection.deferredOpenCount, 0)
    XCTAssertEqual(firstLog.images.count, 1)
    XCTAssertEqual(secondLog.opened?.source, source)
  }

  /// Catches the selected tab's open waiting behind another tab. Selecting a tab sends the opens it
  /// held at once.
  func testSelectingATabSendsItsHeldOpens() async throws {
    let (first, firstLog, second, secondLog) = makePair()

    first.open(try openedFile(ImageFixtures.png(width: 200, height: 100), in: folder))
    await firstLog.until(isOpened)

    first.decode(maxPixel: 0, frame: 0, kind: .still)
    second.open(
      try openedFile(ImageFixtures.png(width: 80, height: 40), named: "b.png", in: folder))

    XCTAssertEqual(first.connection.deferredOpenCount, 1)

    second.select()

    XCTAssertEqual(first.connection.deferredOpenCount, 0)

    await secondLog.until(isOpened)
  }

  /// Catches a mirror that says the helper holds a source the helper already dropped. Five opens in
  /// a row push the first out of the helper's four. The first's reply then arrives for a source the
  /// mirror no longer keeps, so the client says it is gone and the tab learns that.
  func testASourceDroppedBeforeItsReplyIsNotMirroredAsHeld() async throws {
    let (first, firstLog, _, _) = makePair()
    var sources: [UInt32] = []

    for index in 0...ImageProtocol.retainedSources {
      let file = try openedFile(ImageFixtures.png(), named: "p\(index).png", in: folder)

      sources.append(try XCTUnwrap(first.open(file)))
    }

    await firstLog.until { event in
      if case .opened(let info) = event { return info.source == sources.last }

      return false
    }

    XCTAssertFalse(first.holds(source: sources[0]), "the helper dropped it")
    XCTAssertTrue(first.holds(source: try XCTUnwrap(sources.last)))
    XCTAssertTrue(firstLog.events.contains(.sourcesLost))
  }

  /// Catches a crash that blames the wrong tab. The helper dies decoding the second tab's file. The
  /// second tab is told why, the first learns only that its sources are gone, and a later open
  /// starts a fresh helper both tabs use.
  func testACrashNamesTheTabWhoseDecodeWasLostAndLeavesTheOtherQuiet() async throws {
    let (first, firstLog, second, secondLog) = makePair()

    first.open(try openedFile(ImageFixtures.png(), named: "ok.png", in: folder))
    await firstLog.until(isOpened)

    second.open(try openedFile(ImageFixtures.fault("crash"), named: "crash.png", in: folder))
    await secondLog.until(isOpened)

    let crashed = first.processID

    second.decode(maxPixel: 0, frame: 0, kind: .still)

    await secondLog.until { if case .ended = $0 { return true } else { return false } }
    await firstLog.until { $0 == .sourcesLost }

    XCTAssertNotNil(secondLog.ended)
    XCTAssertNil(firstLog.ended, "the first tab is never shown an error for the other's file")
    XCTAssertNil(first.source, "the helper's sources are gone")

    first.open(try openedFile(ImageFixtures.png(), named: "again.png", in: folder))
    await firstLog.until { _ in firstLog.events.filter(self.isOpened).count == 2 }

    XCTAssertNotEqual(first.processID, crashed)
    XCTAssertEqual(first.processID, second.processID)
  }

  /// Catches a closed tab ending the helper the other tabs use. The helper ends with its last tab.
  func testTheHelperEndsWithItsLastTab() async throws {
    let (first, firstLog, second, _) = makePair()

    first.open(try openedFile(ImageFixtures.png(), in: folder))
    await firstLog.until(isOpened)

    second.shutdown()

    XCTAssertTrue(first.isRunning)

    first.shutdown()

    XCTAssertFalse(first.isRunning)
  }
}
