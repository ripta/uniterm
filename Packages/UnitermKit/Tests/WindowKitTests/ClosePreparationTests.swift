import AppKit
import AppletKit
import BrowserModel
import DefaultsTestSupport
import DirectoryTestSupport
import GeoData
import PaneModel
import Preferences
import SourceTestSupport
import XCTest

@testable import BrowserApplet
@testable import MapViewerApplet
@testable import WindowKit

/// A step that a test holds open and releases, with a record of where and how often it ran.
final class StepGate: @unchecked Sendable {
  private let condition = NSCondition()
  private var isOpen: Bool
  private var ranOnMain: [Bool] = []
  private var qualities: [UInt32] = []
  private var ended = 0

  /// Signalled each time a step has begun, before it waits for the gate.
  let began = DispatchSemaphore(value: 0)

  init(open: Bool) {
    isOpen = open
  }

  /// The step itself. It returns the description it was given.
  func run(_ description: AppletDescription) -> AppletDescription {
    condition.lock()
    ranOnMain.append(Thread.isMainThread)
    qualities.append(qos_class_self().rawValue)
    condition.unlock()

    began.signal()

    condition.lock()

    while !isOpen { condition.wait() }

    ended += 1
    condition.unlock()

    return description
  }

  func open() {
    condition.lock()
    isOpen = true
    condition.broadcast()
    condition.unlock()
  }

  /// Whether each step that began ran on the main thread.
  var stepsRanOnMain: [Bool] {
    condition.lock()
    defer { condition.unlock() }

    return ranOnMain
  }

  /// The quality of service class each step that began ran at.
  var stepQualities: [UInt32] {
    condition.lock()
    defer { condition.unlock() }

    return qualities
  }

  var stepsEnded: Int {
    condition.lock()
    defer { condition.unlock() }

    return ended
  }
}

/// Steps told apart by the name in their description's payload. A held name waits for `openAll`.
/// It records how often each ran, where, and how many were inside at once.
final class NamedSteps: @unchecked Sendable {
  private let condition = NSCondition()
  private var isOpen: Bool
  private let held: Set<String>
  private var counts: [String: Int] = [:]
  private var mainRuns: [String] = []
  private var inside = 0
  private var peak = 0
  private let begun = DispatchSemaphore(value: 0)
  private let ended = DispatchSemaphore(value: 0)

  init(held: [String]) {
    self.held = Set(held)
    isOpen = held.isEmpty
  }

  func run(_ description: AppletDescription) -> AppletDescription {
    var name = ""

    if case .string(let value) = description.payload { name = value }

    condition.lock()
    counts[name, default: 0] += 1

    if Thread.isMainThread { mainRuns.append(name) }

    inside += 1
    peak = max(peak, inside)
    condition.unlock()

    begun.signal()

    condition.lock()

    while held.contains(name), !isOpen { condition.wait() }

    inside -= 1
    condition.unlock()

    ended.signal()

    return description
  }

  func openAll() {
    condition.lock()
    isOpen = true
    condition.broadcast()
    condition.unlock()
  }

  func waitForBegun(_ count: Int) -> DispatchTimeoutResult {
    wait(begun, count)
  }

  func waitForEnded(_ count: Int) -> DispatchTimeoutResult {
    wait(ended, count)
  }

  private func wait(_ semaphore: DispatchSemaphore, _ count: Int) -> DispatchTimeoutResult {
    for _ in 0..<count {
      if semaphore.wait(timeout: .now() + 30) == .timedOut { return .timedOut }
    }

    return .success
  }

  var ranCounts: [String: Int] {
    condition.lock()
    defer { condition.unlock() }

    return counts
  }

  var ranOnMain: [String] {
    condition.lock()
    defer { condition.unlock() }

    return mainRuns
  }

  var maxInside: Int {
    condition.lock()
    defer { condition.unlock() }

    return peak
  }
}

/// Values that the main thread and other threads both add to.
final class SharedLog<Value: Sendable>: @unchecked Sendable {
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

/// A closed pane's preparation: where its step runs, what the main thread decodes, and when a
/// reopen waits. The steps are held and released by the test, so nothing sleeps.
/// Shrinks a window from inside a build, as a layout change between a reopen's fit check and its
/// insert would.
@MainActor
final class WindowShrinker {
  var window: NSWindow?
  var fullSize = NSSize.zero
  var armed = false
  var built: [FakeApplet] = []

