import DirectoryTestSupport
import Foundation
import Synchronization
import XCTest

final class DirectoryResolverTests: XCTestCase {
  /// Records the paths a check saw, and answers from a fixed set.
  private final class Recorder: Sendable {
    private let seen = Mutex<[String]>([])

    func record(_ path: String) { seen.withLock { $0.append(path) } }

    var paths: [String] { seen.withLock { $0 } }
  }

  func testTheReportedDirectoryWinsThenTheStartingOneThenHome() async {
    let present: Set<String> = ["/a", "/b"]
    let resolver = DirectoryResolver.testing(home: "/home", exists: { present.contains($0) })

    let reported = await resolver.resolve(DirectoryHint(reported: "/a", starting: "/b"))
    XCTAssertEqual(reported.path, "/a")

    let starting = await resolver.resolve(DirectoryHint(reported: "/gone", starting: "/b"))
    XCTAssertEqual(starting.path, "/b")

    let neither = await resolver.resolve(DirectoryHint(reported: "/gone", starting: "/also-gone"))
    XCTAssertEqual(neither, resolver.home)
    XCTAssertEqual(neither.path, "/home")
  }

  func testAPathThatIsNotAbsoluteIsNeverChecked() async {
    let recorder = Recorder()

    let resolver = DirectoryResolver.testing(home: "/home") { path in
      recorder.record(path)
      return true
    }

    let resolved = await resolver.resolve(DirectoryHint(reported: "me@host:/srv", starting: "rel"))

    XCTAssertEqual(resolved.path, "/home")
    XCTAssertEqual(recorder.paths, [])

    let named = await resolver.check("rel")
    XCTAssertNil(named)
    XCTAssertEqual(recorder.paths, [])
  }

  /// A name that starts with a combining mark makes one character with the slash before it, so a
  /// test by characters would take such a path for a relative one.
  func testAFolderWhoseNameStartsWithACombiningMarkIsAbsolute() async {
    let path = "/\u{301}x"
    let resolver = DirectoryResolver.testing(exists: { _ in true })

    let checked = await resolver.check(path)
    XCTAssertEqual(checked?.path, path)

    let cancellable = await resolver.checkUnlessCancelled(path)
    XCTAssertEqual(cancellable?.path, path)

    let start = await resolver.panelStart(
      for: path, wait: { try? await Task.sleep(for: .seconds(60)) })
    XCTAssertEqual(start, .folder(ResolvedDirectory.testing(path)))
  }

  func testCheckRefusesAMissingDirectory() async {
    let resolver = DirectoryResolver.testing(exists: { $0 == "/here" })

    let here = await resolver.check("/here")
    XCTAssertEqual(here?.path, "/here")

    let gone = await resolver.check("/gone")
    XCTAssertNil(gone)
  }

  func testTheCheckRunsOnTheResolversQueueNotTheMainThreadOrTheCooperativePool() async {
    let key = DispatchSpecificKey<String>()
    let queue = DispatchQueue(label: "test.resolver", attributes: .concurrent)
    queue.setSpecific(key: key, value: "resolver")

    let answers = Mutex<[(onQueue: Bool, onMain: Bool)]>([])

    let resolver = DirectoryResolver(
      exists: { _ in
        let onQueue = DispatchQueue.getSpecific(key: key) == "resolver"
        answers.withLock { $0.append((onQueue, Thread.isMainThread)) }
        return true
      }, home: "/home", queue: queue)

    _ = await resolver.check("/anything")

    let seen = answers.withLock { $0 }
    XCTAssertEqual(seen.count, 1)
    XCTAssertEqual(seen.first?.onQueue, true)
    XCTAssertEqual(seen.first?.onMain, false)
  }

  func testChecksOfOnePathShareOneCheckInFlight() async {
    let gate = DirectoryGate()
    let resolver = gate.resolver()

    // A caller that arrives after the first check answered starts a check of its own, and rightly.
    // An immediate task runs on this thread up to its first suspension, which is the wait for the
    // answer. So each caller has joined by the time its task is made, and the gate opens after.
    let first = Task.immediate { await resolver.check("/share") }

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    let second = Task.immediate { await resolver.check("/share") }
    let third = Task.immediate { await resolver.check("/share") }

    gate.open()

    let answers = await [first.value, second.value, third.value]

    XCTAssertEqual(answers.compactMap(\.?.path), ["/share", "/share", "/share"])
    XCTAssertEqual(gate.checkedPaths, ["/share"])
  }

