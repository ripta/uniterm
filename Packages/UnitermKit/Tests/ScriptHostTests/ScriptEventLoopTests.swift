import Darwin
import Foundation
import ScriptTestSupport
import ScriptWire
import StatusKit
import XCTest

@testable import ScriptHost

/// A script that waits on Janet's event loop, through the real helper and the real host.
///
/// `ev/sleep` suspends a fiber until the loop resumes it. These prove that each top-level form
/// runs the loop until its own fibers have ended, that an error after a wait is reported as any
/// script error is, and that Ctrl-C ends a wait and everything the form started. The sleeps are
/// a fraction of a second, since the loop is the thing under test. They cannot prove a wait in a
/// package's module, which `ControllerRunTests` covers.
@MainActor
final class ScriptEventLoopTests: XCTestCase {
  private var directory: URL!
  private var center: StatusCenter!
  private var host: ScriptHost!
  private var windows: FakeWindowAPI!

  override func setUp() async throws {
    directory = try ScriptFixtures.makeSocketDirectory()
    center = StatusCenter()
    windows = FakeWindowAPI()

    let center = center!

    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { center.requestProducer(for: $0) }, windows: windows, reaper: .inert)
    host.start()

    recordTestProcessAsSessionRoot(host)
  }

  override func tearDown() async throws {
    host.stop()
    try? FileManager.default.removeItem(at: directory)
  }

  private func environment(_ channel: ScriptReplChannel) -> [String: String] {
    [ScriptProtocol.replTokenVariable: channel.launch.token]
  }

  // MARK: Files

  /// Catches a form whose function drops everything after `ev/sleep`. The sleep is inside a
  /// function the form calls, so only a loop run after the form lets `after` print, and it must
  /// print before the next form's `end`.
  func testAFunctionThatSleepsFinishesBeforeTheNextFormRuns() async throws {
    let start = ContinuousClock.now
    let run = try await ScriptFixtures.run(
      socket: host.instanceAddress, script: ScriptFixtures.script("ev-sleep-function"))
    let elapsed = ContinuousClock.now - start

    XCTAssertEqual(run.status, 0, run.standardError)
    XCTAssertEqual(run.standardOutput, "before\nafter\nend\n")
    XCTAssertGreaterThan(elapsed, .milliseconds(150), "the script did not wait")
  }

  /// Catches a spawned fiber that outlives its form. The fiber sleeps, so it prints only when the
  /// loop runs, and it must print before the next form does.
  func testAFiberAFormSpawnedEndsBeforeTheNextFormRuns() async throws {
    let run = try await ScriptFixtures.run(
      socket: host.instanceAddress, script: ScriptFixtures.script("ev-spawn-forms"))

    XCTAssertEqual(run.status, 0, run.standardError)
    XCTAssertEqual(run.standardOutput, "spawned\nnext\n")
  }

  /// Catches an error after a wake that is swallowed, or that reaches the user twice. It must name
  /// the script and the line of the `error` call, like a synchronous error, and no later form
  /// may run.
  func testAnErrorAfterAWaitIsReportedOnceAsAScriptError() async throws {
    let run = try await ScriptFixtures.run(
      socket: host.instanceAddress, script: ScriptFixtures.script("ev-sleep-error"))

    XCTAssertEqual(run.status, 1, run.standardError)
    XCTAssertTrue(run.standardError.contains("ev-sleep-error.janet:3"), run.standardError)
    XCTAssertTrue(run.standardError.contains("runtime error"), run.standardError)
    XCTAssertEqual(run.standardError.components(separatedBy: "failed after the wait").count, 2)
    XCTAssertFalse(run.standardOutput.contains("not reached"), run.standardOutput)
  }

  /// Catches a Ctrl-C that cannot wake the event loop, and a form that outlives its interrupt.
  /// The script waits 30 s with a spawned fiber that would print after 1 s. The helper must end
  /// as interrupted at once, and neither that fiber nor the next form may run.
  func testCtrlCEndsAWaitAndEverythingTheFormStarted() async throws {
    let process = try ScriptFixtures.start(
      socket: host.instanceAddress, script: ScriptFixtures.script("ev-sleep-long"))

    defer { process.signal(SIGKILL) }

    let waiting = await waitUntil { self.center.history.map(\.text).contains("waiting") }

    XCTAssertTrue(waiting, "the script never reached its wait")

    let start = ContinuousClock.now

    try await Task.sleep(for: .milliseconds(100))
    XCTAssertTrue(process.isRunning, "the script ended before the interrupt")
    XCTAssertEqual(process.signal(SIGINT), .sent)

    let run = try await ScriptFixtures.finish(process)

    XCTAssertEqual(run.exit, .exited(130), run.standardError)
    XCTAssertLessThan(ContinuousClock.now - start, .seconds(5), "the interrupt waited out a sleep")
    XCTAssertTrue(run.standardError.contains("interrupted"), run.standardError)
    XCTAssertFalse(run.standardError.contains("error"), "an interrupt read as a failure")
    XCTAssertFalse(run.standardOutput.contains("ran"), run.standardOutput)
  }

  /// Catches an interrupt that waits out a deadline. `ev/with-deadline` leaves a timer queued for
  /// 30 s, and ending the form must not wait for it.
  func testCtrlCEndsAWaitUnderADeadlineAtOnce() async throws {
    let process = try ScriptFixtures.start(
      socket: host.instanceAddress, script: ScriptFixtures.script("ev-deadline-long"))

    defer { process.signal(SIGKILL) }

    let waiting = await waitUntil { self.center.history.map(\.text).contains("waiting") }

    XCTAssertTrue(waiting, "the script never reached its wait")

    let start = ContinuousClock.now

    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(process.signal(SIGINT), .sent)

    let run = try await ScriptFixtures.finish(process)

    XCTAssertEqual(run.exit, .exited(130), run.standardError)
    XCTAssertLessThan(
      ContinuousClock.now - start, .seconds(2), "the interrupt waited out a deadline")
    XCTAssertFalse(run.standardOutput.contains("ran"), run.standardOutput)
  }

  // MARK: REPL

  /// Catches an entry that returns before its wait ends. The entry's own print must come before
  /// its value, and the value must be the one after the sleep.
  func testAnEntryThatSleepsPrintsItsValueAfterTheWait() async throws {
    let channel = openTestRepl(host: host, history: [])
    let events = ReplEvents(channel)
    let repl = try ReplProcess(address: channel.launch.address, environment: environment(channel))

    expect(await waitUntil { events.attachedProcess != nil })

    repl.write("(do (ev/sleep 0.2) (print \"woke\") 7)\n")

    expect(await repl.waitForOutput("woke\n7\n", timeout: .seconds(10)), repl.standardOutput)

    channel.end()
  }

  /// Catches a Ctrl-C that leaves an entry waiting, one that returns to the prompt with the
  /// entry's fibers still scheduled, and a prompt that stays dead afterward. A fiber the entry
  /// spawned would print during the next entry's own sleep.
  func testCtrlCDuringAnEntrysWaitReturnsToAWorkingPrompt() async throws {
    let channel = openTestRepl(host: host, history: [])
    let events = ReplEvents(channel)
    let repl = try ReplProcess(address: channel.launch.address, environment: environment(channel))

    expect(await waitUntil { events.attachedProcess != nil })

    repl.write("(do (ev/spawn (ev/sleep 0.6) (print \"ghost\")) (ev/sleep 30))\n")

    expect(await waitUntil { events.lastEvaluating == true })

    try await Task.sleep(for: .milliseconds(100))
    repl.sendInterrupt()

    expect(await repl.waitForError("interrupted", timeout: .seconds(10)), repl.standardError)
    expect(await waitUntil { events.lastEvaluating == false })

    repl.write("(do (ev/sleep 1) :done)\n")

    expect(await repl.waitForOutput(":done\n", timeout: .seconds(10)), repl.standardOutput)
    XCTAssertFalse(repl.standardOutput.contains("ghost"), "a fiber outlived its interrupted entry")

    channel.end()
  }

  /// Catches Janet's task table naming a fiber the collector has freed. A fiber that parks on a
  /// channel nothing else names is collected inside the same form. Its table entry must go with
  /// it, since `ev/all-tasks` and the walk at an interrupt would otherwise read freed memory.
  ///
  /// Both forms wait and collect, so the driver fiber is in the table for each. Only the parked
  /// fiber differs. A fresh table entry for a freed fiber shows as a count one higher.
  func testCollectedParkedFiberLeavesTheTaskTable() async throws {
    let channel = openTestRepl(host: host, history: [])
    let events = ReplEvents(channel)
    let repl = try ReplProcess(address: channel.launch.address, environment: environment(channel))

    expect(await waitUntil { events.attachedProcess != nil })

    repl.write("(defn park [] (ev/spawn (ev/take (ev/chan))) nil)\n")

    expect(await waitUntil { events.lastEvaluating == false })

    repl.write(
      "(print \"BASE-\" (do (ev/sleep 0.05) (gccollect) (length (ev/all-tasks))) \"-END\")\n")

    expect(await repl.waitForOutput("-END\n", timeout: .seconds(10)), repl.standardOutput)
    expect(await waitUntil { events.lastEvaluating == false })

    repl.write(
      "(print \"CHECK-\" (do (park) (ev/sleep 0.05) (gccollect) (length (ev/all-tasks))) \"-END\")\n"
    )

    expect(await repl.waitForOutput("CHECK-", timeout: .seconds(10)), repl.standardOutput)
    expect(
      await pollUntil(timeout: .seconds(10)) {
        repl.standardOutput.components(separatedBy: "-END\n").count == 3
      }, repl.standardOutput)

    func count(after label: String) throws -> Int {
      let output = repl.standardOutput
      let start = try XCTUnwrap(output.range(of: label), output)
      let digits = output[start.upperBound...].prefix { $0.isNumber }

      return try XCTUnwrap(Int(digits), output)
    }

    XCTAssertEqual(
      try count(after: "CHECK-"), try count(after: "BASE-"),
      "a collected fiber stayed in the task table")

    channel.end()
  }

  /// Catches an interrupted entry whose fibers stay in Janet's task table. Each Ctrl-C would add
  /// more for the rest of the REPL's life. The table does not keep a fiber alive, so a stale entry
  /// may also name a fiber the collector has freed, and the next Ctrl-C reads every entry.
  ///
  /// The entry leaves two fibers behind: the one it spawned and its own. The count is read through
  /// `ev/all-tasks` before and after, since the baseline is Janet's to choose.
  func testCtrlCDuringAnEntrysWaitLeavesNoFiberInTheTaskTable() async throws {
    let channel = openTestRepl(host: host, history: [])
    let events = ReplEvents(channel)
    let repl = try ReplProcess(address: channel.launch.address, environment: environment(channel))

    expect(await waitUntil { events.attachedProcess != nil })

    repl.write("(print \"BEFORE-\" (length (ev/all-tasks)) \"-END\")\n")

    expect(await repl.waitForOutput("-END\n", timeout: .seconds(10)), repl.standardOutput)
    expect(await waitUntil { events.lastEvaluating == false })

    repl.write("(do (ev/spawn (ev/sleep 0.6)) (ev/sleep 30))\n")

    expect(await waitUntil { events.lastEvaluating == true })

    try await Task.sleep(for: .milliseconds(100))
    repl.sendInterrupt()

    expect(await repl.waitForError("interrupted", timeout: .seconds(10)), repl.standardError)
    expect(await waitUntil { events.lastEvaluating == false })

    repl.write("(print \"AFTER-\" (length (ev/all-tasks)) \"-END\")\n")

    expect(await repl.waitForOutput("AFTER-", timeout: .seconds(10)), repl.standardOutput)
    expect(
      await pollUntil(timeout: .seconds(10)) {
        repl.standardOutput.components(separatedBy: "-END\n").count == 3
      }, repl.standardOutput)

    func count(after label: String) throws -> Int {
      let output = repl.standardOutput
      let start = try XCTUnwrap(output.range(of: label), output)
      let digits = output[start.upperBound...].prefix { $0.isNumber }

      return try XCTUnwrap(Int(digits), output)
    }

    XCTAssertEqual(
      try count(after: "AFTER-"), try count(after: "BEFORE-"),
      "an interrupted entry left fibers in the task table")
    XCTAssertFalse(
      repl.standardError.contains("cannot resume"),
      "clearing the task table showed the user Janet's own error")

    channel.end()
  }

  /// Catches a deadline timer that outlives an interrupted entry. The next entry's loop would
  /// wait on it, so the next entry must print its value long before the 30 s deadline.
  func testCtrlCDuringAnEntrysDeadlineLeavesNoTimerForTheNextEntry() async throws {
    let channel = openTestRepl(host: host, history: [])
    let events = ReplEvents(channel)
    let repl = try ReplProcess(address: channel.launch.address, environment: environment(channel))

    expect(await waitUntil { events.attachedProcess != nil })

    repl.write("(ev/with-deadline 30 (ev/sleep 30))\n")

    expect(await waitUntil { events.lastEvaluating == true })

    try await Task.sleep(for: .milliseconds(100))
    repl.sendInterrupt()

    expect(await repl.waitForError("interrupted", timeout: .seconds(2)), repl.standardError)
    expect(await waitUntil { events.lastEvaluating == false })

    repl.write("(do (ev/sleep 0.1) 7)\n")

    expect(await repl.waitForOutput("7\n", timeout: .seconds(2)), repl.standardOutput)

    channel.end()
  }
}
