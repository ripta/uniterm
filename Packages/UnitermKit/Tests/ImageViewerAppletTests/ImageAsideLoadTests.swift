import AppKit
import AppletKit
import AppletTestSupport
import ImageTestSupport
import ImageViewerModel
import StatusKit
import XCTest

@testable import ImageViewerApplet

/// A file the user chooses or a program sends loads beside the image on screen. The pane swaps at
/// the file's first decoded frame, or at a folder's first image. A file that fails keeps the old
/// image, the saved description, and everything waiting on them, and says why on the status bar.
@MainActor
final class ImageAsideLoadTests: XCTestCase {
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

  /// A file whose signature passes the open check and whose bytes cannot decode.
  private var damagedPNG: Data {
    Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("not really a png".utf8)
  }

  private func paneShowing(
    _ name: String = "shot.png", width: Int = 400, height: Int = 200,
    settings: HelperSettings? = nil
  ) async throws -> (applet: ImageViewerApplet, host: RecordingHost, file: URL) {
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

  private func assertStillShows(
    _ applet: ImageViewerApplet, _ file: URL, size: String = "400 \u{00D7} 200",
    line: UInt = #line
  ) throws {
    XCTAssertEqual(applet.phase, .showing, line: line)
    XCTAssertEqual(applet.title, file.lastPathComponent, line: line)
    XCTAssertEqual(applet.segments.first?.text, size, line: line)
    XCTAssertEqual(applet.shot?.name, file.lastPathComponent, line: line)
    XCTAssertEqual(try ImageViewerDescription.decode(applet.describe()).path, file.path, line: line)
    XCTAssertFalse(applet.segments.contains { ($0.text ?? "").hasPrefix("Opening") }, line: line)
  }

  // MARK: A chosen file

  /// Catches a chosen file that passes the open check and fails its decode taking the old image
  /// and its saved path. The pane keeps the image, the description, and the title, and the status
  /// bar names the file that did not open.
  func testAChosenFileThatFailsItsDecodeKeepsTheOldImageAndWarns() async throws {
    let (applet, host, good) = try await paneShowing()
    let bad = try ImageFixtures.write(damagedPNG, named: "bad.png", in: folder)

    await applet.replaceSource(withDropped: bad).value

    try assertStillShows(applet, good)
    XCTAssertEqual(warnings(host, mentioning: "bad.png").count, 1, "\(host.sent)")
  }

  /// Catches a chosen swap that answers as if the file opened. The swap the pane's Open awaits
  /// throws why the file did not load, and the pane still shows the old image.
  func testTheChosenSwapThrowsWhyTheFileDidNotLoad() async throws {
    let (applet, _, good) = try await paneShowing()
    let bad = try ImageFixtures.write(damagedPNG, named: "bad.png", in: folder)

    do {
      try await applet.replaceSource(withChosen: bad)
      XCTFail("a file that does not decode was reported as shown")
    } catch is CancellationError {
      XCTFail("a failure was reported as a cancel")
    } catch {}

    try assertStillShows(applet, good)
  }

  /// Catches a file that opens and decodes losing to the old image, or a swap that never lands.
  /// The new image shows, the description names it, and the status bar carries no opening segment.
  func testAChosenFileThatDecodesReplacesTheOldImage() async throws {
    let (applet, host, _) = try await paneShowing()
    let next = try ImageFixtures.write(
      ImageFixtures.png(width: 120, height: 60), named: "next.png", in: folder)

    try await applet.replaceSource(withChosen: next)

    try assertStillShows(applet, next, size: "120 \u{00D7} 60")
    XCTAssertTrue(warnings(host, mentioning: "next.png").isEmpty)
  }

  /// Catches a decoder that crashes on the new file taking the old image with it. The helper dies
  /// during the aside decode. The image on screen stays, and the warning says the decoder stopped.
  func testAHelperThatCrashesOnTheNewFileKeepsTheShownImage() async throws {
    let (applet, host, good) = try await paneShowing()
    let bad = try ImageFixtures.write(ImageFixtures.fault("crash"), named: "crash.png", in: folder)

    await applet.replaceSource(withDropped: bad).value

    try assertStillShows(applet, good)

    let said = warnings(host, mentioning: "crash.png")

    XCTAssertEqual(said.count, 1, "\(host.sent)")
    XCTAssertTrue(said.first?.contains("decoder stopped") ?? false, "\(said)")
  }

  /// Catches a decode that overruns its time bound ending the pane's image. The aside decode is
  /// cut off, the old image stays, and the warning says the new file is past the limit.
  ///
  /// Cost: only a real helper that overruns a real bound shows the pane surviving its kill.
  func testADecodeThatOverrunsItsBoundKeepsTheShownImage() async throws {
    let (applet, host, good) = try await paneShowing(
      settings: Harness.settings(timeBound: .milliseconds(400)))
    let slow = try ImageFixtures.write(ImageFixtures.fault("spin"), named: "slow.png", in: folder)

    await applet.replaceSource(withDropped: slow).value

    try assertStillShows(applet, good)

    let said = warnings(host, mentioning: "slow.png")

    XCTAssertEqual(said.count, 1, "\(host.sent)")
    XCTAssertTrue(said.first?.contains("past the limit") ?? false, "\(said)")
  }

  /// Catches a pane that goes quiet while the new file decodes. The old image and its description
  /// stay, the status bar names the file being opened, and the segment clears when the load ends.
  ///
  /// Cost: the decode must really be in flight to read the segment, which only a real helper gives.
  func testTheOldImageStaysAndTheStatusBarNamesTheFileUntilTheLoadEnds() async throws {
    let (applet, _, good) = try await paneShowing(
      settings: Harness.settings(timeBound: .milliseconds(1500)))
    let slow = try ImageFixtures.write(ImageFixtures.fault("spin"), named: "slow.png", in: folder)
    let swap = applet.replaceSource(withDropped: slow)

    let named = await Harness.eventually {
      applet.segments.contains { $0.text == "Opening slow.png" }
    }

    XCTAssertTrue(named, "\(applet.segments)")
    XCTAssertEqual(applet.phase, .showing)
    XCTAssertEqual(applet.title, good.lastPathComponent)
    XCTAssertEqual(try ImageViewerDescription.decode(applet.describe()).path, good.path)

    await swap.value

    XCTAssertFalse(applet.segments.contains { ($0.text ?? "").hasPrefix("Opening") })
  }

  /// Catches an earlier choice that still speaks, or still wins, after a later one. The first file
  /// is still decoding when the second is chosen. The first says nothing, and the second shows.
  ///
  /// Cost: the first decode must really be running when the second arrives, so it waits 800 ms.
  func testALaterChoiceSupersedesAnEarlierOneWithoutAWarning() async throws {
    let (applet, host, _) = try await paneShowing()
    let slow = try ImageFixtures.write(
      ImageFixtures.fault("slow:800"), named: "slow.png", in: folder)
    let next = try ImageFixtures.write(
      ImageFixtures.png(width: 90, height: 30), named: "next.png", in: folder)
    let first = applet.replaceSource(withDropped: slow)

    let started = await Harness.eventually {
      applet.segments.contains { $0.text == "Opening slow.png" }
    }

    XCTAssertTrue(started)

    try await applet.replaceSource(withChosen: next)
    await first.value

    try assertStillShows(applet, next, size: "90 \u{00D7} 30")
    XCTAssertTrue(warnings(host, mentioning: "slow.png").isEmpty, "\(host.sent)")
  }

  /// Catches a pane that closes while a file decodes and then posts about it, or keeps the aside
  /// load running. Closing releases the load, and nothing is said afterwards.
  ///
  /// Cost: close must meet a decode the helper really runs. The close kills it, so no bound is waited.
  func testClosingDuringAnAsideLoadSaysNothing() async throws {
    let (applet, host, _) = try await paneShowing(
      settings: Harness.settings(timeBound: .seconds(30)))
    let slow = try ImageFixtures.write(ImageFixtures.fault("spin"), named: "slow.png", in: folder)
    let swap = applet.replaceSource(withDropped: slow)

    let started = await Harness.eventually {
      applet.segments.contains { $0.text == "Opening slow.png" }
    }

    XCTAssertTrue(started)

    let before = host.sent.count

    applet.close()
    await swap.value

    XCTAssertEqual(host.sent.count, before, "\(host.sent)")
    XCTAssertNil(applet.aside)
  }

  // MARK: A folder

  /// Catches a folder with no images replacing the old image with an empty pane. The folder fails
  /// as its own load, and the old image stays.
  func testAFolderWithNoImagesFailsAndKeepsTheOldImage() async throws {
    let (applet, host, good) = try await paneShowing()
    let empty = folder.appendingPathComponent("empty", isDirectory: true)

    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)

    await applet.replaceSource(withDropped: empty).value

    try assertStillShows(applet, good)
    XCTAssertEqual(warnings(host, mentioning: "empty").count, 1, "\(host.sent)")
  }