  /// Guards what the sharing test stands on. If a caller stopped joining before its immediate task
  /// returns, that test would race its own gate again and still pass most runs.
  ///
  /// The resolver's queue is serial here, so the empty block runs after any check already sent to it.
  /// This sees a caller that starts a check. A caller that joins a running one takes the same locked
  /// step in the resolver, which this cannot see.
  func testACallerInAnImmediateTaskHasJoinedBeforeTheTaskReturns() async {
    let gate = DirectoryGate(parking: { _ in false })
    let queue = DispatchQueue(label: "test.resolver.serial")
    let resolver = DirectoryResolver(exists: gate.check, home: "/home", queue: queue)

    let caller = Task.immediate { await resolver.check("/share") }
    queue.sync {}

    XCTAssertEqual(gate.checkedPaths, ["/share"])

    _ = await caller.value
  }

  func testALiveCheckAnswersWhileOtherPathsAreParked() async {
    let gate = DirectoryGate(parking: { $0.hasPrefix("/dead") })

    let resolver = DirectoryResolver(
      exists: gate.check, home: "/home", maximumChecksInFlight: 3)

    let deadOne = Task { await resolver.check("/dead1") }
    let deadTwo = Task { await resolver.check("/dead2") }

    for _ in 0..<2 {
      let parked = await gate.waitForCheck()
      XCTAssertTrue(parked)
    }

    let live = await resolver.check("/live")
    XCTAssertEqual(live?.path, "/live")

    gate.openAll()
    _ = await (deadOne.value, deadTwo.value)
  }

  func testACheckBeyondTheCapWaitsForASlotAndIsNeverRefused() async {
    let gate = DirectoryGate(parking: { $0 != "/late" })

    let resolver = DirectoryResolver(
      exists: gate.check, home: "/home", maximumChecksInFlight: 2)

    let one = Task { await resolver.check("/one") }
    let two = Task { await resolver.check("/two") }

    for _ in 0..<2 {
      let parked = await gate.waitForCheck()
      XCTAssertTrue(parked)
    }

    let late = Task { await resolver.check("/late") }

    // The late path has no slot, so the check has not run yet. Opening one parked check frees one.
    XCTAssertFalse(gate.checkedPaths.contains("/late"))

    gate.open()

    let answered = await late.value
    XCTAssertEqual(answered?.path, "/late")

    gate.openAll()
    _ = await (one.value, two.value)
  }

  // MARK: Panels

  func testAPanelStartsInTheFolderWhenItAnswersInTime() async throws {
    let resolver = DirectoryResolver.testing(home: "/home", exists: { $0 == "/work" })

    let start = await resolver.panelStart(
      for: "/work", wait: { try? await Task.sleep(for: .seconds(3600)) })

    let work = await resolver.check("/work")

    XCTAssertEqual(start, .folder(try XCTUnwrap(work)))
  }

  func testAPanelStartsInHomeAndNamesTheFolderWhenTheWaitEndsFirst() async {
    let gate = DirectoryGate()
    let resolver = gate.resolver(home: "/home")

    let start = await resolver.panelStart(for: "/dead/share", wait: {})

    XCTAssertEqual(start, .home(resolver.home, didNotAnswer: "/dead/share"))

    gate.openAll()
  }

  func testALateAnswerNeitherMovesThePanelNorStartsAnother() async {
    let gate = DirectoryGate()
    let resolver = DirectoryResolver(exists: gate.check, home: "/home", maximumChecksInFlight: 1)

    let start = await resolver.panelStart(for: "/dead/share", wait: {})
    XCTAssertEqual(start, .home(resolver.home, didNotAnswer: "/dead/share"))

    // The panel can answer before its check reaches the gate, so wait for the check to park.
    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    // The check is still parked, and it holds the only slot. A live path waits for it.
    let live = Task { await resolver.check("/live") }
    XCTAssertFalse(gate.checkedPaths.contains("/live"))

    gate.openAll()

    // The late answer lands in a finished race. It starts no second panel, and it frees the slot.
    let found = await live.value
    XCTAssertEqual(found?.path, "/live")
    XCTAssertEqual(gate.checkedPaths, ["/dead/share", "/live"])
  }

