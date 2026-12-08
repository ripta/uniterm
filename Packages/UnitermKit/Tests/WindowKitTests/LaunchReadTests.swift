import AppKit
import AppletKit
import BrowserModel
import LayoutKit
import PaneModel
import XCTest

@testable import BrowserApplet
@testable import WindowKit

/// A values log that a read thread and the main thread both touch.
private final class Log<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [Value] = []

  func add(_ value: Value) {
    lock.lock()
    stored.append(value)
    lock.unlock()
  }

  var values: [Value] {
    lock.lock()
    defer { lock.unlock() }

    return stored
  }
}

/// Holds the read thread at its hold point until the test releases it.
private final class ReadHold: @unchecked Sendable {
  let arrived = XCTestExpectation(description: "the read reached its hold")
  private let released = DispatchSemaphore(value: 0)

  var hold: @Sendable () -> Void {
    { [self] in
      arrived.fulfill()
      released.wait()
    }
  }

  func release() {
    released.signal()
  }
}

/// The off-main half of the launch: where it runs, what it moves, and what a quit during it leaves.
@MainActor
final class LaunchReadTests: XCTestCase {
  private var directory: URL!

  override func setUp() async throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-launch-read-\(UUID().uuidString)", isDirectory: true)
    MainThreadDecodeProbe.reset()
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private var layoutFile: URL { directory.appendingPathComponent("layout.json") }
  private var markerFile: URL { directory.appendingPathComponent("launch.marker") }