  func shrinkIfArmed() {
    guard armed else { return }

    window?.setContentSize(NSSize(width: 300, height: 640))
    window?.contentView?.layoutSubtreeIfNeeded()
  }

  func restore() {
    window?.setContentSize(fullSize)
    window?.contentView?.layoutSubtreeIfNeeded()
  }
}

@MainActor
final class ClosePreparationTests: XCTestCase {
  private var fixtures: [UndoFixture] = []
  private var gates: [StepGate] = []
  private var namedGates: [NamedSteps] = []

  override func tearDown() async throws {
    ClosePreparation.onMainThreadWait = nil

    for gate in gates { gate.open() }

    for steps in namedGates { steps.openAll() }

    for fixture in fixtures { fixture.cleanUp() }

    fixtures = []
    gates = []
    namedGates = []
  }

  private func makeGate(open: Bool) -> StepGate {
    let gate = StepGate(open: open)
    gates.append(gate)
    return gate
  }

  private func makeFixture(
    gate: StepGate? = nil, policy: CloseUndoPolicy = .standard
  ) throws -> UndoFixture {
    let step: (@Sendable (AppletDescription) throws -> AppletDescription)? = gate.map { gate in
      { @Sendable description in gate.run(description) }
    }

    let fixture = try UndoFixture(policy: policy, step: step)
    fixtures.append(fixture)
    return fixture
  }

  private func id(_ value: UInt64) -> NodeID { NodeID(rawValue: value) }

  private func waitForStep(_ gate: StepGate) {
    XCTAssertEqual(gate.began.wait(timeout: .now() + 30), .success, "no step began")
  }

  /// Waits for an entry's step to end, on a thread of its own so the main thread stays free.
  private func settled(_ preparation: ClosePreparation) async {
    await withCheckedContinuation { continuation in
      Thread {
        _ = preparation.wait()
        continuation.resume()
      }.start()
    }
  }

  // MARK: The step runs off the main thread

  /// Catches a close that decodes on the main thread, and a reopen whose step has ended that still
  /// decodes or waits. The close and the reopen run no typed decode on the main thread, the step
  /// ran on another thread, and the main thread never found the result missing. It cannot see a
  /// decoder a build makes by hand.
  func testACloseAndAReopenAfterTheStepEndsDecodeNothingOnTheMainThread() async throws {
    let gate = makeGate(open: true)
    let fixture = try makeFixture(gate: gate)
    fixture.openPanes(2)

    let waits = SharedLog<Bool>()

    ClosePreparation.onMainThreadWait = {
      if Thread.isMainThread { waits.add(true) }
    }

    MainThreadDecodeProbe.reset()
    fixture.controller.dispatch(.close)

    XCTAssertEqual(MainThreadDecodeProbe.count, 0, "the close decoded on the main thread")

    await settled(try XCTUnwrap(fixture.controller.ledger.entries.first).preparation)
    await fixture.controller.reopenClosed()

    XCTAssertEqual(fixture.recorder.restored.map(\.title), ["Fake 1"])
    XCTAssertEqual(MainThreadDecodeProbe.count, 0, "the reopen decoded on the main thread")
    XCTAssertTrue(waits.values.isEmpty, "the reopen waited for a step that had ended")
    XCTAssertEqual(gate.stepsRanOnMain, [false])
  }

  /// Catches a close that leaves the step to the reopen. The step begins at the close, with no
  /// reopen asked for.
  func testTheStepBeginsAtTheCloseAndNotAtTheReopen() throws {
    let gate = makeGate(open: false)
    let fixture = try makeFixture(gate: gate)
    fixture.openPanes(2)

    fixture.controller.dispatch(.close)
    waitForStep(gate)

    XCTAssertEqual(gate.stepsRanOnMain, [false])
    XCTAssertGreaterThanOrEqual(
      try XCTUnwrap(gate.stepQualities.first), QOS_CLASS_USER_INITIATED.rawValue,
      "the step ran below user-initiated priority")
    XCTAssertTrue(fixture.recorder.restored.isEmpty)
  }