  func testAPanelStartsInHomeWithNoMessageForAMissingFolder() async {
    let resolver = DirectoryResolver.testing(home: "/home", exists: { _ in false })

    let start = await resolver.panelStart(
      for: "/gone", wait: { try? await Task.sleep(for: .seconds(3600)) })

    XCTAssertEqual(start, .home(resolver.home, didNotAnswer: nil))
  }

  func testAPanelWithNoFolderNeverChecksAnything() async {
    let recorder = Recorder()

    let resolver = DirectoryResolver.testing { path in
      recorder.record(path)
      return true
    }

    let none = await resolver.panelStart(for: nil)
    let relative = await resolver.panelStart(for: "relative")

    XCTAssertEqual(none, .home(resolver.home, didNotAnswer: nil))
    XCTAssertEqual(relative, .home(resolver.home, didNotAnswer: nil))
    XCTAssertEqual(recorder.paths, [])
  }

  /// Catches a caller cancelled before it asked, whose check still starts, and a plain check that
  /// starts to honor cancellation, which would send a cancelled terminal start to home.
  func testOnlyTheCancellableCheckGivesUpOnACancelledTask() async {
    let recorder = Recorder()

    let resolver = DirectoryResolver.testing { path in
      recorder.record(path)
      return true
    }

    let answers = Task {
      withUnsafeCurrentTask { $0?.cancel() }

      let withdrawn = await resolver.checkUnlessCancelled("/withdrawn")
      let kept = await resolver.check("/kept")

      return (withdrawn?.path, kept?.path)
    }
    let (withdrawn, kept) = await answers.value

    XCTAssertNil(withdrawn)
    XCTAssertEqual(kept, "/kept")
    XCTAssertEqual(recorder.paths, ["/kept"])
  }

  /// Keeps every job handed to it until `release`, so code that leaves its caller's actor for this
  /// executor does not run.
  private final class HeldExecutor: TaskExecutor {
    private struct State {
      var jobs: [UnownedJob] = []
      var released = false
    }

    private let state = Mutex(State())

    func enqueue(_ job: consuming ExecutorJob) {
      let job = UnownedJob(job)
      let runsNow = state.withLock { state in
        if !state.released { state.jobs.append(job) }

        return state.released
      }

      if runsNow { run(job) }
    }

    func release() {
      let held = state.withLock { state in
        state.released = true
        defer { state.jobs = [] }

        return state.jobs
      }

      for job in held { run(job) }
    }

    private func run(_ job: UnownedJob) {
      DispatchQueue.global().async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
  }

  /// Catches a cancellable check that leaves its caller's actor before it takes its place in line.
  /// Checks asked for one after another then stand in any order, and the selected tab's folder can
  /// wait behind the hidden ones.
  @MainActor
  func testACancellableCheckIsInLineBeforeItsCallerSuspends() async {
    let gate = DirectoryGate()
    let resolver = gate.resolver()
    let executor = HeldExecutor()

    let check = Task { @MainActor in
      await withTaskExecutorPreference(executor) {
        await resolver.checkUnlessCancelled("/asked")
      }
    }
    let isChecking = await gate.waitForCheck(timeout: 5)

    XCTAssertTrue(isChecking, "the check left its caller's actor first")

    executor.release()
    gate.openAll()
    _ = await check.value
  }

  func testHomeNeedsNoCheck() {
    let recorder = Recorder()

    let resolver = DirectoryResolver.testing(home: "/home") { path in
      recorder.record(path)
      return false
    }

    XCTAssertEqual(resolver.home.path, "/home")
    XCTAssertEqual(recorder.paths, [])
  }

  func testTheRealCheckSeesADirectoryAndAFile() throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "resolver-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let file = root.appending(path: "file")
    try Data().write(to: file)

    XCTAssertTrue(DirectoryResolver.isLocalDirectory(root.path))
    XCTAssertFalse(DirectoryResolver.isLocalDirectory(file.path))
    XCTAssertFalse(DirectoryResolver.isLocalDirectory(root.appending(path: "gone").path))
  }
}