  /// Catches a folder that waits for its whole scan before it takes the pane. A folder commits once
  /// its scan finds a first image, and its images list on while the pane shows the first.
  ///
  /// Cost: only a real scan held between batches shows the commit before the scan ends.
  func testAFolderCommitsAtItsFirstImageWhileTheScanContinues() async throws {
    let gate = OpenGate()
    let (applet, _) = panes.make(
      scanPace: ScanPace(
        batchSize: 1,
        beforeBatch: { batch in
          if batch == 1 {
            let done = DispatchSemaphore(value: 0)

            Task {
              await gate.wait()
              done.signal()
            }

            done.wait()
          }
        }))
    let pictures = folder.appendingPathComponent("pictures", isDirectory: true)

    try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)

    for name in ["a.png", "b.png", "c.png"] {
      try ImageFixtures.write(ImageFixtures.png(width: 64, height: 32), named: name, in: pictures)
    }

    let swap = applet.replaceSource(withDropped: pictures)

    let shown = await Harness.eventually { applet.phase == .showing }

    XCTAssertTrue(shown)
    XCTAssertFalse(applet.listing.isComplete, "the pane waited for the whole scan")
    XCTAssertEqual(try ImageViewerDescription.decode(applet.describe()).path, pictures.path)

    await gate.release()
    await swap.value
  }

  // MARK: A sent file

  /// Catches a send that replaces at once, one that gives the host no load to wait on, and a failed
  /// send that takes the old image. A good send returns a load that commits. The next send fails
  /// to decode, throws from its load, posts one warning, and the first file is still on disk.
  func testASentImageThatFailsKeepsTheOldImageAndTheFirstFileStays() async throws {
    let (applet, host) = panes.make()
    let sent = try ImageFixtures.write(
      ImageFixtures.png(width: 200, height: 100), named: "sent-good.png", in: folder)
    let bad = try ImageFixtures.write(damagedPNG, named: "sent-bad.png", in: folder)

    let committed = try XCTUnwrap(
      try applet.replaceSource(withSent: sent, startDirectory: folder.path))
    try await committed.value

    try assertStillShows(applet, sent, size: "200 \u{00D7} 100")

    let failed = try XCTUnwrap(try applet.replaceSource(withSent: bad, startDirectory: folder.path))

    do {
      try await failed.value
      XCTFail("a file that does not decode committed")
    } catch is CancellationError {
      XCTFail("a failure was reported as a cancel")
    } catch {}

    try assertStillShows(applet, sent, size: "200 \u{00D7} 100")
    XCTAssertEqual(warnings(host, mentioning: "sent-bad.png").count, 1, "\(host.sent)")
    XCTAssertTrue(FileManager.default.fileExists(atPath: sent.path))
  }

  /// Catches a send a later send supersedes still speaking. The earlier load is cancelled, says
  /// nothing, and the later image shows.
  func testASupersededSendSaysNothing() async throws {
    let (applet, host) = panes.make(settings: Harness.settings(timeBound: .seconds(30)))
    let slow = try ImageFixtures.write(ImageFixtures.fault("spin"), named: "slow.png", in: folder)
    let next = try ImageFixtures.write(
      ImageFixtures.png(width: 80, height: 40), named: "next.png", in: folder)

    let first = try XCTUnwrap(try applet.replaceSource(withSent: slow, startDirectory: folder.path))
    let second = try XCTUnwrap(
      try applet.replaceSource(withSent: next, startDirectory: folder.path))

    do {
      try await first.value
      XCTFail("a superseded send committed")
    } catch is CancellationError {
    } catch {
      XCTFail("a superseded send threw \(error)")
    }

    try await second.value

    try assertStillShows(applet, next, size: "80 \u{00D7} 40")
    XCTAssertTrue(warnings(host, mentioning: "slow.png").isEmpty, "\(host.sent)")
  }

  /// Catches a closed pane that still starts an aside load, which sets aside state, refreshes the
  /// pane, and starts a decode. The load throws a cancellation and starts nothing.
  func testAClosedPaneStartsNoAsideLoad() async throws {
    let (applet, host, _) = try await paneShowing()
    let next = try ImageFixtures.write(
      ImageFixtures.png(width: 80, height: 40), named: "next.png", in: folder)

    applet.close()

    let load = applet.beginAsideLoad(of: next, startDirectory: folder.path)

    XCTAssertNil(applet.aside)
    XCTAssertFalse(applet.segments.contains { ($0.text ?? "").hasPrefix("Opening") })

    do {
      try await load.value
      XCTFail("a closed pane's load committed")
    } catch is CancellationError {
    } catch {
      XCTFail("a closed pane's load failed instead of cancelling: \(error)")
    }

    XCTAssertNil(applet.aside)
    XCTAssertTrue(host.sent.filter { $0.level == .warning }.isEmpty, "\(host.sent)")
  }
}