  /// Catches a pane that closes because its applet ended and skips the step.
  func testAPaneClosedBecauseItsAppletEndedStartsItsStepToo() throws {
    let gate = makeGate(open: false)
    let fixture = try makeFixture(gate: gate)
    fixture.openPanes(2)

    fixture.controller.closePane(id(2), appletEnded: true)
    waitForStep(gate)

    XCTAssertEqual(fixture.controller.ledger.entries.count, 1)
    XCTAssertEqual(gate.stepsRanOnMain, [false])
  }

  // MARK: A reopen before the step ends

  /// Catches a reopen that does not block, a block that is a nested run loop, and a block that
  /// decodes on the main thread. The reopen starts while the step is held. The releaser waits for
  /// the main thread to say it waits, then queues a second Reopen Closed, a close, and a main-actor
  /// task, and then lets the step go. Each of them must run after the build. The applet is built
  /// in the closed pane's place, and it has the focus.
  ///
  /// The queued main-actor task stands in for a script message, which reaches a window through a
  /// main-actor hop. The assertions right after the reopen assume `reopenClosed` does not suspend
  /// once it has built the pane. A suspension there would let the queued work run before them, and
  /// the focus and the ledger would be read late.
  func testAReopenBeforeTheStepEndsBlocksTheMainThreadThenBuildsInPlace() async throws {
    let gate = makeGate(open: false)
    let fixture = try makeFixture(gate: gate)
    fixture.openPanes(2)

    fixture.controller.dispatch(.close)
    waitForStep(gate)

    let controller = fixture.controller
    let recorder = fixture.recorder
    let waiting = DispatchSemaphore(value: 0)
    let waits = SharedLog<Bool>()
    let builtBefore = SharedLog<Int>()
    let queued = expectation(description: "the queued work ran")
    queued.expectedFulfillmentCount = 3
    let guardFired = SharedLog<Bool>()

    ClosePreparation.onMainThreadWait = {
      if Thread.isMainThread { waits.add(true) }

      waiting.signal()
    }

    let work: [@MainActor @Sendable () -> Void] = [
      {
        builtBefore.add(recorder.restored.count)
        controller.startReopenClosed()
        queued.fulfill()
      },
      {
        builtBefore.add(recorder.restored.count)
        controller.dispatch(.close)
        queued.fulfill()
      },
      {
        builtBefore.add(recorder.restored.count)
        queued.fulfill()
      },
    ]

    Thread {
      guard waiting.wait(timeout: .now() + 30) == .success else {
        guardFired.add(true)
        gate.open()
        return
      }

      for item in work {
        Task { @MainActor in item() }
      }

      gate.open()
    }.start()

    MainThreadDecodeProbe.reset()
    await controller.reopenClosed()

    XCTAssertTrue(guardFired.values.isEmpty, "the main thread never said it waited")
    XCTAssertEqual(waits.values, [true])
    XCTAssertEqual(MainThreadDecodeProbe.count, 0)
    XCTAssertEqual(gate.stepsRanOnMain, [false])
    XCTAssertEqual(recorder.restored.map(\.title), ["Fake 1"])
    XCTAssertEqual(controller.paneIDs, [id(1), id(4)])
    XCTAssertTrue(controller.paneArea.applet(for: id(4)) === recorder.restored[0])
    XCTAssertEqual(controller.focusedPane, id(4))
    XCTAssertTrue(controller.ledger.entries.isEmpty)

    await fulfillment(of: [queued], timeout: 30)

    XCTAssertEqual(
      builtBefore.values, [1, 1, 1],
      "queued work ran before the build, so the wait ran the run loop")
  }

  // MARK: The fit check comes first

