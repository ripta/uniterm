import AppKit
import AppletKit
import AppletTestSupport
import PaneModel
import QuestionsApplet
import XCTest

@testable import WindowKit

/// The screenshot commands in a window: which applets offer them, how a capture runs and ends, and
/// what reaches the clipboard. The clipboard is a private pasteboard with a unique name, so no
/// test touches the general one. The save panel, the clock, and the file write are injected.
@MainActor
final class ScreenshotCommandTests: XCTestCase {
  private var fixture: WindowFixture!
  private var service: ScreenshotService!
  private var pasteboard: NSPasteboard!
  private let wake = WakeScheduler()
  private var controller: MainWindowController { fixture.controller }

  override func setUp() async throws {
    pasteboard = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))
    service = ScreenshotService(pasteboard: pasteboard, savePicker: { _, _ in nil })
    service.schedule = wake.schedule

    let registry = CommandRegistry(screenshots: service)
    registry.register(FakeApplet.commandSet)

    fixture = try WindowFixture(commands: registry)
  }

  override func tearDown() async throws {
    pasteboard.releaseGlobally()
    fixture.cleanUp()

    fixture = nil
    service = nil
  }

  /// Opens a capturing pane beside the first and focuses it.
  @discardableResult
  private func addCapturing(
    _ color: NSColor = .red, mode: CapturingApplet.Mode = .immediate
  ) throws -> (CapturingApplet, NodeID) {
    let applet = CapturingApplet()
    applet.color = color
    applet.mode = mode
    applet.title = "Capture \(controller.paneIDs.count)"

    let pane = try controller.paneArea.split(controller.focusedPane, .row, adding: applet)
    controller.paneArea.focus(pane, keyboard: false)

    return (applet, pane)
  }

  private var screenshotIDs: [CommandID] {
    [.copyScreenshot, .saveScreenshot, .copyPaneScreenshot, .savePaneScreenshot]
  }

  private func texts() -> [String] { fixture.center.history.map(\.text) }

  private func pngOnPasteboard() -> Data? { pasteboard.data(forType: .png) }

  private func waitForPNG() async -> Data? {
    _ = await waitUntil { pngOnPasteboard() != nil }

    return pngOnPasteboard()
  }

  private func copyText(_ text: String) {
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }

  private func failNextWrite() {
    let write = service.writePNG

    service.writePNG = { [unowned self] _, _ in
      service.writePNG = write
      return false
    }
  }

  private func skipped(_ name: String) -> String {
    "Nothing was copied. The clipboard changed while the screenshot of \u{201C}\(name)\u{201D} "
      + "was being taken."
  }

  // MARK: Availability

  /// Catches a screenshot command that is live for an applet that cannot capture. The first pane's
  /// applet adopts nothing, so each of the four commands is unavailable in the registry, disabled
  /// in the File menu, and shown disabled in the palette. A capturing pane turns all four on, and
  /// they stay on whatever its tab count.
  func testAnAppletWithoutTheCapabilityOffersNoScreenshotCommand() throws {
    let menu = MenuHarness(controller)

    for id in screenshotIDs {
      XCTAssertFalse(controller.commands.isAvailable(id, in: controller.commandContext()), "\(id)")
      XCTAssertFalse(menu.validate(id), "\(id) is enabled in the menu")
    }

    controller.showCommandPalette()
    let palette = controller.contentController.commandPalette
    palette.field.stringValue = "screenshot"
    palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))

    for id in screenshotIDs {
      XCTAssertEqual(
        palette.entries.first { $0.id == .command(id) }?.isEnabled, false,
        "\(id) is enabled in the palette")
    }

    controller.hideCommandPalette(restoringFocus: true)

    let (applet, _) = try addCapturing()

    for tabs in [1, 3] {
      applet.tabCount = tabs

      for id in screenshotIDs {
        XCTAssertTrue(controller.commands.isAvailable(id, in: controller.commandContext()))
        XCTAssertTrue(menu.validate(id), "\(id) is disabled in the menu")
      }
    }
  }

  /// Catches a title that drifts from what App Shortcuts binds, a command in the wrong menu, or a
  /// default key. The menu item's title is the binding. The user binds a key, and no default is
  /// set.
  func testTheFourCommandsHaveFixedTitlesInTheFileMenuAndNoDefaultKey() throws {
    let menu = MenuHarness(controller)
    let expected: [(CommandID, String)] = [
      (.copyScreenshot, "Copy Screenshot"),
      (.saveScreenshot, "Save Screenshot As\u{2026}"),
      (.copyPaneScreenshot, "Copy Pane Screenshot"),
      (.savePaneScreenshot, "Save Pane Screenshot As\u{2026}"),
    ]

    for (id, title) in expected {
      let item = try XCTUnwrap(menu.item(id))

      XCTAssertEqual(item.title, title)
      XCTAssertEqual(item.menu?.title, "File")
      XCTAssertEqual(item.keyEquivalent, "", "\(title) has a default key")
    }
  }

  // MARK: Copy

  /// Catches a Copy that puts nothing on the clipboard, puts something other than a PNG, or reaches
  /// the general pasteboard. The image is the applet's red at the window's scale, and it records
  /// 144 dpi at 2x. A status message says it copied.
  func testCopyScreenshotPutsAPNGOnThePasteboard() async throws {
    try addCapturing(.red)

    controller.dispatch(.copyScreenshot)

    let png1 = await waitForPNG()

    let data = try XCTUnwrap(png1)
    let info = try XCTUnwrap(PNGInfo(data))
    let scale = controller.window?.backingScaleFactor ?? 2

    XCTAssertEqual(info.width, Int(40 * scale))
    XCTAssertEqual(info.height, Int(30 * scale))
    XCTAssertEqual(info.pixelsPerMeter, Int((72 * scale / 0.0254).rounded()))
    XCTAssertEqual(pngPixel(data, 3, 3), [255, 0, 0, 255])
    XCTAssertTrue(texts().contains { $0.contains("Copied a screenshot") }, "\(texts())")
  }

  /// Catches the target going wrong. Copy Screenshot asks for the tab and Copy Pane Screenshot for
  /// the pane, and neither names another tab.
  func testTheTabAndPaneCommandsAskForTheirTargets() async throws {
    let (applet, _) = try addCapturing()

    controller.dispatch(.copyScreenshot)
    _ = await waitForPNG()
    controller.dispatch(.copyPaneScreenshot)
    _ = await waitUntil { applet.requests.count == 2 }

    XCTAssertEqual(applet.requests.map(\.target), [.tab, .pane])
    XCTAssertTrue(applet.requests.allSatisfy { $0.caller == .user && $0.tab == nil })
  }

  /// Catches a capture that shows its pending state nowhere, a second capture of the pane that is
  /// not refused, and a pending state that takes the keyboard. While the capture is held, the pane
  /// shows its pill, a second Copy says so and starts nothing, and the first responder is unchanged.
  func testAPendingCaptureShowsItsStateRefusesASecondAndNeverMovesFocus() throws {
    let (applet, pane) = try addCapturing(mode: .held)
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
    controller.window?.contentView?.addSubview(field)
    controller.window?.makeFirstResponder(field)

    let responder = controller.window?.firstResponder
    let frame = try XCTUnwrap(fixture.paneArea.paneView(for: pane))

    controller.dispatch(.copyScreenshot)

    XCTAssertTrue(frame.capturePending)
    XCTAssertFalse(frame.capturePill.isHidden)
    XCTAssertTrue(frame.captureCancelButton.refusesFirstResponder)
    XCTAssertEqual(applet.heldCount, 1)

    controller.dispatch(.copyPaneScreenshot)

    XCTAssertEqual(applet.heldCount, 1, "a second capture of the pane started")
    XCTAssertTrue(texts().contains { $0.contains("already being taken") }, "\(texts())")
    XCTAssertTrue(controller.window?.firstResponder === responder, "the focus moved")

    applet.finish()
  }

  /// Catches a pending state that never clears. It ends with the capture, so the pane takes the
  /// next one.
  func testThePendingStateEndsWithTheCapture() async throws {
    let (applet, pane) = try addCapturing(mode: .held)
    let frame = try XCTUnwrap(fixture.paneArea.paneView(for: pane))

    controller.dispatch(.copyScreenshot)
    applet.finish()

    let waited1 = await waitUntil { !frame.capturePending }

    XCTAssertTrue(waited1)
    let png2 = await waitForPNG()
    XCTAssertNotNil(png2)

    controller.dispatch(.copyScreenshot)

    XCTAssertEqual(applet.heldCount, 1, "the next capture did not start")
    applet.finish()
  }

  /// Catches the pending pill drawn into the image. The host's pill is a sibling above the applet's
  /// view, so a capture taken while it shows holds the applet's own pixels. A real applet draws
  /// the pane, and the pill's corner holds the same pixels with and without the pill.
  func testThePendingStateNeverAppearsInTheImage() async throws {
    let applet = QuestionsApplet(cap: 3)
    let pane = try controller.paneArea.split(controller.focusedPane, .row, adding: applet)
    controller.paneArea.focus(pane, keyboard: false)
    controller.window?.contentView?.layoutSubtreeIfNeeded()

    let frame = try XCTUnwrap(fixture.paneArea.paneView(for: pane))
    let scale = controller.window?.backingScaleFactor ?? 2
    let request = CaptureRequest(target: .pane, scale: scale)

    let before = try XCTUnwrap(captureNow(applet, request)).get()

    frame.capturePending = true
    frame.layoutSubtreeIfNeeded()

    XCTAssertFalse(frame.capturePill.isHidden)
    XCTAssertFalse(frame.capturePill.isDescendant(of: applet.view), "the pill is in the applet")
    XCTAssertTrue(frame.capturePill.superview === frame)

    let during = try XCTUnwrap(captureNow(applet, request)).get()

    XCTAssertEqual(
      CapturePixels(before.image).differences(from: CapturePixels(during.image)), 0)
    frame.capturePending = false
  }

  // MARK: Time bound and cancel

  /// Catches a capture that never ends. At the time bound the pane stops waiting, a non-modal
  /// notice names the pane and the reason, and a late result is dropped. It never reaches the
  /// clipboard, and a later capture of the pane gets its own image.
  func testACapturePastItsTimeBoundFailsWithANoticeAndALateResultIsDropped() async throws {
    let (applet, pane) = try addCapturing(.red, mode: .held)
    let frame = try XCTUnwrap(fixture.paneArea.paneView(for: pane))

    controller.dispatch(.copyScreenshot)
    XCTAssertEqual(wake.pending.count, 1)

    wake.fire()

    XCTAssertFalse(frame.capturePending)
    XCTAssertTrue(
      texts().contains { $0.contains("Capture 1") && $0.contains("did not finish in time") },
      "\(texts())")
    XCTAssertEqual(fixture.center.display?.message.level, .warning)

    applet.finish()

    XCTAssertNil(pngOnPasteboard(), "a late result reached the clipboard")

    applet.color = .blue
    applet.mode = .immediate
    controller.dispatch(.copyScreenshot)

    let png3 = await waitForPNG()

    let data = try XCTUnwrap(png3)

    XCTAssertEqual(pngPixel(data, 3, 3), [0, 0, 255, 255], "the later capture got another's image")
  }

  /// Catches a cancel that leaves the pane pending, or one whose result arrives anyway. Cancel
  /// ends the capture, posts no notice, and drops the late result.
  func testCancelEndsThePendingCaptureAndDropsItsResult() async throws {
    let (applet, pane) = try addCapturing(mode: .held)
    let frame = try XCTUnwrap(fixture.paneArea.paneView(for: pane))

    controller.dispatch(.copyScreenshot)
    let before = texts().count

    frame.captureCancelButton.performClick(nil)

    XCTAssertFalse(frame.capturePending)
    XCTAssertEqual(texts().count, before, "a cancel posted a notice")

    applet.finish()

    XCTAssertNil(pngOnPasteboard())
    XCTAssertTrue(wake.pending.isEmpty, "the time bound is still armed")
  }

  // MARK: Overlap

  /// Catches an earlier Copy that lands over a later one. Copy in pane A is held, Copy in pane B
  /// runs and finishes, and A's result arrives last. The clipboard keeps B's image, the Copy the
  /// user ran last.
  func testWhenTwoCopiesOverlapTheClipboardHoldsTheLastCopyRun() async throws {
    let (first, firstPane) = try addCapturing(.red, mode: .held)
    controller.dispatch(.copyScreenshot)

    XCTAssertEqual(first.heldCount, 1)

    let (second, _) = try addCapturing(.blue, mode: .held)
    controller.dispatch(.copyScreenshot)
    second.finish()

    let png4 = await waitForPNG()

    let data = try XCTUnwrap(png4)
    XCTAssertEqual(pngPixel(data, 3, 3), [0, 0, 255, 255])

    let writes = pasteboard.changeCount

    first.finish()

    let ended = await waitUntil {
      !(self.fixture.paneArea.paneView(for: firstPane)?.capturePending ?? true)
    }

    XCTAssertTrue(ended)
    XCTAssertEqual(pasteboard.changeCount, writes, "the earlier Copy wrote over the later one")
    XCTAssertEqual(pngPixel(try XCTUnwrap(pngOnPasteboard()), 3, 3), [0, 0, 255, 255])
  }

  /// Catches a later Copy that fails and erases an earlier success. Copy A finishes while Copy B is
  /// still running, so A is held. B is cancelled and writes nothing, so A writes. The user sees A's
  /// message and B's cancel posts none.
  func testAFinishedCopyWritesWhenTheLaterCopyIsCancelled() async throws {
    let (first, firstPane) = try addCapturing(.red, mode: .held)
    controller.dispatch(.copyScreenshot)

    let (_, secondPane) = try addCapturing(.blue, mode: .held)
    controller.dispatch(.copyScreenshot)

    first.finish()

    let ended = await waitUntil {
      !(self.fixture.paneArea.paneView(for: firstPane)?.capturePending ?? true)
    }

    XCTAssertTrue(ended)
    XCTAssertNil(pngOnPasteboard(), "the earlier Copy landed over a running later one")

    fixture.paneArea.paneView(for: secondPane)?.captureCancelButton.performClick(nil)

    XCTAssertEqual(pngPixel(try XCTUnwrap(pngOnPasteboard()), 3, 3), [255, 0, 0, 255])
    XCTAssertEqual(texts().filter { $0.contains("Copied a screenshot") }.count, 1, "\(texts())")
    XCTAssertFalse(texts().contains { $0.contains("No screenshot") })
  }

  /// Catches the same loss when the later Copy times out, and a held Copy that writes twice or
  /// writes after the later one. B times out, so its notice posts and A writes once.
  func testAFinishedCopyWritesWhenTheLaterCopyTimesOut() async throws {
    let (first, firstPane) = try addCapturing(.red, mode: .held)
    controller.dispatch(.copyScreenshot)

    try addCapturing(.blue, mode: .held)
    controller.dispatch(.copyScreenshot)

    first.finish()

    let ended = await waitUntil {
      !(self.fixture.paneArea.paneView(for: firstPane)?.capturePending ?? true)
    }

    XCTAssertTrue(ended)
    XCTAssertNil(pngOnPasteboard())

    wake.fire()

    XCTAssertEqual(pngPixel(try XCTUnwrap(pngOnPasteboard()), 3, 3), [255, 0, 0, 255])
    XCTAssertTrue(texts().contains { $0.contains("did not finish in time") }, "\(texts())")
    XCTAssertEqual(texts().filter { $0.contains("Copied a screenshot") }.count, 1)
  }

  /// Catches a held Copy that lands after the later Copy wrote. A finishes first and is held, then
  /// B finishes and writes. A is dropped, so the pasteboard changed once, to B's image.
  func testAHeldCopyIsDroppedWhenTheLaterCopyWrites() async throws {
    let (first, firstPane) = try addCapturing(.red, mode: .held)
    controller.dispatch(.copyScreenshot)

    let (second, secondPane) = try addCapturing(.blue, mode: .held)
    controller.dispatch(.copyScreenshot)

    let before = pasteboard.changeCount

    first.finish()
    second.finish()

    let ended = await waitUntil {
      !(self.fixture.paneArea.paneView(for: firstPane)?.capturePending ?? true)
        && !(self.fixture.paneArea.paneView(for: secondPane)?.capturePending ?? true)
    }

    XCTAssertTrue(ended)
    XCTAssertEqual(pasteboard.changeCount, before + 1, "the held Copy wrote too")
    XCTAssertEqual(pngPixel(try XCTUnwrap(pngOnPasteboard()), 3, 3), [0, 0, 255, 255])
    XCTAssertEqual(texts().filter { $0.contains("Copied a screenshot") }.count, 1, "\(texts())")
  }

  // MARK: Clipboard changes

  /// Catches a slow Copy that overwrites what was copied after it was asked for. The capture is
  /// held while text is copied, so the text stays and a warning says nothing was copied.
  func testACopyThatFinishesAfterTheClipboardChangedLeavesItAndSaysSo() async throws {
    let (applet, pane) = try addCapturing(mode: .held)
    controller.dispatch(.copyScreenshot)
    copyText("copied later")

    applet.finish()

    let ended = await waitUntil {
      !(self.fixture.paneArea.paneView(for: pane)?.capturePending ?? true)
    }

    XCTAssertTrue(ended)
    XCTAssertEqual(pasteboard.string(forType: .string), "copied later")
    XCTAssertNil(pngOnPasteboard(), "the screenshot overwrote a later copy")
    XCTAssertEqual(fixture.center.display?.message.level, .warning)
    XCTAssertEqual(texts().filter { $0 == skipped("Capture 1") }.count, 1, "\(texts())")
    XCTAssertFalse(texts().contains { $0.contains("Copied a screenshot") }, "\(texts())")
  }

  /// Catches the same loss through a held Copy. A finishes while B is running, text is copied, and
  /// B is cancelled. Releasing A must leave the text.
  func testAHeldCopyReleasedAfterTheClipboardChangedLeavesItAndSaysSo() async throws {
    let (first, firstPane) = try addCapturing(.red, mode: .held)
    controller.dispatch(.copyScreenshot)

    let (_, secondPane) = try addCapturing(.blue, mode: .held)
    controller.dispatch(.copyScreenshot)

    first.finish()

    let ended = await waitUntil {
      !(self.fixture.paneArea.paneView(for: firstPane)?.capturePending ?? true)
    }

    XCTAssertTrue(ended)
    copyText("copied later")

    fixture.paneArea.paneView(for: secondPane)?.captureCancelButton.performClick(nil)

    XCTAssertEqual(pasteboard.string(forType: .string), "copied later")
    XCTAssertNil(pngOnPasteboard(), "the held screenshot overwrote a later copy")
    XCTAssertEqual(texts().filter { $0 == skipped("Capture 1") }.count, 1, "\(texts())")
    XCTAssertFalse(texts().contains { $0.contains("Copied a screenshot") }, "\(texts())")
  }

  /// Catches a failed write that makes the other copies read as stale. It clears the clipboard,
  /// which moves the change count, and the held Copy must still write.
  func testAHeldCopyWritesWhenTheLaterCopysWriteFails() async throws {
    let (first, firstPane) = try addCapturing(.red, mode: .held)
    controller.dispatch(.copyScreenshot)

    let (second, _) = try addCapturing(.blue, mode: .held)
    controller.dispatch(.copyScreenshot)

    first.finish()

    let ended = await waitUntil {
      !(self.fixture.paneArea.paneView(for: firstPane)?.capturePending ?? true)
    }

    XCTAssertTrue(ended)
    failNextWrite()
    second.finish()

    let png = await waitForPNG()

    XCTAssertEqual(pngPixel(try XCTUnwrap(png), 3, 3), [255, 0, 0, 255])
    XCTAssertFalse(texts().contains(skipped("Capture 1")), "\(texts())")
  }

  /// Catches the same for a Copy still being captured when the later one's write fails.
  func testAPendingCopyWritesWhenTheLaterCopysWriteFails() async throws {
    let (first, _) = try addCapturing(.red, mode: .held)
    controller.dispatch(.copyScreenshot)

    let (second, secondPane) = try addCapturing(.blue, mode: .held)
    controller.dispatch(.copyScreenshot)

    failNextWrite()
    second.finish()

    let ended = await waitUntil {
      !(self.fixture.paneArea.paneView(for: secondPane)?.capturePending ?? true)
    }

    XCTAssertTrue(ended)
    first.finish()

    let png = await waitForPNG()

    XCTAssertEqual(pngPixel(try XCTUnwrap(png), 3, 3), [255, 0, 0, 255])
    XCTAssertFalse(texts().contains(skipped("Capture 1")), "\(texts())")
  }

  // MARK: States

  /// Catches a stale or untrusted frame for a pane the user cannot see. A pane whose view is hidden
  /// is asked with the hidden state, the applet refuses with a reason, and the notice names the
  /// pane and says why. Nothing reaches the clipboard.
  func testAHiddenPaneIsRefusedWithANoticeAndNeverAStaleFrame() async throws {
    let (applet, _) = try addCapturing(.red)

    controller.dispatch(.copyScreenshot)
    let png5 = await waitForPNG()
    XCTAssertNotNil(png5)
    pasteboard.clearContents()

    applet.color = .blue
    applet.view.isHidden = true
    controller.dispatch(.copyScreenshot)

    XCTAssertEqual(applet.requests.last?.state, .hidden)
    XCTAssertNil(pngOnPasteboard())
    XCTAssertTrue(
      texts().contains { $0.contains("Capture 1") && $0.contains("hidden") }, "\(texts())")
  }
}
