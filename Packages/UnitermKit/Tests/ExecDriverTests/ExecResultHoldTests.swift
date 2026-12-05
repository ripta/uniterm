import AppletFixtures
import AppletKit
import ExecTestSupport
import Foundation
import StatusKit
import XCTest

@testable import ExecDriver

/// The read hold, run against a real driver process and a fixture that keeps results under
/// handles. Each test waits on a real child's pipes, since only the pipes fill the retained
/// outbound bound and only a real writer thread frees it. No cheaper layer proves that a driver
/// that sends every read before it reads its stdin is held and not ended.
@MainActor
final class ExecResultHoldTests: XCTestCase {
  private var center: StatusCenter!
  private var applet: ResultFixture!
  private var dispatcher: ControlDispatcher!
  private var ended: [ExecDriverChannel.End] = []
  private var channels: [ExecDriverChannel] = []

  override func setUp() async throws {
    center = StatusCenter()
    applet = ResultFixture()
    dispatcher = ControlDispatcher()
    ended = []
  }

  override func tearDown() async throws {
    for channel in channels { channel.close() }

    channels = []
  }

  private func start(
    _ mode: String, _ rest: [String], host: ExecDriverChannel.HostHandler? = nil
  ) throws -> ExecDriverChannel {
    let declaration = try ExecDeclaration(
      arguments: ExecTestDriver.arguments(mode, type: ResultFixture.typeID, schema: "0.0", rest),
      directory: nil, environmentKeys: [])
    let environment = try XCTUnwrap(ExecEnvironment.current())
    let launch = try ExecLaunch(declaration: declaration, environment: [:], home: environment.home)

    let channel = ExecDriverChannel(
      launch: launch, environment: environment, applet: applet,
      paneIdentity: "p:own-pane", dispatcher: dispatcher, authority: { nil },
      producer: { [weak self] _ in self?.center.issueProducer(kind: .applet, name: "driver") },
      host: host,
      onEnd: { [weak self] end in self?.ended.append(end) })

    channels.append(channel)
    try channel.start()

    return channel
  }

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 60, file: StaticString = #filePath, line: UInt = #line,
    _ condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(timeout)

