import AppKit
import AppletKit
import AppletTestSupport
import CanvasModel
import XCTest

@testable import CanvasApplet

/// When a canvas writes its scene file. The save waits are fired by hand, so no test sleeps.
@MainActor
final class CanvasSidecarTimingTests: XCTestCase {
  private var directory: URL!

  override func setUp() async throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-canvas-timing-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private func make(
    _ scheduler: ManualSaveScheduler, observe: (@Sendable (Bool) -> Void)? = nil,
    host: RecordingHost? = nil
  ) -> (CanvasSidecars, CanvasHarness) {
    let sidecars = CanvasSidecars(
      directory: directory, scheduler: scheduler.schedule, observe: observe)
    sidecars.launchWillRestore(directory: directory)

    let canvas = CanvasHarness { CanvasApplet(waitScheduler: $0, sidecars: sidecars) }
    canvas.applet.host = host
    addTeardownBlock { @MainActor in canvas.close() }

    return (sidecars, canvas)
  }

  /// The scene the file holds now, read as a launch reads it.
  private func onDisk(_ sidecars: CanvasSidecars, _ canvas: CanvasHarness) throws
    -> CanvasSidecars.Read
  {
    sidecars.read(try XCTUnwrap(canvas.applet.sidecarID), measure: CanvasFonts())
  }

  private func commitBox(_ canvas: CanvasHarness, _ index: Int) {
    canvas.ok("add", Draw.add("n", Draw.rect("box-\(index)", x: Double(index))))
    canvas.ok("commit")
  }

  /// Catches a write on every commit, and a write that never comes once the commits stop. A commit
  /// waits for a quiet second, then writes once.
  func testACommitIsWrittenAfterAQuietSecond() throws {
    let scheduler = ManualSaveScheduler()
    let writes = Counter()
    let (sidecars, canvas) = make(scheduler, observe: { if $0 { writes.increment() } })

    commitBox(canvas, 1)
    commitBox(canvas, 2)

    XCTAssertEqual(writes.value, 0)
    XCTAssertEqual(scheduler.pending.map(\.delay).sorted(), [1, 10])

    scheduler.fire(delay: 1)
    sidecars.finishWrites()

    XCTAssertEqual(writes.value, 1)
    XCTAssertEqual(try onDisk(sidecars, canvas), .scene(canvas.applet.board.scene))
  }

  /// Catches a stream of commits that starves the write. Commits every half second never leave a
  /// quiet second, and the maximum wait still writes by 10 seconds after the first. The file a
  /// crash would leave then is a whole scene that holds the commit made at that moment.
  func testCommitsThatNeverStopStillWriteWithinTenSeconds() throws {
    let scheduler = ManualSaveScheduler()
    let (sidecars, canvas) = make(scheduler)

    // Twenty commits half a second apart reach the maximum wait, which the first one started.
    for index in 1...20 { commitBox(canvas, index) }

    let atDeadline = canvas.applet.board.scene

    scheduler.fire(delay: 10)

    for index in 21...22 { commitBox(canvas, index) }

    // A crash now leaves what the deadline wrote. The later commits wait for their own save.
    sidecars.writers.waitForWrites()

    XCTAssertEqual(try onDisk(sidecars, canvas), .scene(atDeadline))
    XCTAssertEqual(atDeadline.shapeCount, 20)
  }

  /// Catches a pile of writes behind a slow one, or a newest scene that is dropped. The first write
  /// is held open while three more commits each ask for a write. Only the first and the newest run.
  func testOnlyTheNewestSceneWaitsBehindAWriteInFlight() throws {
    let scheduler = ManualSaveScheduler()
    let gate = WriteGate()
    let (sidecars, canvas) = make(scheduler, observe: { if $0 { gate.enter() } })

    commitBox(canvas, 1)
    canvas.applet.willQuit()

    XCTAssertTrue(gate.waitForFirst(), "the first write never started")

    for index in 2...4 {
      commitBox(canvas, index)
      canvas.applet.willQuit()
    }

    gate.open()
    sidecars.finishWrites()

    XCTAssertEqual(gate.count, 2)
    XCTAssertEqual(try onDisk(sidecars, canvas), .scene(canvas.applet.board.scene))
  }

  /// Catches a failing write that warns on every commit, or never. A file where the canvas folder
  /// goes makes every write fail the same way, and the canvas says so once.
  func testAWriteFailureIsReportedOnce() throws {
    let scheduler = ManualSaveScheduler()
    let host = RecordingHost()
    let (sidecars, canvas) = make(scheduler, host: host)

    try Data("in the way".utf8).write(to: directory.appendingPathComponent("canvas"))

    commitBox(canvas, 1)
    canvas.applet.willQuit()
    sidecars.finishWrites()
    commitBox(canvas, 2)
    canvas.applet.willQuit()
    sidecars.finishWrites()

    XCTAssertEqual(host.sent.filter { $0.text.contains("could not be saved") }.count, 1)
    XCTAssertNil(canvas.applet.board.lockReason, "a plain failure locked the pane")
  }

  /// Catches a quit that leaves the last scene unwritten because its write failed and nothing
  /// changed since. Once the cause is gone, the quit's finish writes the scene again.
  func testTheQuitWritesAgainASceneWhoseLastWriteFailed() throws {
    let scheduler = ManualSaveScheduler()
    let (sidecars, canvas) = make(scheduler)
    let blocker = directory.appendingPathComponent("canvas")

    try Data("in the way".utf8).write(to: blocker)

    commitBox(canvas, 1)
    canvas.applet.willQuit()
    sidecars.finishWrites()

    try FileManager.default.removeItem(at: blocker)

    sidecars.finishWrites()

    XCTAssertEqual(try onDisk(sidecars, canvas), .scene(canvas.applet.board.scene))
  }
}

/// Holds the first write open until the test opens it, and counts every write.
final class WriteGate: @unchecked Sendable {
  private let lock = NSLock()
  private let started = DispatchSemaphore(value: 0)
  private let release = DispatchSemaphore(value: 0)
  private var entered = 0

  var count: Int {
    lock.lock()
    defer { lock.unlock() }

    return entered
  }

  func enter() {
    lock.lock()
    entered += 1
    let first = entered == 1
    lock.unlock()

    guard first else { return }

    started.signal()
    _ = release.wait(timeout: .now() + 30)
  }

  func waitForFirst() -> Bool {
    started.wait(timeout: .now() + 30) == .success
  }

  func open() {
    release.signal()
  }
}

/// A count that a write thread and the test both touch.
final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var value: Int {
    lock.lock()
    defer { lock.unlock() }

    return count
  }

  func increment() {
    lock.lock()
    count += 1
    lock.unlock()
  }
}
