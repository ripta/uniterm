import BrowserModel
import EasyListConversion
import Foundation
import HelperHost
import ListWire
import XCTest
import os

@testable import BrowserApplet

/// Drives the list converter helper under the supervisor that ships in the app. The package helper
/// is the unsandboxed build beside the test bundle. A debug helper reads a fault marker at the start
/// of a text, so a test can crash, stop, spin, or bloat a real process.
///
/// The limit tests use a clock and a scheduler of their own. They fire the watchdog by hand, so no
/// test waits for a bound to pass. A helper's own answers still take real time, which the loops here
/// wait out with short polls.
@MainActor
final class ListConverterJobTests: XCTestCase, ScaleMeasuring {
  private static let costGate = "UNITERM_LIST_COST"

  static func packageHelper() -> URL {
    let bundle = Bundle.allBundles.first { $0.bundlePath.hasSuffix(".xctest") }
    let products = bundle?.bundleURL.deletingLastPathComponent()

    return (products ?? URL(fileURLWithPath: ".")).appendingPathComponent("ListConverterHelper")
  }

  private final class Clock: @unchecked Sendable {
    var now = ContinuousClock.now
  }

  private func settings(
    _ location: URL? = ListConverterJobTests.packageHelper(), timeBound: Duration = .seconds(5),
    pongGrace: Duration = .seconds(2), footprintCap: Int = 512 << 20
  ) -> ListConverterSettings {
    var found = ListConverterSettings(location: HelperLocation(url: location))

    found.timeBound = timeBound
    found.pongGrace = pongGrace
    found.footprintCap = footprintCap

    return found
  }

  /// A scheduler that never fires. The test ticks the job itself.
  private let silent: BrowserWaitScheduler = { _, _ in {} }

  /// Runs `text` through a job whose clock moves one second at each tick, and ticks until it ends.
  ///
  /// With `afterFirstEvent`, no tick runs until the helper's first bytes have arrived. A helper
  /// that is a shell script starts in real time, and a few ticks are enough to outrun its start.
  ///
  /// With `clockStopped`, the injected clock never moves, so the time bound and the pong grace can
  /// never fire. A test of the footprint cap uses it, since the helper's footprint grows in real
  /// time and a clock limit could otherwise end the helper first.
  private func runLimited(
    _ text: Data, settings: ListConverterSettings, afterFirstEvent: Bool = false,
    clockStopped: Bool = false
  ) async -> (Result<ContentBlockingConverted, ListConvertEnd>, ListConverterJob) {
    let clock = Clock()
    let job = ListConverterJob(settings: settings, scheduler: silent, clock: { clock.now })

    var done = false
    var heard = !afterFirstEvent

    job.onHelperEvent = { heard = true }

    let finished = Task { @MainActor () -> Result<ContentBlockingConverted, ListConvertEnd> in
      let result = await job.run(text: text)

      done = true

      return result
    }

    // The poll is real time on purpose. The job's watchdog reads the injected clock, which moves
    // one second per tick, and the child process runs in real time. Ticking faster than the child
    // answers would end a healthy helper at the bound, and the job publishes no event to wait on.
    for _ in 0..<4000 {
      if done { break }

      try? await Task.sleep(for: .milliseconds(5))

      if !heard { continue }

      if !clockStopped { clock.now += .seconds(1) }

      job.tick()
    }

    // A stopped clock leaves no limit to end a helper that never passes the cap. Cancelling makes
    // the test fail with `cancelled` instead of hanging.
    if !done { job.cancel() }

    return (await finished.value, job)
  }

  private func script(_ body: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-list-job-\(UUID().uuidString)", directoryHint: .isDirectory)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let url = folder.appending(path: "helper")

    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)