  /// Catches a reopen that waits for its step before it checks the fit. The step is held and the
  /// pane does not fit, so the reopen must return without waiting. The entry keeps its box. After
  /// the window grows back, the reopen builds from the one step that ran at the close.
  func testAPaneThatDoesNotFitDoesNotWaitAndKeepsItsPreparation() async throws {
    let gate = makeGate(open: false)
    let fixture = try makeFixture(gate: gate)
    fixture.openPanes(2)

    let window = try XCTUnwrap(fixture.controller.window)
    let size = try XCTUnwrap(window.contentView).frame.size

    fixture.controller.dispatch(.close)
    waitForStep(gate)

    let before = try XCTUnwrap(fixture.controller.ledger.entries.first).preparation

    window.setContentSize(NSSize(width: 300, height: 640))
    window.contentView?.layoutSubtreeIfNeeded()

    let waits = SharedLog<Bool>()

    ClosePreparation.onMainThreadWait = {
      waits.add(true)
      gate.open()
    }

    await fixture.controller.reopenClosed()

    XCTAssertTrue(waits.values.isEmpty, "the reopen waited before it checked the fit")
    XCTAssertEqual(fixture.controller.paneIDs, [id(1)])
    XCTAssertTrue(fixture.recorder.restored.isEmpty)

    let kept = try XCTUnwrap(fixture.controller.ledger.entries.first).preparation

    XCTAssertTrue(kept === before)

    window.setContentSize(size)
    window.contentView?.layoutSubtreeIfNeeded()
    gate.open()

    await fixture.controller.reopenClosed()

    XCTAssertEqual(fixture.recorder.restored.map(\.title), ["Fake 1"])
    XCTAssertEqual(gate.stepsRanOnMain, [false], "the step ran once, at the close")
  }

  // MARK: Failures