    while !condition() {
      guard Date() < deadline else {
        XCTFail("timed out waiting until \(what)", file: file, line: line)
        return
      }

      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private var historyTexts: [String] { center.history.map(\.text) }

  /// Catches a driver that is ended because it sent every read of a result at the per-result cap
  /// before it read a byte of stdin. The app holds the reads, runs them as the queue drains, and
  /// the driver joins every chunk by offset and finds each byte where the fixture put it.
  func testADriverThatSendsEveryReadBeforeReadingItsStdinGetsEveryChunkAndIsNotEnded() async throws
  {
    let size = ResultLimits.live.bytesPerResult
    let chunk = ResultLimits.live.driverChunkBytes

    _ = try start("burst-reads", ["\(size)", "\(chunk)", "1.0"])

    await waitUntil("the driver joins the result") {
      historyTexts.contains { $0.hasPrefix("joined ") }
    }

    XCTAssertTrue(historyTexts.contains("joined \(size) bytes ok busy 0"), "\(historyTexts)")
    XCTAssertTrue(ended.isEmpty, "\(ended)")
  }

  /// Catches a hold that covers only a driver's own pane. A browser's reads reach it as member
  /// commands, through the window's host request. The same burst, sent to another pane's identity,
  /// is held, run through the host's own dispatch, and joined whole.
  func testReadsForAMemberPaneAreHeldTheSameWay() async throws {
    let size = 8 * ResultLimits.live.driverChunkBytes
    let chunk = ResultLimits.live.driverChunkBytes
    var heldSeen = 0

    let channel = try start(
      "burst-reads", ["\(size)", "\(chunk)", "1.5", "p:member"],
      host: { [weak self] request, reply in
        guard let self, case .command(_, _, let submission) = request else {
          return reply(.failure(AppletCommandError(.refused, "no")))
        }

        dispatcher.submit(
          submission, to: applet, authority: { nil },
          caller: { CommandCaller(identity: AppletCaller(grant: "member"), kind: .driver) },
          reply: reply)
      })

    await waitUntil("the channel holds member reads") {
      heldSeen = max(heldSeen, channel.heldReadCount)

      return heldSeen > 0
    }
    await waitUntil("the driver joins the result") {
      historyTexts.contains { $0.hasPrefix("joined ") }
    }

    XCTAssertTrue(historyTexts.contains("joined \(size) bytes ok busy 0"), "\(historyTexts)")
    XCTAssertTrue(ended.isEmpty, "\(ended)")
  }

  /// Catches a held count that refuses a driver which sends only as many reads as it has bytes to
  /// read, and one that ends the driver at the refusal. Reads past the count answer `busy`, the
  /// driver stays connected, and the same reads work once it has read its replies.
  func testAReadPastTheHeldCountIsRefusedAsBusyAndWorksWhenSentAgain() async throws {
    let size = ResultLimits.live.bytesPerResult
    let chunk = ResultLimits.live.driverChunkBytes
    let total = ExecProtocol.maxHeldReads + 10

    _ = try start("busy-reads", ["\(size)", "\(chunk)", "\(total)"])

    await waitUntil("the driver counts its refusals") {
      historyTexts.contains { $0.hasPrefix("busy ") }
    }

    let refused = try XCTUnwrap(historyTexts.first { $0.hasPrefix("busy ") })

    XCTAssertTrue(refused.hasSuffix("of \(total) failed 0"), refused)
    XCTAssertFalse(refused.hasPrefix("busy 0 "), refused)

    await waitUntil("the refused reads work again") {
      historyTexts.contains { $0.hasPrefix("again ") }
    }

    let again = try XCTUnwrap(historyTexts.first { $0.hasPrefix("again ") })
    let parts = again.split(separator: " ")

    XCTAssertEqual(parts[1], parts[3], again)
    XCTAssertTrue(ended.isEmpty, "\(ended)")
  }

  /// Catches a held read that waits forever because no event arrives to wake it. The driver sends
  /// reads for more bytes than the queue's threshold, and then only drains its stdin. The writer's
  /// own signal, with no pushed event, releases every held read.
  func testAHeldReadIsReleasedWhenTheWriterFreesRoomWithNoEventToWakeIt() async throws {
    let size = 8 * ResultLimits.live.driverChunkBytes
    let chunk = ResultLimits.live.driverChunkBytes

    let channel = try start("burst-reads", ["\(size)", "\(chunk)", "1.5"])

    await waitUntil("the channel holds reads") { channel.heldReadCount > 0 }
    await waitUntil("the driver joins the result") {
      historyTexts.contains { $0.hasPrefix("joined ") }
    }

    XCTAssertTrue(historyTexts.contains("joined \(size) bytes ok busy 0"), "\(historyTexts)")
    XCTAssertEqual(channel.heldReadCount, 0)
  }

  /// Catches a revocation that leaves held reads waiting. The window fails every held read, and the
  /// driver gets each answer as an error and stays connected.
  func testFailingHeldReadsAnswersEachOneAndSendsNoChunk() async throws {
    let size = 8 * ResultLimits.live.driverChunkBytes
    let chunk = ResultLimits.live.driverChunkBytes

    let channel = try start("burst-reads", ["\(size)", "\(chunk)", "1.5"])

    await waitUntil("the channel holds reads") { channel.heldReadCount > 0 }

    channel.failHeldReads(AppletCommandError(.refused, "the user revoked this driver"))

    XCTAssertEqual(channel.heldReadCount, 0)

    await waitUntil("the driver reports") { historyTexts.contains { $0.hasPrefix("joined ") } }

    let report = try XCTUnwrap(historyTexts.first { $0.hasPrefix("joined ") })

    XCTAssertTrue(report.contains(" wrong busy "), report)
    XCTAssertFalse(report.hasSuffix("busy 0"), report)
    XCTAssertTrue(ended.isEmpty, "\(ended)")
  }
}
