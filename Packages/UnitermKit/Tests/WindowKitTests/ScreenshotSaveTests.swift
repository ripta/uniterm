import AppKit
import AppletKit
import AppletTestSupport
import AtomicFile
import DirectoryTestSupport
import PaneModel
import XCTest

@testable import WindowKit

/// Save Screenshot As in a window, with the save panel, the clock, the screenshot folder, and the
/// file write injected. The files live in a scratch folder. No test reads the system's screenshot
/// preferences.
@MainActor
final class ScreenshotSaveTests: XCTestCase {
  private var fixture: WindowFixture!
  private var service: ScreenshotService!
  private let wake = WakeScheduler()
  private var folder: URL!
  private var asked: [ScreenshotSaveRequest] = []
  private var answer: @MainActor (ScreenshotSaveRequest) async -> URL? = { _ in nil }
  private var alerts: [(message: String, detail: String)] = []
  private var controller: MainWindowController { fixture.controller }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(
      "screenshot-save-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    service = ScreenshotService(
      pasteboard: NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)")),
      savePicker: { [unowned self] request, _ in
        asked.append(request)
        return await answer(request)
      })
    service.schedule = wake.schedule
    service.location = { [folder] in folder?.path }
    service.timeZone = TimeZone(identifier: "UTC")!
    service.now = { Date(timeIntervalSince1970: 1_800_000_000) }
    service.alertWriteFailure = { [unowned self] message, detail, _ in
      alerts.append((message, detail))
    }

    let registry = CommandRegistry(screenshots: service)
    registry.register(FakeApplet.commandSet)

    fixture = try WindowFixture(commands: registry)
  }

  override func tearDown() async throws {
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    try? FileManager.default.removeItem(at: folder)
    fixture.cleanUp()

    fixture = nil
    service = nil
  }

  private func addCapturing(
    _ color: NSColor = .red, mode: CapturingApplet.Mode = .immediate, title: String = "Report"
  ) throws -> CapturingApplet {
    let applet = CapturingApplet()
    applet.color = color
    applet.mode = mode
    applet.title = title

    let pane = try controller.paneArea.split(controller.focusedPane, .row, adding: applet)
    controller.paneArea.focus(pane, keyboard: false)

    return applet
  }

  private func texts() -> [String] { fixture.center.history.map(\.text) }

  /// Catches a save that writes nothing or something other than the PNG, and one that asks for the
  /// wrong name or folder. The panel is offered the tab's title and the timestamp, in the
  /// screenshot folder. The file is a PNG at 2x that records 144 dpi, and a message says where it
  /// went.
  func testSaveWritesAPNGAndAsksForTheTitleAndTheScreenshotFolder() async throws {
    _ = try addCapturing(.green, title: "user@host - ~/src")
    let target = folder.appendingPathComponent("chosen.png")
    answer = { _ in target }

    controller.dispatch(.saveScreenshot)

    let waited1 = await waitUntil { FileManager.default.fileExists(atPath: target.path) }

    XCTAssertTrue(waited1)

    let request = try XCTUnwrap(asked.first)

    XCTAssertEqual(request.name, "user@host - ~-src 2027-01-15 at 08.00.00.png")
    XCTAssertEqual(request.directory.path, folder.path)

    let data = try Data(contentsOf: target)
    let info = try XCTUnwrap(PNGInfo(data))
    let scale = controller.window?.backingScaleFactor ?? 2

    XCTAssertEqual(info.width, Int(40 * scale))
    XCTAssertEqual(info.pixelsPerMeter, Int((72 * scale / 0.0254).rounded()))
    XCTAssertEqual(pngPixel(data, 2, 2), [0, 255, 0, 255])
    let waited2 = await waitUntil { self.texts().contains { $0.contains("chosen.png") } }
    XCTAssertTrue(waited2)
  }

  /// Catches the pane and tab commands naming the same thing. A tab capture is named by the
  /// selected tab's title, and a pane capture by the pane's.
  func testTheTabAndPaneCommandsNameTheirOwnTitles() async throws {
    let applet = try addCapturing(title: "Pane Title")
    applet.tabTitles = ["Tab Title"]
    answer = { _ in nil }

    controller.dispatch(.saveScreenshot)
    _ = await waitUntil { self.asked.count == 1 }
    controller.dispatch(.savePaneScreenshot)
    _ = await waitUntil { self.asked.count == 2 }

    XCTAssertTrue(asked[0].name.hasPrefix("Tab Title "), asked[0].name)
    XCTAssertTrue(asked[1].name.hasPrefix("Pane Title "), asked[1].name)
  }

  /// Catches a failed write that stays quiet or damages the earlier file. The target folder refuses
  /// new files, so the real write fails. An alert names the file, the earlier file keeps its bytes,
  /// and no success message is posted.
  func testAFailedWriteAlertsAndKeepsTheEarlierFile() async throws {
    _ = try addCapturing()
    let target = folder.appendingPathComponent("keep.png")
    try Data("earlier".utf8).write(to: target)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    answer = { _ in target }

    controller.dispatch(.saveScreenshot)

    let waited3 = await waitUntil { !self.alerts.isEmpty }

    XCTAssertTrue(waited3)
    XCTAssertTrue(alerts[0].message.contains("keep.png"), alerts[0].message)
    XCTAssertEqual(try Data(contentsOf: target), Data("earlier".utf8))
    XCTAssertFalse(texts().contains { $0.contains("Saved") })
  }

  /// Catches a save that replaces a file and drops its permissions.
  func testReplacingAFileKeepsItsPermissions() async throws {
    _ = try addCapturing()
    let target = folder.appendingPathComponent("mode.png")
    try Data("earlier".utf8).write(to: target)
    try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
    answer = { _ in target }

    controller.dispatch(.saveScreenshot)

    let waited4 = await waitUntil { PNGInfo((try? Data(contentsOf: target)) ?? Data()) != nil }

    XCTAssertTrue(waited4)

    let mode = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions]
    XCTAssertEqual((mode as? NSNumber)?.intValue, 0o640)
  }

  /// Catches a screenshot that replaces a file which appeared at its new name after the panel
  /// closed.
  func testAFileThatAppearsAtTheNewNameIsKeptAndTheAlertSaysSo() async throws {
    _ = try addCapturing()
    let target = folder.appendingPathComponent("appeared.png")
    answer = { _ in target }
    service.writeFile = { data, url, expected in
      try? Data("another program's".utf8).write(to: url)

      return await FileReplacement.write(data, to: url, over: expected)
    }

    controller.dispatch(.saveScreenshot)

    let alerted = await waitUntil {
      !self.alerts.isEmpty || self.texts().contains { $0.contains("appeared.png") }
    }

    XCTAssertTrue(alerted)
    XCTAssertEqual(try Data(contentsOf: target), Data("another program's".utf8))
    XCTAssertEqual(alerts.first?.message, "\u{201C}appeared.png\u{201D} was not saved.")
    XCTAssertEqual(
      alerts.first?.detail, "A file appeared there, so nothing was replaced. Save again.")
    XCTAssertFalse(texts().contains { $0.contains("Saved") })
  }

  /// Catches two saves to one path that report one result for both, or a second that replaces the
  /// first. Two panes save to the same new name, and neither write starts until both saves have
  /// seen it free. One writes, the other says a file appeared, and the file is one image whole.
  func testTwoSavesToOnePathEachReportTheirOwnResult() async throws {
    let first = try addCapturing(.red, title: "One")
    let second = try addCapturing(.blue, title: "Two")
    _ = (first, second)
    let target = folder.appendingPathComponent("same.png")
    let step = HeldStep()

    answer = { _ in target }
    service.writeFile = { data, url, expected in
      await step.wait()

      return await FileReplacement.write(data, to: url, over: expected)
    }

    controller.dispatch(.saveScreenshot)
    controller.paneArea.focus(
      controller.paneIDs.first { controller.paneArea.applet(for: $0) === first }!, keyboard: false)
    controller.dispatch(.saveScreenshot)

    await step.entered(2)
    await step.open()

    let both = await waitUntil {
      !self.alerts.isEmpty && self.texts().contains { $0.contains("same.png") }
    }

    XCTAssertTrue(both, "\(texts()) \(alerts)")
    XCTAssertEqual(alerts.map(\.message), ["\u{201C}same.png\u{201D} was not saved."])
    XCTAssertEqual(texts().filter { $0.contains("same.png") }.count, 1, "\(texts())")

    let pixel = pngPixel(try Data(contentsOf: target), 2, 2)
    XCTAssertTrue(
      pixel == [255, 0, 0, 255] || pixel == [0, 0, 255, 255], "\(String(describing: pixel))")
  }

  /// Catches time in the save panel counting against the capture. The capture is taken when the
  /// command runs and its time bound is gone before the panel shows. While the panel waits, no
  /// timer is armed, so no firing can fail a save the user is still choosing.
  func testTimeInTheSavePanelNeverCountsTowardTheTimeBound() async throws {
    let applet = try addCapturing(.red)
    var release: CheckedContinuation<URL?, Never>?
    answer = { _ in await withCheckedContinuation { release = $0 } }

    controller.dispatch(.saveScreenshot)

    let waited5 = await waitUntil { release != nil }

    XCTAssertTrue(waited5)
    XCTAssertTrue(wake.pending.isEmpty, "a time bound is armed while the panel shows")
    XCTAssertEqual(applet.requests.count, 1, "the capture is not taken when the command runs")

    applet.color = .blue

    let target = folder.appendingPathComponent("late.png")
    release?.resume(returning: target)

    let waited6 = await waitUntil { FileManager.default.fileExists(atPath: target.path) }

    XCTAssertTrue(waited6)
    XCTAssertEqual(
      pngPixel(try Data(contentsOf: target), 2, 2), [255, 0, 0, 255],
      "the save took the image from the panel's close, not from the command")
  }

  /// Catches a user who cancels the panel getting a file or a message. The save is awaited
  /// directly, so its end is the signal that nothing was written.
  func testCancellingThePanelWritesNothing() async throws {
    answer = { _ in nil }

    let planned = service.plannedSave(title: "Report", fallback: "Fake")
    let (request, _) = await service.saveRequest(for: planned, in: .testing())
    let saved = await service.save(Data("png".utf8), request: request, over: nil)

    XCTAssertNil(saved)
    XCTAssertEqual(asked.count, 1)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    XCTAssertTrue(alerts.isEmpty)
  }

  // MARK: The screenshot folder

  /// Catches a panel that starts in a folder nobody checked, and one that says nothing when the
  /// folder could not be reached. A folder that is not there needs no message.
  func testAFolderThatIsNotThereOrCouldNotBeCheckedStartsThePanelOnTheDesktop() async {
    let planned = service.plannedSave(title: "Report", fallback: "Fake")
    let desktop = service.desktop

    let gone = DirectoryResolver(look: { _ in .notFolder })
    let missing = await service.saveRequest(for: planned, in: gone)

    XCTAssertEqual(missing.request.directory, desktop)
    XCTAssertEqual(missing.request.name, planned.name)
    XCTAssertNil(missing.notice)

    let dead = DirectoryResolver(look: { _ in .unchecked("The drive is not answering.") })
    let unchecked = await service.saveRequest(for: planned, in: dead)

    XCTAssertEqual(unchecked.request.directory, desktop)
    XCTAssertEqual(
      unchecked.notice,
      "The folder \u{201C}\(folder.path)\u{201D} could not be checked. The drive is not answering. "
        + "The panel opened in the Desktop folder.")
  }

  /// Catches a save that waits on a dead drive with no bound, or leaves its lookup behind.
  func testAFolderThatDoesNotAnswerStartsThePanelOnTheDesktop() async {
    let looks = HeldLooks()
    let planned = service.plannedSave(title: "Report", fallback: "Fake")
    service.folderWait = { await looks.waitForAsked(1) }

    let found = await service.saveRequest(for: planned, in: looks.resolver())

    XCTAssertEqual(found.request.directory, service.desktop)
    XCTAssertEqual(
      found.notice,
      "The folder \u{201C}\(folder.path)\u{201D} did not answer in 2 seconds. "
        + "The panel opened in the Desktop folder.")

    await looks.waitForWithdrawn(1)
  }

  /// Catches a window closed while its folder is looked up that still gets a panel, or whose
  /// lookup goes on.
  func testAWindowThatClosesDuringTheLookupWithdrawsItAndShowsNoPanel() async throws {
    let looks = HeldLooks()
    controller.directories = looks.resolver()
    service.folderWait = { try? await Task.sleep(for: .seconds(3600)) }
    _ = try addCapturing(.red)

    controller.dispatch(.saveScreenshot)
    await looks.waitForAsked(1)

    let lookup = try XCTUnwrap(controller.screenshotLookups.values.first)

    controller.window?.close()

    await looks.waitForWithdrawn(1)
    await lookup.value

    XCTAssertTrue(asked.isEmpty, "a closed window got a save panel")
  }

  // MARK: Large PNG

  /// Catches a PNG put on the pasteboard in a way that holds the main thread. ADR-08 sets no number,
  /// so this test names one: the write of a 2048 by 2048 noise PNG must return within 100 ms. It
  /// measures only the main-thread write, which the encode never joins.
  func testPuttingALargePNGOnThePasteboardStaysUnderTheNamedBudget() throws {
    let side = 2048
    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    var seed: UInt64 = 0x9E37_79B9_7F4A_7C15

    for index in stride(from: 0, to: bytes.count, by: 8) {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      withUnsafeBytes(of: seed) { raw in
        for offset in 0..<8 { bytes[index + offset] = raw[offset] }
      }
    }

    let image = bytes.withUnsafeMutableBytes { raw -> CGImage in
      CGContext(
        data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8,
        bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }

    let png = try XCTUnwrap(PNGEncoding.encode(CapturedImage(image: image, scale: 2)))
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }

    let large = ScreenshotService(pasteboard: pasteboard)
    var wrote = false

    let elapsed = ContinuousClock().measure {
      large.deliverCopy(
        png, turn: ScreenshotCopyTurn(sequence: 1, changeCount: pasteboard.changeCount),
        skipped: {}
      ) { wrote = true }
    }

    XCTAssertTrue(wrote)
    XCTAssertEqual(pasteboard.data(forType: .png)?.count, png.count)
    XCTAssertLessThan(elapsed, .milliseconds(100), "\(png.count) bytes took \(elapsed)")
  }
}