    return url
  }

  private static let sample = Data(
    "[Adblock Plus 2.0]\n! sample\n||ads.example^\n@@||ads.example/ok.js$script\n##.ad\n".utf8)

  private func failure(of result: Result<ContentBlockingConverted, ListConvertEnd>)
    -> ListConvertEnd?
  {
    if case .failure(let end) = result { return end }

    return nil
  }

  /// Catches a helper whose output differs from the library's, such as one built from other code.
  func testAConversionInTheHelperEqualsTheLibrarysBytes() async throws {
    let converted = try await LiveListConverter(settings: settings()).convert(Self.sample)
    let direct = EasyListConverter.convert(
      text: String(decoding: Self.sample, as: UTF8.self), options: ConversionOptions())

    XCTAssertEqual(converted.json, Data(direct.output))
    XCTAssertEqual(converted.summary.converter, EasyListConverter.converterVersion)
    XCTAssertEqual(converted.summary.ruleCount, direct.ruleCount)
  }

  /// Catches a rejection that reaches the app as a crash or loses the reason.
  func testARejectedListReportsWhyAndKeepsTheHelperRunning() async {
    let text = Data("[Adblock Plus 2.0]\n||ads.example^\n@@||ads.example/x^$somethingnew\n".utf8)

    do {
      _ = try await LiveListConverter(settings: settings()).convert(text)

      XCTFail("a list with an exception that cannot be bounded converted")
    } catch {
      XCTAssertTrue(error.message.contains("cannot be bounded"), error.message)
      XCTAssertEqual(error.summary?.unboundedExceptions, 1)
    }
  }

  func testAMissingHelperIsReportedAsUnavailable() async {
    let job = ListConverterJob(
      settings: settings(URL(fileURLWithPath: "/nonexistent/helper")), scheduler: silent)

    let result = await job.run(text: Self.sample)

    guard case .helper(.unavailable) = failure(of: result) else {
      return XCTFail("\(result)")
    }
  }

  /// Catches a cancel that waits for a helper to exit, which one stuck in the kernel never does.
  func testACancelReturnsThoughTheHelperNeverExits() async throws {
    var never = settings(try script("exec /bin/sleep 30"))

    never.reaping = HelperReaping(reap: { _ in nil })

    let job = ListConverterJob(settings: never, scheduler: silent)
    let finished = Task { @MainActor in await job.run(text: Self.sample) }

    while job.processID == nil { await Task.yield() }

    let pid = try XCTUnwrap(job.processID)

    addTeardownBlock {
      var status: Int32 = 0

      waitpid(pid, &status, 0)
    }
    job.cancel()

    let result = await finished.value

    XCTAssertEqual(failure(of: result), .cancelled)
  }

  /// Catches a helper that is gone but not reaped leaving the conversion to wait for good.
  func testAHelperWhoseExitIsSlowEndsTheConversion() async throws {
    var slow = settings(try script("exit 0"))
    let held = OSAllocatedUnfairLock<pid_t?>(initialState: nil)

    slow.reaping = HelperReaping(
      reap: { pid in
        held.withLock { $0 = pid }

        return nil
      }, exitDelay: .milliseconds(1))

    // A child left unreaped would fail a later test that counts the process's children.
    addTeardownBlock {
      var status: Int32 = 0

      if let pid = held.withLock({ $0 }) { waitpid(pid, &status, 0) }
    }

    let job = ListConverterJob(settings: slow, scheduler: silent)
    let result = await job.run(text: Self.sample)

    XCTAssertEqual(failure(of: result), .helper(.crashed("The list converter stopped.")))
  }

  func testACrashingHelperEndsTheConversionWithoutTakingTheAppDown() async {
    let (result, _) = await runLimited(
      Data("UNITERM-FAULT crash\nrest".utf8), settings: settings())

    guard case .helper(.crashed(let text)) = failure(of: result) else {
      return XCTFail("\(result)")
    }

    XCTAssertTrue(text.contains("signal"), text)
  }

  func testAStoppedHelperIsEndedAsUnresponsive() async {
    let (result, _) = await runLimited(Data("UNITERM-FAULT stop\nrest".utf8), settings: settings())

    XCTAssertEqual(failure(of: result), .helper(.unresponsive))
  }

  func testAHelperThatAnswersPingsPastTheTimeBoundIsEndedAtTheBound() async {
    let (result, _) = await runLimited(Data("UNITERM-FAULT spin\nrest".utf8), settings: settings())

    XCTAssertEqual(failure(of: result), .helper(.overranTimeBound))
  }

  func testAHelperPastTheFootprintCapIsEnded() async {
    let (result, job) = await runLimited(
      Data("UNITERM-FAULT balloon:300\nrest".utf8), settings: settings(footprintCap: 150 << 20),
      clockStopped: true)

    XCTAssertEqual(failure(of: result), .helper(.overFootprint))
    XCTAssertGreaterThan(job.lastFootprint ?? 0, 150 << 20)
  }

  /// Catches the time bound deciding a footprint test. A helper that is slow to grow past the cap
  /// must still end over its footprint. CI once saw the real helper at 149 MB of a 150 MiB cap when
  /// the injected clock passed the 5 s bound, and the job ended it as overrunning its time. The
  /// wrapper starts the helper 0.5 s late, which stands for a loaded machine.
  func testAHelperSlowToPassTheFootprintCapIsStillEndedForItsFootprint() async throws {
    let url = try script("sleep 0.5\nexec '\(Self.packageHelper().path)'")
    let (result, job) = await runLimited(
      Data("UNITERM-FAULT balloon:300\nrest".utf8),
      settings: settings(url, footprintCap: 150 << 20), clockStopped: true)

    XCTAssertEqual(failure(of: result), .helper(.overFootprint))
    XCTAssertGreaterThan(job.lastFootprint ?? 0, 150 << 20)
  }

  /// Catches a tick after the cap ended the helper that reads the dying process again. A helper
  /// that is killed but not yet reaped can report no footprint, and that read replaced the one
  /// that passed the cap. The test makes the two ticks run back to back, so no helper event can
  /// land between them.
  func testATickAfterTheCapEndedTheHelperKeepsTheFootprintThatEndedIt() async throws {
    let url = try script("exec sleep 30")
    var reads = [200 << 20, 0]

    let job = ListConverterJob(
      settings: settings(url, footprintCap: 150 << 20), scheduler: silent,
      footprint: { _ in reads.isEmpty ? 0 : reads.removeFirst() })

    let finished = Task { @MainActor in await job.run(text: Self.sample) }

    while job.processID == nil { await Task.yield() }

    job.tick()
    job.tick()

    let result = await finished.value

    XCTAssertEqual(failure(of: result), .helper(.overFootprint))
    XCTAssertEqual(job.lastFootprint, 200 << 20)
  }

  func testGarbageFromTheHelperIsRefusedAsMisbehavior() async throws {
    let url = try script(#"printf '\377\377\377\377\377\377\377\377' >&3"#)
    let (result, _) = await runLimited(
      Self.sample, settings: settings(url), afterFirstEvent: true)

    guard case .helper(.misbehaved) = failure(of: result) else { return XCTFail("\(result)") }
  }

  func testAHelperOfAnotherVersionIsRefusedBeforeAnyListMoves() async throws {
    let url = try script(#"printf '\001\000\000\000\004\000\002\000\003' >&3; exec sleep 30"#)
    let (result, _) = await runLimited(
      Self.sample, settings: settings(url), afterFirstEvent: true)

    XCTAssertEqual(failure(of: result), .helper(.versionMismatch))
  }

  /// Catches a watchdog that runs while the helper has not started. A shell that takes half a second
  /// to write its first bytes must still end as the helper's own answer.
  func testAGarbageReplyFromASlowStartingHelperIsStillMisbehavior() async throws {
    let url = try script(#"sleep 0.5; printf '\377\377\377\377\377\377\377\377' >&3"#)
    let (result, _) = await runLimited(
      Self.sample, settings: settings(url), afterFirstEvent: true)

    guard case .helper(.misbehaved) = failure(of: result) else { return XCTFail("\(result)") }
  }

  func testAVersionMismatchFromASlowStartingHelperIsStillAMismatch() async throws {
    let url = try script(
      #"sleep 0.5; printf '\001\000\000\000\004\000\002\000\003' >&3; exec sleep 30"#)
    let (result, _) = await runLimited(
      Self.sample, settings: settings(url), afterFirstEvent: true)

    XCTAssertEqual(failure(of: result), .helper(.versionMismatch))
  }

  /// A helper that never reads blocks the send of an 8 MiB text. The watchdog ends it at the bound.
  func testAHelperThatNeverReadsIsEndedWhenTheSendPassesTheBound() async throws {
    let url = try script("exec sleep 30")
    let text = Data(repeating: UInt8(ascii: "a"), count: ListProtocol.maxTextBytes)
    let (result, _) = await runLimited(text, settings: settings(url))

    XCTAssertEqual(failure(of: result), .helper(.unresponsive))
  }

  func testCancellingEndsTheHelperAtOnce() async {
    let job = ListConverterJob(settings: settings(), scheduler: silent)
    let finished = Task { @MainActor in await job.run(text: Data("UNITERM-FAULT stop\nx".utf8)) }

    while job.processID == nil { await Task.yield() }

    job.cancel()

    let result = await finished.value

    XCTAssertEqual(failure(of: result), .cancelled)
  }

  func testEveryEndReadsAsAMessageWithoutAHelperName() {
    let ends: [HelperEnd] = [
      .crashed("c"), .unresponsive, .overranTimeBound, .overFootprint, .misbehaved("m"),
      .versionMismatch, .unavailable("u"),
    ]

    for end in ends {
      let failure = LiveListConverter.failure(for: .helper(end))

      XCTAssertFalse(failure.message.isEmpty)
      XCTAssertFalse(failure.message.contains("Helper"), failure.message)
    }
  }

  // MARK: Measurement

  /// Prints the wall time and the peak footprint of a conversion at the starter list's size and at
  /// the largest text the bound allows to convert. The numbers set `ListConverterSettings` and go in
  /// the proposal's log.
  func testTheHelperConvertsAtTheBoundsWithinItsLimits() async throws {
    try requireCostGate(Self.costGate)

    var inputs: [(String, Data)] = []

    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()

    let cache = root.appending(path: ".cache/starter-list")

    if let commit = try? FileManager.default.contentsOfDirectory(atPath: cache.path).first {
      let folder = cache.appending(path: "\(commit)/inputs")
      let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
      var text = Data()

      for name in names { text.append(try Data(contentsOf: folder.appending(path: name))) }

      inputs.append(("starter inputs", text))
    }

    for megabytes in [2, 4, 7] {
      var hiding = "[Adblock Plus 2.0]\n"
      var index = 0

      while hiding.utf8.count < megabytes << 20 {
        hiding +=
          index % 2 == 0
          ? "site\(index % 700).example.com##.promo-\(index)\n" : "##.sponsored-\(index)\n"
        index += 1
      }

      inputs.append(("\(megabytes) MiB of hiding", Data(hiding.utf8)))
    }

    var wide = Data(repeating: UInt8(ascii: "!"), count: ListProtocol.maxTextBytes - 1)

    wide[wide.count - 1] = 10
    inputs.append(("8 MiB of comments", wide))

    for (name, text) in inputs {
      for _ in 0..<(name == "starter inputs" ? 3 : 1) {
        var settings = settings(timeBound: .seconds(600), pongGrace: .seconds(30))

        settings.footprintCap = 8 << 30

        let job = ListConverterJob(settings: settings, scheduler: BrowserServices.realWaitScheduler)
        let clock = ContinuousClock()
        let start = clock.now
        let result = await job.run(text: text)
        let seconds =
          Double((clock.now - start).components.seconds)
          + Double((clock.now - start).components.attoseconds) / 1e18

        var outcome = "failed"

        if case .success(let converted) = result {
          outcome = "\(converted.summary.ruleCount) rules, \(converted.json.count) bytes"
        }

        if case .failure(.declined(_, let why, _)) = result { outcome = "declined: \(why)" }

        print(
          "LIST CONVERTER COST \(name): \(text.count) bytes in; \(outcome); wall \(String(format: "%.2f", seconds)) s; peak footprint \((job.peakFootprint ?? 0) >> 20) MiB"
        )
      }
    }
  }
}
