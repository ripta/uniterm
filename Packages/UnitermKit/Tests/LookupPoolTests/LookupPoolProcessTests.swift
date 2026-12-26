import Darwin
import Foundation
import HelperHost
import LookupTestSupport
import LookupWire
import XCTest

@testable import LookupPool

/// The pool over real helpers, and the helpers of a host that quits or is killed. No real call here
/// can be made to stick, so what a stuck helper does is checked by hand against a frozen server.
final class LookupPoolProcessTests: XCTestCase {
  private var folder = ""

  private static var products: URL {
    let bundle = Bundle.allBundles.first { $0.bundlePath.hasSuffix(".xctest") }

    return (bundle?.bundleURL.deletingLastPathComponent()) ?? URL(fileURLWithPath: ".")
  }

  override func setUpWithError() throws {
    let made = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-pool-\(UUID().uuidString)")

    try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: made) }

    guard let resolved = realpath(made.path, nil) else { throw POSIXError(.ENOENT) }

    defer { free(resolved) }

    folder = String(cString: resolved)

    XCTAssertEqual(mkdir(folder + "/inner", 0o700), 0)
    try Data("hello".utf8).write(to: URL(fileURLWithPath: folder + "/inner/notes.txt"))
    XCTAssertEqual(symlink("inner", folder + "/link"), 0)
  }

  private func pool() -> LookupPool {
    let pool = LookupPool(
      starter: LookupHelperStarter(
        location: HelperLocation(url: Self.products.appending(path: "LookupHelper"))))

    addTeardownBlock { pool.endAll() }

    return pool
  }

  private func path(_ text: String) throws -> LookupPath {
    try XCTUnwrap(LookupPath(text))
  }

  /// Catches the pool and the helper disagreeing about a link, a listing, or a passed file.
  func testARealHelperFollowsALinkAndPassesTheFile() async throws {
    let pool = pool()
    let linked = try path(folder + "/link/notes.txt")

    let opened = await pool.answer(.open(linked), for: .noPane)

    guard case .yes(.opened(let found, let at)) = opened else { return XCTFail("\(opened)") }

    XCTAssertEqual(at.text, folder + "/inner/notes.txt")
    XCTAssertEqual(found.realPath, at)
    XCTAssertEqual(try found.file?.read(upTo: 16, at: 0), Data("hello".utf8))

    let missing = await pool.answer(
      .info(try path(folder + "/absent"), followsLink: true), for: .pane)

    XCTAssertEqual(Recorder.describe(missing), "no \(ENOENT)")
  }

  /// Catches a check of a passed file that hangs, as on a mount that stopped answering, holding back
  /// the end of its helper. The pool would then start no other helper for that drive.
  func testACheckOfAPassedFileThatHangsDoesNotKeepItsHelperFromEnding() async throws {
    let checking = expectation(description: "the passed file is checked")
    let release = DispatchSemaphore(value: 0)
    let checks = LookupFileChecks { descriptor, found in
      checking.fulfill()
      release.wait()

      return fstat(descriptor, found)
    }
    let clock = FakeClock()
    let share = MountedVolume.fake(folder, identifier: 9)
    let pool = LookupPool(
      starter: LookupHelperStarter(
        location: HelperLocation(url: Self.products.appending(path: "LookupHelper")),
        checks: checks),
      mounts: { [.root, .data, share] }, schedule: clock.schedule)

    addTeardownBlock {
      release.signal()
      pool.endAll()
    }

    let opening = pool.start(.open(try path(folder + "/inner/notes.txt")), for: .pane) { _ in }

    await fulfillment(of: [checking], timeout: 30)

    opening.withdraw()
    pool.settle()
    clock.advance(LookupPoolLimits().stuckAfter)
    pool.settle()

    let answered = expectation(description: "another helper answers for the drive")

    pool.start(.info(try path(folder + "/inner/notes.txt"), followsLink: true), for: .pane) {
      event in
      if case .finished(.yes) = event { answered.fulfill() }
    }

    await fulfillment(of: [answered], timeout: 30)
  }

  /// Catches lookups lost when a real helper dies with them unread, or answered more than once.
  func testLookupsHeldByAHelperThatDiesAreEachAnsweredOnce() async throws {
    let pool = pool()
    let first = await pool.answer(.info(try path(folder), followsLink: true), for: .pane)

    XCTAssertEqual(Recorder.describe(first), "yes folder \(folder)")

    let helper = try XCTUnwrap(pool.helperProcessIDs.first)

    // Stopped, it holds what it is sent, and then dies with it.
    XCTAssertEqual(kill(helper, SIGSTOP), 0)

    let answered = expectation(description: "every lookup is answered")
    answered.expectedFulfillmentCount = 4
    answered.assertForOverFulfill = true

    for _ in 0..<4 {
      pool.start(.info(try path(folder), followsLink: true), for: .pane) { event in
        if case .finished(.yes) = event { answered.fulfill() }
      }
    }

    pool.settle()
    XCTAssertEqual(kill(helper, SIGKILL), 0)

    await fulfillment(of: [answered], timeout: 30)
    XCTAssertNotEqual(pool.helperProcessIDs.first, helper)
  }

  /// Catches a real helper that does not answer another lookup once a long listing is left part way.
  /// That the pool does not end the helper for it is shown with the fake clock.
  func testAListingLeftPartWayDoesNotHoldUpAnother() async throws {
    let many = folder + "/many"

    XCTAssertEqual(mkdir(many, 0o700), 0)

    for index in 0..<20_000 { close(open("\(many)/entry-\(index)", O_WRONLY | O_CREAT, 0o600)) }

    let pool = pool()
    let began = expectation(description: "rows arrive")
    began.assertForOverFulfill = false

    let ticket = pool.start(.list(try path(many), watch: nil), for: .pane) { event in
      if case .entries = event { began.fulfill() }
    }

    await fulfillment(of: [began], timeout: 30)

    let helper = pool.helperProcessIDs

    ticket.withdraw()

    let found = await pool.answer(.info(try path(folder), followsLink: true), for: .pane)

    XCTAssertEqual(Recorder.describe(found), "yes folder \(folder)")
    XCTAssertEqual(pool.helperProcessIDs, helper)
  }

  // MARK: The host's end

  private struct Host {
    let process: Process
    let input: FileHandle
    let output: FileHandle
    var helper: pid_t
  }

  private func host() throws -> Host {
    let process = Process()
    let input = Pipe()
    let output = Pipe()

    process.executableURL = Self.products.appending(path: "LookupPoolHostFixture")
    process.arguments = [Self.products.appending(path: "LookupHelper").path]
    process.standardInput = input
    process.standardOutput = output
    try process.run()

    addTeardownBlock {
      if process.isRunning { process.terminate() }
    }

    try input.fileHandleForWriting.write(
      contentsOf: Data("ask one pane info \(folder)\n".utf8))

    var text = ""

    while !text.contains("event one yes") {
      let data = output.fileHandleForReading.availableData

      guard !data.isEmpty else { throw POSIXError(.EPIPE) }

      text += String(decoding: data, as: UTF8.self)
    }

    let line = try XCTUnwrap(text.split(separator: "\n").first { $0.contains(" started ") })
    let helper = try XCTUnwrap(line.split(separator: " ").last.flatMap { pid_t($0) })

    return Host(
      process: process, input: input.fileHandleForWriting,
      output: output.fileHandleForReading, helper: helper)
  }

  private func gone(_ pid: pid_t) -> XCTestExpectation {
    let gone = expectation(description: "the helper is gone")
    let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit)

    gone.assertForOverFulfill = false
    source.setEventHandler { gone.fulfill() }
    source.activate()
    addTeardownBlock { source.cancel() }

    // It may have gone before the source was armed.
    if kill(pid, 0) != 0, errno == ESRCH { gone.fulfill() }

    return gone
  }

  /// Catches a helper left behind by a quit.
  func testNoHelperRemainsAfterTheHostQuits() async throws {
    let host = try host()
    let gone = gone(host.helper)

    try host.input.write(contentsOf: Data("quit\n".utf8))

    await fulfillment(of: [gone], timeout: 30)
  }

  /// Catches a helper left behind by a crash of uniterm, which sends it no signal.
  func testNoHelperRemainsAfterTheHostIsKilled() async throws {
    let host = try host()
    let gone = gone(host.helper)

    XCTAssertEqual(kill(host.process.processIdentifier, SIGKILL), 0)

    await fulfillment(of: [gone], timeout: 30)
  }
}