  private func plant(_ layout: SavedLayout) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try LayoutCodec.encode(layout).write(to: layoutFile)
  }

  private func plantMarker(_ count: Int) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("\(count)\n".utf8).write(to: markerFile)
  }

  private func marker() -> String? {
    (try? Data(contentsOf: markerFile)).map {
      String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }

  private func keptAside() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter {
      $0.hasPrefix("layout.aside-")
    }
  }

  private func fixture(
    restorers: [AppletRestoration] = [], readHold: @escaping @Sendable () -> Void = {}
  ) -> LaunchFixture {
    let fixture = LaunchFixture(directory: directory, restorers: restorers, readHold: readHold)
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private let oneWindow = SavedLayout(windows: [savedWindow(tree: savedPane(1, "a"))])

  // MARK: Where the read runs

  /// Catches a read that runs on the main thread, on a secondary thread's default stack, or in a
  /// step that returns to the main thread. It cannot prove that no step ever blocks on the main
  /// thread. Review of the registered steps covers that.
  func testTheReadAndEveryStepRunOffTheMainThreadWithAtLeastTheMainThreadsStack() async throws {
    try plant(oneWindow)

    let holdThreads = Log<Bool>()
    let holdStacks = Log<Int>()
    let stepThreads = Log<Bool>()

    let probe = AppletRestoration(
      typeID: "probed",
      step: { _ -> Int in
        stepThreads.add(Thread.isMainThread)
        return 0
      },
      build: { _ in FakeApplet() })

    try plant(
      SavedLayout(windows: [
        savedWindow(
          tree: .pane(
            id: NodeID(rawValue: 1),
            applet: AppletDescription(type: "probed", version: 1, payload: .null)))
      ]))

    let main = Thread.main.stackSize
    let launch = fixture(
      restorers: [probe],
      readHold: {
        holdThreads.add(Thread.isMainThread)
        holdStacks.add(Thread.current.stackSize)
      })

    let outcome = try await launch.launched()

    XCTAssertEqual(outcome, .restored(windows: 1))
    XCTAssertEqual(holdThreads.values, [false])
    XCTAssertEqual(stepThreads.values, [false])
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(holdStacks.values.first), main)
    XCTAssertEqual(
      MainThreadDecodeProbe.count, 0, "no layout decode and no typed decode ran on the main thread")
  }

  /// Catches a probe that counts nothing. A step run on the main thread must register, or the
  /// zero above proves nothing.
  func testTheProbeCountsADecodeOnTheMainThread() throws {
    let restorers = AppletRestorers.testing { _ in FakeApplet() }

    _ = restorers.prepare(AppletDescription(type: "any", version: 1, payload: .null))

    XCTAssertEqual(MainThreadDecodeProbe.count, 1)
  }

  /// Catches a marker written after the applets' steps, which would let a payload whose decode
  /// crashes escape the crash bound. The step reads the marker as the launch left it.
  func testTheLaunchMarkerIsWrittenBeforeAnyStepRuns() async throws {
    let seen = Log<String>()
    let markerFile = markerFile

    let probe = AppletRestoration(
      typeID: "probed",
      step: { _ -> Int in
        seen.add(
          (try? Data(contentsOf: markerFile)).map {
            String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
          } ?? "none")
        return 0
      },
      build: { _ in FakeApplet() })

    try plant(
      SavedLayout(windows: [
        savedWindow(
          tree: .pane(
            id: NodeID(rawValue: 1),
            applet: AppletDescription(type: "probed", version: 1, payload: .null)))
      ]))
    try plantMarker(1)

    _ = try await fixture(restorers: [probe]).launched()

    XCTAssertEqual(seen.values, ["2"])
  }

  /// Catches a read thread whose stack is too small for the deepest document the codec accepts.
  /// It finds that depth, then launches a layout of exactly that depth. A small stack would crash
  /// the process, and it cannot show a gain over a larger stack than the main thread's.
  func testALayoutAtTheCodecsDeepestNestingDecodesOnTheReadThread() async throws {
    func layout(depth: Int) -> SavedLayout {
      var payload = JSONValue.null

      for _ in 0..<depth {
        payload = .array([payload])
      }

      return SavedLayout(windows: [
        savedWindow(
          tree: .pane(
            id: NodeID(rawValue: 1),
            applet: AppletDescription(type: "deep", version: 1, payload: payload)))
      ])
    }

    func accepted(_ depth: Int) -> Bool {
      guard let data = try? LayoutCodec.encode(layout(depth: depth)) else { return false }

      return (try? LayoutCodec.decode(data)) != nil
    }

    var low = 1
    var high = 1024

    while low < high {
      let middle = (low + high + 1) / 2

      if accepted(middle) {
        low = middle
      } else {
        high = middle - 1
      }
    }

    XCTAssertGreaterThan(low, 100, "the codec accepts only shallow documents")
    XCTAssertFalse(accepted(low + 1))

    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try LayoutCodec.encode(layout(depth: low)).write(to: layoutFile)

    let deep = AppletRestoration(typeID: "deep", step: { _ in 0 }, build: { _ in FakeApplet() })

    let outcome = try await fixture(restorers: [deep]).launched()
    XCTAssertEqual(outcome, .restored(windows: 1))
  }

  // MARK: Placeholders

  /// Catches a description whose step or build throws that is dropped, rewritten, or run through a
  /// double. The planted bytes hold a number that a double rounds and odd spacing.
  func testAStepThatThrowsAndABuildThatThrowsEachKeepTheirExactBytes() async throws {
    let stepRaw = #"{ "type":"stepfails","version":1,  "payload":{"n":12345678901234567890} }"#
    let buildRaw = #"{ "type":"buildfails","version":1,  "payload":{"z":[1, 2]} }"#

    let restorers = [
      AppletRestoration(
        typeID: "stepfails",
        step: { _ -> Int in throw AppletRestoreError.corrupt("the step refused it") },
        build: { _ in FakeApplet() }),
      AppletRestoration(
        typeID: "buildfails", step: { _ in 0 },
        build: { _ -> FakeApplet in throw AppletRestoreError.corrupt("the build refused it") }),
    ]

    try plant(
      SavedLayout(windows: [
        savedWindow(
          tree: savedSplit(
            3, .row,
            [
              (
                .pane(
                  id: NodeID(rawValue: 1),
                  applet: AppletDescription(
                    type: "stepfails", version: 1, payload: .null, verbatim: Data(stepRaw.utf8))),
                0.5
              ),
              (
                .pane(
                  id: NodeID(rawValue: 2),
                  applet: AppletDescription(
                    type: "buildfails", version: 1, payload: .null, verbatim: Data(buildRaw.utf8))),
                0.5
              ),
            ]), mark: 3)
      ]))

    let launch = fixture(restorers: restorers)
    _ = try await launch.launched()

    XCTAssertEqual(launch.first.paneArea.applets.map(\.typeID), ["placeholder", "placeholder"])

    launch.persistence.saveForQuit()

    let written = String(decoding: try Data(contentsOf: layoutFile), as: UTF8.self)

    XCTAssertTrue(written.contains(#""applet":\#(stepRaw)"#), written)
    XCTAssertTrue(written.contains(#""applet":\#(buildRaw)"#), written)
  }

  // MARK: Quit during the read

  /// Catches a quit that opens a window, moves the file, loses a count of real crashes, or
  /// repeats. The read is held after the marker write. The first quit waits for the read, and a
  /// second neither replaces it nor answers twice.
  func testAQuitDuringTheReadOpensNothingMovesNothingAndRestoresTheMarker() async throws {
    try plant(oneWindow)
    try plantMarker(1)

    let original = try Data(contentsOf: layoutFile)
    let hold = ReadHold()
    let launch = fixture(readHold: hold.hold)

    var replies = 0
    var end: LayoutPersistence.LaunchEnd?
    let ended = XCTestExpectation(description: "the launch ended")

    launch.persistence.launch { result in
      end = result
      ended.fulfill()
    }

    await fulfillment(of: [hold.arrived], timeout: 60)

    XCTAssertEqual(marker(), "2", "the marker is written before the hold")
    XCTAssertFalse(launch.persistence.isHoldingQuit)
    XCTAssertEqual(launch.persistence.requestQuit { replies += 1 }, .holding)
    XCTAssertTrue(launch.persistence.isHoldingQuit, "the app drops a repeat terminate while true")
    XCTAssertEqual(launch.persistence.requestQuit { replies += 10 }, .alreadyHolding)
    XCTAssertEqual(replies, 0, "a quit waits for the read")

    hold.release()
    await fulfillment(of: [ended], timeout: 60)

    guard case .quit? = end else {
      return XCTFail("expected the quit to end the launch: \(String(describing: end))")
    }

    XCTAssertEqual(replies, 1)
    XCTAssertFalse(launch.persistence.isHoldingQuit, "the reply may start a terminate of its own")
    XCTAssertTrue(launch.windows.controllers.isEmpty)
    XCTAssertEqual(try Data(contentsOf: layoutFile), original)
    XCTAssertEqual(marker(), "1")
    XCTAssertTrue(keptAside().isEmpty)
    XCTAssertFalse(launch.store.isWriter, "the quit released the store")
    XCTAssertEqual(launch.persistence.requestQuit { replies += 100 }, .notReading)
  }

  /// Catches a quit that moves an unusable file, or one at the crash bound, before the launch
  /// commits. The next launch must find the same file and report it.
  func testAQuitDuringTheReadLeavesAnUnusableFileAndACrashBoundFileInPlace() async throws {
    for atBound in [false, true] {
      try? FileManager.default.removeItem(at: directory)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

      if atBound {
        try plant(oneWindow)
        try plantMarker(3)
      } else {
        try Data("not a layout".utf8).write(to: layoutFile)
        try plantMarker(1)
      }

      let original = try Data(contentsOf: layoutFile)
      let hold = ReadHold()
      let launch = fixture(readHold: hold.hold)
      let ended = XCTestExpectation(description: "the launch ended")

      launch.persistence.launch { _ in ended.fulfill() }
      await fulfillment(of: [hold.arrived], timeout: 60)

      XCTAssertEqual(launch.persistence.requestQuit {}, .holding)
      hold.release()
      await fulfillment(of: [ended], timeout: 60)

      XCTAssertEqual(try Data(contentsOf: layoutFile), original, "atBound \(atBound)")
      XCTAssertTrue(keptAside().isEmpty, "atBound \(atBound)")
      XCTAssertEqual(marker(), atBound ? "3" : "1", "atBound \(atBound)")
      XCTAssertTrue(launch.windows.controllers.isEmpty)
    }
  }

  // MARK: The commit

  /// Catches a move that failed and still let the launch save over the file. The file is made
  /// immutable, so the move at commit fails after the read has written the marker. The launch ends
  /// unavailable with saving off, and the marker returns to its earlier count.
  func testAMoveThatFailsAtCommitLeavesSavingOffTheFileUntouchedAndTheMarkerBack() async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("not a layout".utf8).write(to: layoutFile)
    try plantMarker(1)

    let original = try Data(contentsOf: layoutFile)
    XCTAssertEqual(chflags(layoutFile.path, UInt32(UF_IMMUTABLE)), 0)

    addTeardownBlock { [layoutFile] in _ = chflags(layoutFile.path, 0) }

    let launch = fixture()
    let outcome = try await launch.launched()

    XCTAssertEqual(outcome, .unavailable)
    XCTAssertEqual(try Data(contentsOf: layoutFile), original)
    XCTAssertEqual(marker(), "1")

    launch.windows.controllers.first?.statusCenter.post(level: .info, text: "change")
    launch.persistence.saveForQuit()

    XCTAssertEqual(try Data(contentsOf: layoutFile), original, "nothing saved over the file")
  }

  /// Catches a marker that drops to 1 before the file moved. At the crash bound it drops only
  /// after the move works, so a failed move leaves the bound reached for the next launch.
  func testTheMarkerDropsToOneOnlyAfterTheCrashBoundMoveSucceeds() async throws {
    try plant(oneWindow)
    try plantMarker(3)

    XCTAssertEqual(chflags(layoutFile.path, UInt32(UF_IMMUTABLE)), 0)

    let failed = fixture()
    let failedOutcome = try await failed.launched()

    XCTAssertEqual(failedOutcome, .unavailable)
    XCTAssertEqual(marker(), "3")

    XCTAssertEqual(chflags(layoutFile.path, 0), 0)
    failed.store.release()

    let moved = fixture()
    let movedOutcome = try await moved.launched()

    XCTAssertEqual(movedOutcome, .fresh)
    XCTAssertEqual(marker(), "1")
    XCTAssertEqual(keptAside().count, 1)
  }

  /// Catches a copy kept aside that races the first save, or that the quit's wait skips. The copy
  /// is queued ahead of every save, so a save that follows at once cannot change what it holds.
  func testTheKeptAsideCopyHoldsTheFileBeforeTheFirstSaveReplacesIt() async throws {
    try plant(
      SavedLayout(windows: [
        savedWindow(tree: savedPane(1, "a")), savedWindow(tree: savedPane(1, "b")),
      ]))

    let original = try Data(contentsOf: layoutFile)
    let launch = fixture()
    launch.controls.failingWindow = 2

    _ = try await launch.launched()
    launch.persistence.saveForQuit()

    let copies = keptAside()

    XCTAssertEqual(copies.count, 1)
    XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(copies[0])), original)
    XCTAssertNotEqual(try Data(contentsOf: layoutFile), original, "the quit's save replaced it")
  }

  /// Catches a completion that runs a turn after the windows open. A task queued while the first
  /// restored window builds runs after the completion only when both happen in one main-actor
  /// turn, and so no event reaches the new window's app commands before the launch finishes.
  func testTheRestoredWindowsOpenAndTheCompletionRunsInOneMainTurn() async throws {
    try plant(oneWindow)

    let launch = fixture()
    let order = Log<String>()

    launch.controls.onRestoredWindow = {
      DispatchQueue.main.async { order.add("queued during the open") }
    }

    let ended = XCTestExpectation(description: "the launch ended")

    launch.persistence.launch { _ in
      order.add("completion")
      ended.fulfill()
    }

    await fulfillment(of: [ended], timeout: 60)
    await mainQueueTurn()

    XCTAssertEqual(order.values, ["completion", "queued during the open"])
  }

  // MARK: Does not grow

  /// Catches a decode that stays in the main-thread build and so grows with the tab count. The
  /// browser's real step runs off the main thread over layouts of two sizes, and the main thread's
  /// typed decodes must be equal, and none. It records wall-clock timings and asserts on none of
  /// them. The build is a stub, so the view building the proposal leaves out is not measured.
  func testTheMainThreadsDecodesDoNotGrowFromFiveThousandToFiftyThousandBrowserTabs() async throws {
    var counts: [Int] = []

    for tabs in [5_000, 50_000] {
      try? FileManager.default.removeItem(at: directory)

      let description = BrowserDescription(
        tabs: (0..<tabs).map {
          BrowserDescription.Tab(url: "https://example.test/page/\($0)", title: "Page \($0)")
        }, selected: 0)

      try plant(
        SavedLayout(windows: [
          savedWindow(
            tree: .pane(
              id: NodeID(rawValue: 1),
              applet: AppletDescription(
                type: BrowserDescription.typeID, version: 1,
                payload: try JSONValue(encoding: description))))
        ]))

      let started = Log<Date>()
      let browser = AppletRestoration(
        typeID: BrowserDescription.typeID,
        step: { try BrowserRestoreValue($0) },
        build: { _ in FakeApplet() })

      MainThreadDecodeProbe.reset()

      let launch = fixture(restorers: [browser])
      launch.controls.onRestoredWindow = { started.add(Date()) }

      let begin = Date()
      let outcome = try await launch.launched()
      let end = Date()

      XCTAssertEqual(outcome, .restored(windows: 1))
      counts.append(MainThreadDecodeProbe.count)

      let opened = try XCTUnwrap(started.values.first)

      print(
        "launch timing: \(tabs) tabs, off the main thread \(Int(opened.timeIntervalSince(begin) * 1000)) ms, "
          + "main thread commit \(Int(end.timeIntervalSince(opened) * 1000)) ms")

      launch.store.release()
    }

    XCTAssertEqual(counts[0], counts[1])
    XCTAssertEqual(counts[1], 0)
  }
}
