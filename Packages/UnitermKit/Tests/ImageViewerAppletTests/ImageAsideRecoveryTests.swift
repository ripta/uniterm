import AppKit
import AppletKit
import AppletTestSupport
import ImageTestSupport
import ImageViewerModel
import ImageWire
import SourceAccess
import SourceTestSupport
import StatusKit
import XCTest

@testable import ImageViewerApplet

/// What the pane does when an aside load ends in a way the helper's events do not say. These tests
/// build the aside state by hand where the real helper answers too fast to catch it in the state.
@MainActor
final class ImageAsideRecoveryTests: XCTestCase {
  private var folder: URL!
  private var panes: PaneFactory!

  override func setUp() async throws {
    folder = try ImageFixtures.makeFolder()
    panes = PaneFactory(folder: folder)
  }

  override func tearDown() async throws {
    panes.closeAll()

    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private func paneShowing(
    _ name: String = "shot.png", width: Int = 400, height: Int = 200,
    settings: HelperSettings? = nil
  ) async throws -> (applet: ImageTab, host: RecordingHost, file: URL) {
    let file = try ImageFixtures.write(
      ImageFixtures.png(width: width, height: height), named: name, in: folder)
    let (applet, host) = panes.make(settings: settings)

    try applet.replaceSource(with: file, startDirectory: folder.path)

    let shown = await Harness.eventually {
      applet.phase == .showing && applet.committedName == name
    }

    XCTAssertTrue(shown)

    return (applet, host, file)
  }

  private func warnings(_ host: RecordingHost, mentioning name: String) -> [String] {
    host.sent.filter { $0.level == .warning && $0.text.contains(name) }.map(\.text)
  }

  private func hand(_ applet: ImageTab, file: URL = URL(fileURLWithPath: "/x/next.png"))
    -> (job: ImageAside, ended: () -> Result<Void, any Error>?)
  {
    let job = ImageAside(
      generation: applet.asideGeneration, file: file, startDirectory: nil, handle: nil)
    var result: Result<Void, any Error>?

    job.wait { result = $0 }
    applet.aside = job

    return (job, { result })
  }

  // MARK: A lost helper

  /// Catches a pane that keeps its bitmap after the helper died on an aside file and then cannot
  /// decode it again. The helper crashes on the new file, the shown image stays, the pane opens it
  /// in the helper again, and a zoom still gets its tiles. A real helper is the only proof that a
  /// new process serves the same image.
  func testAHelperLostDuringAnAsideLoadLeavesTheShownImageAbleToZoom() async throws {
    let picture = ImageFixtures.solidQuadrants(width: 6000, height: 4000)
    let big = try ImageFixtures.write(
      ImageFixtures.encode(picture, as: .png), named: "big.png", in: folder)
    let (applet, _) = panes.make()

    applet.content.backingScaleSource = { 2 }
    try applet.replaceSource(with: big, startDirectory: folder.path)

    let shown = await Harness.eventually { applet.phase == .showing && applet.client.source != nil }

    XCTAssertTrue(shown)

    let bad = try ImageFixtures.write(ImageFixtures.fault("crash"), named: "crash.png", in: folder)

    _ = await (try applet.replaceSource(withSent: bad, startDirectory: folder.path)).result

    XCTAssertEqual(applet.shot?.name, "big.png")

    let reopened = await Harness.eventually {
      applet.client.source != nil && applet.client.source?.source == applet.shot?.info.source
    }

    XCTAssertTrue(reopened, "the pane never opened the shown image in the helper again")

    applet.zoomIn()

    let tiled = await Harness.eventually { !applet.tiles.entries.isEmpty }

    XCTAssertTrue(tiled, "a zoom after the helper was lost got no tiles")
    XCTAssertEqual(applet.shot?.name, "big.png")
  }

  /// Catches a helper end that clears the shown image because the aside's own timer won the race.
  /// The timer ends the load first, then the helper's end names the aside's request as the one it
  /// lost. The outcome must match the other order: the image stays, no problem shows, and the pane
  /// opens it in the helper again. The test fixes the order by calling the timer's path directly.
  func testAHelperEndNamingAnAsideTheTimerAlreadyEndedLeavesTheShownImage() async throws {
    let (applet, _, _) = try await paneShowing()
    let (job, ended) = hand(applet)

    applet.failAside(job, code: .limit, "took longer to open than uniterm allows")

    guard case .failure? = ended() else { return XCTFail("the timer did not end the load") }

    let lost = DecodeRequest(
      id: 9001, source: applet.info?.source ?? 0, maxPixel: 64, frame: 0, kind: .aside)

    applet.client.onEvent?(.ended(.overranTimeBound, lost: lost))

    XCTAssertEqual(applet.phase, .showing, "\(applet.phase)")
    XCTAssertEqual(applet.shot?.name, "shot.png")
    XCTAssertTrue(applet.reopeningShown, "the pane did not open the shown image again")
  }

  // MARK: A load that never ends

  /// Catches an aside load that waits for a decode of a source the helper dropped. The pane asks
  /// again each time the helper answers, and with the source gone it must end the load.
  func testAnAsideLoadFailsWhenTheHelperNoLongerHoldsItsSource() async throws {
    let (applet, _, _) = try await paneShowing()
    let (job, ended) = hand(applet)

    job.info = SourceInfo(source: 9999, width: 1, height: 1, frameDelays: [0])
    applet.resumeAsideDecode()

    guard case .failure(let error)? = ended() else { return XCTFail("the load never ended") }

    XCTAssertTrue(error.localizedDescription.contains("dropped"), "\(error)")
  }

  /// Catches an aside load that waits on the helper with no end. The wait gets twice the decode
  /// bound, and the load then fails as past the limit. The bound is shortened so the test runs in
  /// a fraction of a second, and the timer is real because it is what the contract is about.
  func testAnAsideLoadWaitingOnTheHelperEndsAtItsTimeBound() async throws {
    let (applet, _, _) = try await paneShowing(
      settings: Harness.settings(timeBound: .milliseconds(100)))
    let (job, ended) = hand(applet)

    applet.armTimeout(of: job)

    let done = await Harness.eventually { ended() != nil }

    XCTAssertTrue(done, "the load waited for ever")

    guard case .failure(let error)? = ended() else { return XCTFail("the load committed") }

    XCTAssertTrue(error.localizedDescription.contains("past the limit"), "\(error)")
  }

  /// Catches an aside decode that the pane's own request displaced and that is never asked for
  /// again. The client reports the drop, the request is forgotten, and the next ask gets a new one.
  func testADroppedAsideDecodeIsAskedForAgain() async throws {
    let (applet, _, _) = try await paneShowing()
    let next = try ImageFixtures.write(
      ImageFixtures.png(width: 90, height: 30), named: "next.png", in: folder)

    guard case .success(.file(let file)) = SourceOpener.open(path: next.path) else {
      throw XCTSkip("the fixture did not open")
    }

    let (job, _) = hand(applet, file: next)

    job.source = applet.client.open(file, role: .aside)

    let asked = await Harness.eventually { job.request != nil }

    XCTAssertTrue(asked)

    let first = try XCTUnwrap(job.request)

    applet.asideDropped(first)

    XCTAssertNil(job.request, "the dropped request was kept")

    applet.resumeAsideDecode()

    let again = try XCTUnwrap(job.request, "the pane did not ask again")

    XCTAssertNotEqual(again, first)

    applet.aside = nil
  }

  // MARK: What the pane asks of the helper

  /// Hands the pane a load of `file` and opens it in the helper, as a chosen file is.
  private func asideOpening(_ file: URL, in applet: ImageTab) throws
    -> (job: ImageAside, ended: () -> Result<Void, any Error>?)
  {
    guard case .success(.file(let opened)) = SourceOpener.open(path: file.path) else {
      throw XCTSkip("the fixture did not open")
    }

    let (job, ended) = hand(applet, file: file)

    job.source = applet.client.open(opened, role: .aside)

    return (job, ended)
  }

  /// Catches a second decode of one load, asked for while the first is still being sent. The pane
  /// does not know its number, and it holds the tab's place in the helper's queue, so the next ask
  /// is refused. The send must also start the load's time bound.
  func testAnAsideLoadAsksForOneDecodeAndStartsItsTimeBound() async throws {
    let (applet, _, _) = try await paneShowing()
    let next = try ImageFixtures.write(
      ImageFixtures.png(width: 90, height: 30), named: "next.png", in: folder)
    let (job, _) = try asideOpening(next, in: applet)

    let asked = await Harness.eventually { job.request != nil }

    XCTAssertTrue(asked)

    let first = try XCTUnwrap(job.request)

    XCTAssertEqual(applet.client.connection.nextRequestID(), first + 1, "more than one was asked")
    XCTAssertNotNil(job.timeout, "the send started no time bound")

    applet.aside = nil
  }

  /// Catches a refusal that is told to the pane before it knows the request's number. The pane then
  /// asks again from inside the refusal, without end, until the stack runs out.
  func testAnAsideDecodeThatIsRefusedEndsTheLoad() async throws {
    let (applet, _, _) = try await paneShowing(
      width: 40, height: 20, settings: Harness.settings(maxImageBytes: 64 << 10))
    let next = try ImageFixtures.write(
      ImageFixtures.png(width: 400, height: 200), named: "next.png", in: folder)
    let (_, ended) = try asideOpening(next, in: applet)

    let done = await Harness.eventually { ended() != nil }

    XCTAssertTrue(done, "the load waited for ever")

    guard case .failure(let error)? = ended() else { return XCTFail("the load committed") }

    XCTAssertTrue(error.localizedDescription.contains("past the size"), "\(error)")

    applet.aside = nil
  }

  // MARK: A load that was superseded

  /// Catches a failed `show` that warns after a newer load took its place. The failure is decided,
  /// and a newer show supersedes the load before the task that reports it runs. The user sees no
  /// warning for a file nobody waits on.
  func testAShowThatFailedAndWasSupersededBeforeItsReportSaysNothing() async throws {
    let slow = try ImageFixtures.write(ImageFixtures.fault("spin"), named: "slow.png", in: folder)
    let (applet, host, _) = try await paneShowing(
      settings: Harness.settings(timeBound: .seconds(30)))
    let scope = try ReadScope(directories: [folder.path])

    guard case .success(let opened) = scopedOpen(slow.path, in: scope) else {
      return XCTFail("the scope did not open the file")
    }

    let handle = try XCTUnwrap(applet.remote.begin(.show, held: true))

    applet.beginShow(opened: opened, scope: scope, realPath: slow.path, handle: handle)

    let waiting = await Harness.eventually {
      applet.aside?.isWaitingOnHelper == true && applet.aside?.source != nil
    }

    XCTAssertTrue(waiting)

    let job = try XCTUnwrap(applet.aside)

    applet.asideOpenFailed(try XCTUnwrap(job.source), .unreadable, "synthetic failure")
    applet.supersedeAside()

    for _ in 0..<100 { await Task.yield() }

    XCTAssertTrue(warnings(host, mentioning: "slow.png").isEmpty, "\(host.sent)")
  }
}