  /// Catches a step that throws and loses the pane. The pane reopens as a placeholder with the
  /// description's exact bytes, and the warning posts.
  func testAStepThatThrowsReopensAsAPlaceholderWithItsBytesAndAWarning() async throws {
    let fixture = try UndoFixture(step: { _ in throw AppletRestoreError.corrupt("synthetic") })
    fixtures.append(fixture)
    fixture.openPanes(2)

    let bytes = Data(#"{"type":"fake","version":1,"payload":"synthetic"}"#.utf8)
    fixture.made[1].fixedDescription = AppletDescription(
      type: "fake", version: 1, payload: .null, verbatim: bytes)
    fixture.controller.dispatch(.close)

    await fixture.controller.reopenClosed()

    try expectPlaceholder(in: fixture, keeping: bytes)
  }

  /// Catches a type with no registered step that loses the pane or crashes. It reopens as a
  /// placeholder that keeps its bytes, with the warning.
  func testATypeWithNoRegisteredStepReopensAsAPlaceholderWithItsBytes() async throws {
    let fixture = try UndoFixture(registersNothing: true)
    fixtures.append(fixture)
    fixture.openPanes(2)

    let bytes = Data(#"{"type":"fake","version":1,"payload":"unregistered"}"#.utf8)
    fixture.made[1].fixedDescription = AppletDescription(
      type: "fake", version: 1, payload: .null, verbatim: bytes)
    fixture.controller.dispatch(.close)

    await fixture.controller.reopenClosed()

    try expectPlaceholder(in: fixture, keeping: bytes)
  }

  private func expectPlaceholder(
    in fixture: UndoFixture, keeping bytes: Data, file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let placeholders = fixture.controller.paneIDs.compactMap {
      fixture.controller.paneArea.applet(for: $0) as? PlaceholderApplet
    }

    XCTAssertEqual(placeholders.count, 1, file: file, line: line)
    XCTAssertEqual(placeholders.first?.describe().verbatim, bytes, file: file, line: line)
    XCTAssertTrue(fixture.controller.ledger.entries.isEmpty, file: file, line: line)
    XCTAssertEqual(
      fixture.controller.statusCenter.history.last?.text,
      "The pane \u{201C}Fake 1\u{201D} could not be restored. It is kept as it was.", file: file,
      line: line)
  }

  /// Catches a build that throws and loses the pane. The step succeeds, the build throws, and the
  /// pane reopens as a placeholder with the description's exact bytes and the warning.
  func testABuildThatThrowsReopensAsAPlaceholderWithItsBytesAndAWarning() async throws {
    let throwing = AppletRestoration(
      typeID: "fake", step: { $0 }, build: { _ in throw AppletRestoreError.corrupt("synthetic") })

    let fixture = try UndoFixture(pairs: [throwing])
    fixtures.append(fixture)
    fixture.openPanes(2)

    let bytes = Data(#"{"type":"fake","version":1,"payload":"built badly"}"#.utf8)
    fixture.made[1].fixedDescription = AppletDescription(
      type: "fake", version: 1, payload: .null, verbatim: bytes)
    fixture.controller.dispatch(.close)

    await fixture.controller.reopenClosed()

    try expectPlaceholder(in: fixture, keeping: bytes)
  }

  // MARK: A failed insert

  /// Catches an entry that loses its preparation when the insert fails. The pane fits when the
  /// reopen checks, then the build makes the window too small, which is how a layout change between
  /// the check and the insert looks. The insert throws, the built applet is closed, and the entry
  /// stays with its box. After the window grows back, the reopen builds from that same step, which
  /// ran once.
  func testAnInsertThatFailsAfterTheFitCheckKeepsTheEntryAndItsPreparation() async throws {
    let gate = makeGate(open: true)
    let shrinker = WindowShrinker()

    let pair = AppletRestoration(
      typeID: "fake", step: { gate.run($0) },
      build: { _ in
        shrinker.shrinkIfArmed()

        let applet = FakeApplet()
        shrinker.built.append(applet)

        return applet
      })

    let fixture = try UndoFixture(pairs: [pair])
    fixtures.append(fixture)
    fixture.openPanes(2)

    let window = try XCTUnwrap(fixture.controller.window)

    shrinker.window = window
    shrinker.fullSize = try XCTUnwrap(window.contentView).frame.size

    fixture.controller.dispatch(.close)

    let before = try XCTUnwrap(fixture.controller.ledger.entries.first).preparation

    await settled(before)

    shrinker.armed = true

    await fixture.controller.reopenClosed()

    XCTAssertEqual(shrinker.built.count, 1)
    XCTAssertTrue(shrinker.built[0].closed, "the applet whose insert failed stays open")
    XCTAssertEqual(fixture.controller.paneIDs, [id(1)])
    XCTAssertTrue(
      try XCTUnwrap(fixture.controller.ledger.entries.first).preparation === before,
      "the entry lost its preparation")

    shrinker.armed = false
    shrinker.restore()

    await fixture.controller.reopenClosed()

    XCTAssertEqual(shrinker.built.count, 2)
    XCTAssertEqual(fixture.controller.paneIDs.count, 2)
    XCTAssertTrue(fixture.controller.ledger.entries.isEmpty)
    XCTAssertEqual(gate.stepsRanOnMain, [false], "the step ran again for the second reopen")
  }

  // MARK: The cap on preparation threads

  /// Starts one box per name on the scheduler. Each step records itself and waits for its gate.
  private func startBoxes(
    _ names: [String], on scheduler: ClosePreparation.Scheduler, steps: NamedSteps
  ) -> [ClosePreparation] {
    let restorers = AppletRestorers([
      AppletRestoration(
        typeID: "fake", step: { steps.run($0) }, build: { _ in FakeApplet() })
    ])

    return names.map { name in
      ClosePreparation.start(
        AppletDescription(type: "fake", version: 1, payload: .string(name)),
        restorers: restorers, scheduler: scheduler)
    }
  }

  private func namedSteps(held: [String] = []) -> NamedSteps {
    let steps = NamedSteps(held: held)
    namedGates.append(steps)
    return steps
  }

  /// Catches a close that starts a thread of its own past the cap. Five closes run against a cap
  /// of two. Only two threads are made, and no more than two steps are ever inside at once. Every
  /// step still runs, so the queued closes were not lost.
  func testMoreClosesThanTheCapRunAtMostTheCapAtOnce() throws {
    let steps = namedSteps(held: ["a", "b", "c", "d", "e"])
    let spawns = SharedLog<Bool>()

    let scheduler = ClosePreparation.Scheduler(limit: 2) { body in
      spawns.add(true)
      Thread { body() }.start()

      return true
    }

    let boxes = startBoxes(["a", "b", "c", "d", "e"], on: scheduler, steps: steps)

    XCTAssertEqual(spawns.values.count, 2, "a close past the cap made its own thread")
    XCTAssertEqual(steps.waitForBegun(2), .success, "the first two steps never began")

    steps.openAll()

    XCTAssertEqual(steps.waitForEnded(5), .success, "a queued step never ran")
    XCTAssertEqual(steps.maxInside, 2)
    XCTAssertEqual(steps.ranCounts, ["a": 1, "b": 1, "c": 1, "d": 1, "e": 1])
    XCTAssertEqual(boxes.count, 5)
  }

  /// Catches a reopen that waits behind another pane's step. The cap is one and the only thread
  /// holds step "a". The reopen of "b", which has not begun, runs its step here and returns while
  /// "a" is still held. The queued work for "b" later does nothing, so its step ran once.
  func testAReopenOfAStepThatHasNotBegunRunsItOnTheCallingThreadAndTheQueuedWorkSkipsIt() throws {
    let steps = namedSteps(held: ["a"])

    let scheduler = ClosePreparation.Scheduler(limit: 1) { body in
      Thread { body() }.start()

      return true
    }

    let boxes = startBoxes(["a", "b", "c"], on: scheduler, steps: steps)

    XCTAssertEqual(steps.waitForBegun(1), .success, "step a never began")

    let waits = SharedLog<Bool>()

    ClosePreparation.onMainThreadWait = { waits.add(true) }

    _ = boxes[1].wait()

    XCTAssertEqual(steps.ranOnMain, ["b"], "the reopen did not run its own step here")
    XCTAssertTrue(waits.values.isEmpty, "the reopen waited behind another pane's step")
    XCTAssertEqual(steps.ranCounts["b"], 1)

    steps.openAll()

    XCTAssertEqual(steps.waitForEnded(3), .success, "the steps after the held one never ran")
    XCTAssertEqual(steps.ranCounts, ["a": 1, "b": 1, "c": 1], "the queued work ran b again")
    XCTAssertEqual(steps.ranOnMain, ["b"])
  }

  /// Catches a scheduler that holds its queued boxes strongly. With a cap of one, "b" is queued
  /// behind the held "a" and then dropped. The box must be freed at once, its step never runs, and
  /// "c" behind it still gets the thread.
  func testASchedulerDoesNotKeepADroppedQueuedBoxAliveOrRunItsStep() throws {
    let steps = namedSteps(held: ["a"])

    let scheduler = ClosePreparation.Scheduler(limit: 1) { body in
      Thread { body() }.start()

      return true
    }

    var boxes = startBoxes(["a"], on: scheduler, steps: steps)

    XCTAssertEqual(steps.waitForBegun(1), .success, "step a never began")

    weak var dropped: ClosePreparation?

    do {
      let queued = startBoxes(["b"], on: scheduler, steps: steps)
      dropped = queued[0]
    }

    XCTAssertNil(dropped, "the scheduler keeps a dropped box alive")

    boxes += startBoxes(["c"], on: scheduler, steps: steps)
    steps.openAll()

    XCTAssertEqual(steps.waitForEnded(2), .success, "step c never ran")
    XCTAssertEqual(steps.ranCounts, ["a": 1, "c": 1], "the dropped entry's step ran")
    XCTAssertEqual(boxes.count, 2)
  }

  // MARK: A thread that cannot start

  /// Catches a close whose thread could not be made, which would leave a reopen waiting for a
  /// result nothing stores. The box runs the step on the waiting thread, once, and never waits.
  func testAThreadThatCannotStartLeavesTheStepToTheFirstReopen() throws {
    let gate = makeGate(open: true)

    let restorers = AppletRestorers([
      AppletRestoration(
        typeID: "fake", step: { gate.run($0) }, build: { _ in FakeApplet() })
    ])

    let box = ClosePreparation.start(
      AppletDescription(type: "fake", version: 1, payload: .string("x")), restorers: restorers,
      scheduler: ClosePreparation.Scheduler(limit: 1, spawn: { _ in false }))

    XCTAssertTrue(gate.stepsRanOnMain.isEmpty, "the step ran before any reopen")

    let waits = SharedLog<Bool>()

    ClosePreparation.onMainThreadWait = { waits.add(true) }

    XCTAssertNoThrow(try box.wait().build())
    XCTAssertNoThrow(try box.wait().build())

    XCTAssertEqual(gate.stepsRanOnMain, [true])
    XCTAssertTrue(waits.values.isEmpty)
  }

  // MARK: The controller

  /// Catches a step that keeps its window's controller alive. The window closes while its step is
  /// held, and the controller is freed.
  func testAHeldStepDoesNotKeepItsControllerAlive() async throws {
    let gate = makeGate(open: false)
    weak var released: MainWindowController?

    do {
      let fixture = try UndoFixture(step: { gate.run($0) })
      fixture.openPanes(2)
      fixture.controller.dispatch(.close)
      waitForStep(gate)

      released = fixture.controller
      fixture.cleanUp()
    }

    let gone = await waitUntil { released == nil }

    XCTAssertTrue(gone, "the held step keeps its controller alive")
  }

  // MARK: Closed tabs

  /// Catches a pane whose closed tabs the prepared value loses. The tabs closed before the pane
  /// come back with it, and a tab closed after it stays newer, so undo takes that tab first.
  func testAReopenedPaneKeepsItsClosedTabsAndATabClosedAfterItStaysNewer() async throws {
    let gate = makeGate(open: true)
    let fixture = try makeFixture(gate: gate)
    fixture.openPanes(2)

    fixture.made[1].closedTabs = [FakeApplet.ClosedTab(stamp: 7, title: "Gone tab")]
    fixture.controller.paneArea.focus(id(2))
    fixture.controller.dispatch(.close)

    fixture.made[0].tabCount = 2
    fixture.made[0].closedTabs = [
      FakeApplet.ClosedTab(stamp: fixture.controller.issueCloseStamp(), title: "Newer tab")
    ]

    await fixture.controller.reopenClosed()

    XCTAssertTrue(fixture.recorder.restored.isEmpty, "the pane came back before the newer tab")
    XCTAssertEqual(fixture.made[0].reopened.count, 1)

    await fixture.controller.reopenClosed()

    XCTAssertEqual(fixture.recorder.restored.count, 1)
    XCTAssertEqual(fixture.recorder.restored[0].closedTabs.map(\.title), ["Gone tab"])
  }

  // MARK: Release

  /// Catches an eviction that keeps the box alive. With a depth of one, the second close drops
  /// the first entry. The box is freed while its step still runs, since the step holds it weakly.
  func testAnEvictedEntryFreesItsBox() throws {
    let gate = makeGate(open: false)
    let fixture = try makeFixture(gate: gate, policy: CloseUndoPolicy(stackDepth: 1))
    fixture.openPanes(3)

    fixture.controller.dispatch(.close)
    waitForStep(gate)

    weak let first: ClosePreparation? = fixture.controller.ledger.entries.first?.preparation

    XCTAssertNotNil(first)

    fixture.controller.dispatch(.close)

    XCTAssertEqual(fixture.controller.ledger.entries.count, 1)
    XCTAssertNil(first, "the evicted entry's box lives on")
  }

  /// Catches a window close that keeps the undo stack's boxes. The entries of a closed window
  /// are dropped, so their boxes are freed while the step still runs.
  func testAClosedWindowFreesTheBoxesOfItsEntries() throws {
    let gate = makeGate(open: false)
    let fixture = try makeFixture(gate: gate)
    fixture.openPanes(2)

    fixture.controller.dispatch(.close)
    waitForStep(gate)

    weak let kept: ClosePreparation? = fixture.controller.ledger.entries.first?.preparation

    XCTAssertNotNil(kept)

    fixture.controller.window?.close()

    XCTAssertTrue(fixture.controller.ledger.entries.isEmpty)
    XCTAssertNil(kept, "the closed window's entry box lives on")
  }

  // MARK: Unsaved work

  /// Catches an unsaved map that the prepared value turns clean. A dirty map closed with Don't Save
  /// reopens dirty through the map's registered step and build, so its pins stay and a quit asks
  /// about them.
  func testADirtyMapClosedWithDontSaveReopensDirtyAndAQuitAsks() async throws {
    let testDefaults = TestDefaults(prefix: "uniterm-close-prep-test")
    defer { testDefaults.discard() }

    let store = SettingsStore(defaults: testDefaults.defaults)

    let controller = try MainWindowController(
      appearance: AppearanceController(store: store), settings: store,
      restorers: AppletRestorers([
        MapViewerApplet.restoration(
          places: .none, directories: .testing(), sources: .testing(), picker: { _, _ in [] })
      ]),
      directories: .testing(),
      makeApplet: { _, _ in
        MapViewerApplet(startDirectory: nil, directories: .testing(), sources: .testing())
      })

    defer { controller.window?.close() }

    controller.window?.contentView?.layoutSubtreeIfNeeded()
    controller.openPane(.terminalShell, axis: .row)

    let pane = controller.focusedPane
    let map = try XCTUnwrap(controller.paneArea.applet(for: pane) as? MapViewerApplet)

    map.addPin(at: GeoCoordinate(latitude: 5, longitude: 6))
    await map.editing?.value

    XCTAssertTrue(map.isDirty)

    controller.unsavedConfirmer = { _, _ in .discard }
    controller.dispatch(.close)
    await controller.pendingGuard?.value

    XCTAssertEqual(controller.paneIDs.count, 1)
    XCTAssertTrue(controller.unsavedLabels.isEmpty)

    await controller.reopenClosed()

    let reopened = try XCTUnwrap(
      controller.paneIDs.compactMap { controller.paneArea.applet(for: $0) as? MapViewerApplet }
        .first { $0 !== controller.paneArea.applet(for: controller.paneIDs[0]) })

    XCTAssertTrue(reopened.isDirty)
    XCTAssertEqual(reopened.document, map.document)
    XCTAssertEqual(controller.unsavedLabels, ["Untitled"])

    await reopened.editing?.value
  }

  // MARK: Does not grow

  /// Catches a decode that stays in the reopen and so grows with the tab count. A browser pane
  /// with one history record per tab closes and reopens at two sizes, through the browser's real
  /// step and a stub build. The main thread's typed decodes are none at both sizes, for the close
  /// and for a reopen whose step has ended. It prints the main thread's time for the close and
  /// the reopen, the step's off-main time, and the same step without history records, and
  /// asserts on none of those. The stub build leaves out the applet's own build.
  func testTheMainThreadsDecodesDoNotGrowFromFiveThousandToFiftyThousandBrowserTabs() async throws {
    var counts: [Int] = []

    for tabs in [5_000, 50_000] {
      let browser = AppletRestoration(
        typeID: BrowserDescription.typeID, step: { try BrowserRestoreValue($0) },
        build: { _ in FakeApplet() })

      let fixture = try UndoFixture(pairs: [browser])
      fixtures.append(fixture)
      fixture.openPanes(2)

      let payload = try JSONValue(
        encoding: BrowserDescription(
          tabs: (0..<tabs).map {
            BrowserDescription.Tab(url: "https://example.test/page/\($0)", title: "Page \($0)")
          }, selected: 0))

      let history = BrowserDescription.UndoState(
        closedTabs: [],
        tabStates: (0..<tabs).map { _ in Data(repeating: 7, count: 512) })

      let plain = AppletDescription(
        type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
        payload: payload)

      let withHistory = AppletDescription(
        type: plain.type, version: plain.version, payload: payload,
        undoState: AppletUndoState(history))

      let restorers = AppletRestorers([browser])

      let plainStart = Date()
      let plainBox = ClosePreparation.start(plain, restorers: restorers)
      await settled(plainBox)
      let plainMillis = Int(Date().timeIntervalSince(plainStart) * 1000)

      fixture.made[1].fixedDescription = withHistory
      MainThreadDecodeProbe.reset()

      let closeStart = Date()
      fixture.controller.dispatch(.close)
      let closeMillis = Int(Date().timeIntervalSince(closeStart) * 1000)

      XCTAssertEqual(MainThreadDecodeProbe.count, 0, "the close decoded on the main thread")

      let box = try XCTUnwrap(fixture.controller.ledger.entries.first).preparation

      await settled(box)

      let stepMillis = Int(Date().timeIntervalSince(closeStart) * 1000)

      MainThreadDecodeProbe.reset()

      let reopenStart = Date()
      await fixture.controller.reopenClosed()
      let reopenMillis = Int(Date().timeIntervalSince(reopenStart) * 1000)

      XCTAssertEqual(fixture.controller.paneIDs.count, 2)

      counts.append(MainThreadDecodeProbe.count)

      print(
        "close timing: \(tabs) tabs, main thread close \(closeMillis) ms, step off the main "
          + "thread with history \(stepMillis) ms, without history \(plainMillis) ms, "
          + "main thread reopen \(reopenMillis) ms")
    }

    XCTAssertEqual(counts[0], counts[1])
    XCTAssertEqual(counts[1], 0)
  }
}
