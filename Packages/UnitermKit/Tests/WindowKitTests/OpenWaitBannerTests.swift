import AppKit
import AppletKit
import XCTest

@testable import WindowKit

/// What the banner does with the files it holds, and what comes of the window made for it.
@MainActor
final class OpenWaitBannerTests: XCTestCase {
  private func fixture() throws -> StuckFixture {
    let fixture = try StuckFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func wait(
    _ what: String, until done: @MainActor () -> Bool, file: StaticString = #filePath,
    line: UInt = #line
  ) async throws {
    for _ in 0..<500 where !done() {
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertTrue(done(), what, file: file, line: line)
  }

  private func frames(_ window: MainWindowController) -> [String] {
    window.paneArea.tree.layout(in: window.paneArea.bounds.size).frames.values
      .map { NSStringFromRect($0) }.sorted()
  }

  private func three(_ fixture: StuckFixture) throws -> [URL] {
    [try fixture.stuck("1.txt"), try fixture.stuck("2.txt"), try fixture.stuck("3.txt")]
  }

  /// Catches Try Again that opens a batch one file at a time, so each splits the user's pane, and
  /// one that loses a program's one new window.
  func testTryAgainOpensTheSameBatchTheSameWay() async throws {
    for program in [false, true] {
      let reference = try fixture()
      let plain = try reference.routing.windows.open()
      reference.slow.comeBack()
      reference.healthy = 3
      reference.holdsPatience = true
      let files = try three(reference)
      _ =
        program
        ? await reference.opener.open(files, from: reference.routing.windows.launchAnchor())
        : await reference.opener.openNearest(files, from: reference.routing.windows.launchAnchor())

      let fixture = try fixture()
      let window = try fixture.routing.windows.open()
      fixture.slow.fail(with: [EIO, EIO, EIO])
      fixture.slow.comeBack()
      fixture.healthy = 3
      let failing = try three(fixture)
      _ =
        program
        ? await fixture.opener.open(failing, from: fixture.routing.windows.launchAnchor())
        : await fixture.opener.openNearest(failing, from: fixture.routing.windows.launchAnchor())

      XCTAssertEqual(window.openWaits.unchecked.count, 3, "program: \(program)")

      window.openWaits.retryAll()
      try await wait("the three open") { fixture.opened.count == 3 }
      try await Task.sleep(for: .milliseconds(100))

      XCTAssertEqual(fixture.controllers.count, reference.controllers.count, "program: \(program)")
      XCTAssertEqual(
        frames(window), frames(plain), "program: \(program)")
      XCTAssertEqual(
        fixture.controllers.map(\.paneIDs.count), reference.controllers.map(\.paneIDs.count),
        "program: \(program)")
    }
  }

  /// Catches Try Again that routes by rank what the user asked to choose an applet for.
  func testTryAgainShowsTheChooserAgain() async throws {
    let fixture = try fixture()
    let window = try fixture.routing.windows.open()
    fixture.slow.fail(with: [EIO])
    fixture.slow.comeBack()
    fixture.healthy = 1
    var shown = 0

    _ = await fixture.opener.openWithChoice(
      try fixture.stuck("one.txt"), from: fixture.routing.windows.launchAnchor()
    ) { _, _ in
      shown += 1
      return .cancelled
    }

    XCTAssertEqual(shown, 0)

    window.openWaits.retryAll()

    try await wait("the chooser shows") { shown == 1 }
    XCTAssertEqual(fixture.opened, [])
  }

  /// Catches a chooser sheet that comes up over what the user is typing, where Return answers it.
  func testALateOpenWithWaitsToBeAskedOnceTheUserMovedOn() async throws {
    let fixture = try fixture()
    let window = try fixture.routing.windows.open()
    let file = try fixture.stuck("one.txt")
    let anchor = fixture.routing.windows.launchAnchor()
    var shown = 0

    let open = Task { @MainActor in
      await fixture.opener.openWithChoice(file, from: anchor) { _, _ in
        shown += 1
        return .cancelled
      }
    }

    try await wait("the banner shows") { !window.openWaits.isEmpty }
    fixture.clock = 30
    fixture.secondsSinceKey = 1
    fixture.slow.comeBack()
    _ = await open.value

    XCTAssertEqual(shown, 0)
    XCTAssertEqual(window.openWaits.readyText, "\u{201C}one.txt\u{201D} is ready to open.")
    XCTAssertFalse(window.contentController.openWaitBanner.isHidden)

    window.openWaits.chooseFirst()

    try await wait("the chooser shows") { shown == 1 }
    XCTAssertTrue(window.openWaits.isEmpty)
  }

  /// Catches a chooser held back from a user who did nothing but wait.
  func testALateOpenWithAsksAtOnceWhenTheUserDidNothing() async throws {
    let fixture = try fixture()
    let window = try fixture.routing.windows.open()
    let file = try fixture.stuck("one.txt")
    let anchor = fixture.routing.windows.launchAnchor()
    var shown = 0

    let open = Task { @MainActor in
      await fixture.opener.openWithChoice(file, from: anchor) { _, _ in
        shown += 1
        return .cancelled
      }
    }

    try await wait("the banner shows") { !window.openWaits.isEmpty }
    fixture.clock = 30
    fixture.slow.comeBack()
    _ = await open.value

    XCTAssertEqual(shown, 1)
    XCTAssertTrue(window.openWaits.isEmpty)
  }

  /// Catches a window made for the banner that stays, and is saved, once its failure is dismissed.
  func testDismissClosesAWindowMadeOnlyForTheBanner() async throws {
    let fixture = try fixture()

    let report = await fixture.opener.openNearest([try fixture.stuck("one.txt")], from: nil)

    fixture.slow.fail(with: [EIO])
    fixture.slow.comeBack()
    await report.waiting?.value

    let window = try XCTUnwrap(fixture.controllers.first)
    XCTAssertEqual(window.openWaits.unchecked.count, 1)

    window.openWaits.dismissUnchecked()

    XCTAssertEqual(fixture.controllers.count, 0)
  }

  /// Catches a window the user made use of closed with its last waiting file.
  func testAWindowTheUserUsedOutlivesItsCancel() async throws {
    for use in ["typed", "moved", "resized"] {
      let fixture = try fixture()

      let report = await fixture.opener.openNearest([try fixture.stuck("one.txt")], from: nil)

      let window = try XCTUnwrap(fixture.controllers.first)
      let frame = try XCTUnwrap(window.window).frame

      switch use {
      case "typed":
        let launcher = try XCTUnwrap(
          window.paneArea.applet(for: window.focusedPane) as? LauncherApplet)
        launcher.launcher.setFilter("term")

      case "moved":
        window.window?.setFrameOrigin(NSPoint(x: frame.minX + 40, y: frame.minY + 40))

      default:
        window.window?.setFrame(frame.insetBy(dx: -20, dy: -20), display: false)
      }

      window.openWaits.cancelAll()
      await report.waiting?.value

      XCTAssertEqual(fixture.controllers.count, 1, use)
    }
  }

  /// Catches a batch read to VoiceOver once for each of its files, waiting or failed.
  func testABatchIsAnnouncedOnce() async throws {
    for fails in [false, true] {
      let fixture = try fixture()
      let window = try fixture.routing.windows.open()
      var said: [String] = []
      window.contentController.openWaitBanner.postAnnouncement = { _, text in said.append(text) }

      if fails {
        fixture.slow.fail(with: [EIO, EIO, EIO])
        fixture.slow.comeBack()
        fixture.healthy = 3
      }

      _ = await fixture.opener.openNearest(
        try three(fixture), from: fixture.routing.windows.launchAnchor())

      XCTAssertEqual(said.count, 1, "fails: \(fails), said \(said)")
    }
  }

  /// Catches files that fail together after their wait, each posted as a message of its own.
  func testLateFailuresThatArriveTogetherArePostedOnce() async throws {
    let fixture = try fixture()
    let window = try fixture.routing.windows.open()
    fixture.holdsGathering = true

    let report = await fixture.opener.openNearest(
      try three(fixture), from: fixture.routing.windows.launchAnchor())

    let before = window.statusCenter.history.count
    fixture.slow.fail(with: [EIO, EIO, EIO])
    fixture.slow.comeBack()

    try await wait("every file failed") { window.openWaits.unchecked.count == 3 }
    fixture.holdsGathering = false
    await report.waiting?.value

    XCTAssertEqual(window.statusCenter.history.count, before + 1)
  }

  /// Catches a banner that takes its space from a window already as short as its panes allow, which
  /// cuts off the last pane until the banner goes.
  func testAWindowAtItsMinimumHeightGrowsForTheBanner() async throws {
    let fixture = try fixture()
    let window = try fixture.routing.windows.open()
    _ = window.placeRouted(FakeApplet(), beside: window.focusedPane)
    _ = window.placeRouted(FakeApplet(), beside: window.focusedPane)
    let frame = try XCTUnwrap(window.window)
    window.contentController.view.layoutSubtreeIfNeeded()
    frame.setContentSize(NSSize(width: 420, height: frame.contentMinSize.height))
    window.contentController.view.layoutSubtreeIfNeeded()
    let before = frame.frame

    let report = await fixture.opener.openNearest(
      [try fixture.stuck("one.txt")], from: fixture.routing.windows.launchAnchor())

    window.contentController.view.layoutSubtreeIfNeeded()
    XCTAssertGreaterThanOrEqual(
      window.paneArea.frame.height, window.paneArea.minimumSize.height - 0.5)

    window.openWaits.cancelAll()
    await report.waiting?.value

    XCTAssertEqual(frame.frame, before)
  }

  /// A window as short as its panes allow, which the banner of one waiting file has grown.
  private func grown(_ fixture: StuckFixture) async throws -> (
    window: MainWindowController, frame: NSWindow, before: NSRect, report: RoutedOpenReport
  ) {
    let window = try fixture.routing.windows.open()
    _ = window.placeRouted(FakeApplet(), beside: window.focusedPane)
    _ = window.placeRouted(FakeApplet(), beside: window.focusedPane)
    let frame = try XCTUnwrap(window.window)
    window.contentController.view.layoutSubtreeIfNeeded()
    frame.setContentSize(NSSize(width: 420, height: frame.contentMinSize.height))
    frame.setFrameOrigin(NSPoint(x: 200, y: 200))
    window.contentController.view.layoutSubtreeIfNeeded()
    let before = frame.frame

    let report = await fixture.opener.openNearest(
      [try fixture.stuck("one.txt")], from: fixture.routing.windows.launchAnchor())
    XCTAssertGreaterThan(frame.frame.height, before.height)

    return (window, frame, before, report)
  }

  private func clear(_ window: MainWindowController, _ report: RoutedOpenReport) async {
    window.openWaits.cancelAll()

    while window.openWaits.readyButton != nil { window.openWaits.chooseFirst() }

    await report.waiting?.value
  }

  /// Catches a layout saved while the banner shows that brings back a taller window with no banner,
  /// and a new window placed from the grown one.
  func testAGrownWindowIsSavedAsItWas() async throws {
    let fixture = try fixture()
    let scene = try await grown(fixture)

    XCTAssertEqual(scene.window.savedWindow()?.frame, scene.before)
    XCTAssertEqual(scene.window.restingFrame, scene.before)

    await clear(scene.window, scene.report)
  }

  /// Catches a window the user moved that stays taller, or jumps back to where it was, once the
  /// banner goes. A second row that arrives after the move must not change where it ends.
  func testAMovedWindowGetsItsHeightBackWhereItIs() async throws {
    for secondRow in [false, true] {
      let fixture = try fixture()
      let scene = try await grown(fixture)
      scene.frame.setFrameOrigin(NSPoint(x: 260, y: 240))
      let moved = scene.frame.frame
      var expected = moved
      expected.size.height = scene.before.height
      expected.origin.y = moved.maxY - scene.before.height

      XCTAssertEqual(scene.window.savedWindow()?.frame, expected, "second row: \(secondRow)")

      if secondRow {
        scene.window.openWaits.offer(
          fixture.routing.directory.appendingPathComponent("two.txt"), button: "Open\u{2026}"
        ) {}
        XCTAssertGreaterThan(scene.frame.frame.height, moved.height)
        XCTAssertEqual(scene.frame.frame.maxY, moved.maxY)
      }

      await clear(scene.window, scene.report)

      XCTAssertEqual(scene.frame.frame, expected, "second row: \(secondRow)")
    }
  }

  /// Catches a window the user resized that jumps back to its first size when the banner goes,
  /// because a second row reused the frame from before the first growth.
  func testAResizedWindowKeepsTheSizeTheUserGaveIt() async throws {
    let fixture = try fixture()
    let scene = try await grown(fixture)
    var resized = scene.frame.frame
    resized.origin.x += 40
    resized.size.width += 60
    resized.size.height += 1
    scene.frame.setFrame(resized, display: true)
    scene.window.contentController.view.layoutSubtreeIfNeeded()

    XCTAssertEqual(scene.window.savedWindow()?.frame, resized)

    scene.window.openWaits.offer(
      fixture.routing.directory.appendingPathComponent("two.txt"), button: "Open\u{2026}"
    ) {}
    XCTAssertGreaterThan(scene.frame.frame.height, resized.height)

    await clear(scene.window, scene.report)

    XCTAssertEqual(scene.frame.frame, resized)
  }

  /// Catches a window left grown because its banner went while it was in full screen.
  func testLeavingFullScreenGivesTheHeightBack() async throws {
    let fixture = try fixture()
    let scene = try await grown(fixture)

    scene.window.isFullScreen = { _ in true }
    await clear(scene.window, scene.report)
    XCTAssertGreaterThan(scene.frame.frame.height, scene.before.height)

    scene.window.isFullScreen = { _ in false }
    scene.window.windowDidExitFullScreen(
      Notification(name: NSWindow.didExitFullScreenNotification, object: scene.frame))

    XCTAssertEqual(scene.frame.frame, scene.before)
  }

  /// Catches a late file sent to a new window, because it was placed while the banner that just
  /// went still took its room.
  func testALateFileUsesTheRoomTheBannerGaveBack() async throws {
    let fixture = try fixture()
    let window = try fixture.routing.windows.open()
    let frame = try XCTUnwrap(window.window)
    window.contentController.view.layoutSubtreeIfNeeded()
    let chrome = window.contentController.chromeHeight
    frame.setContentSize(NSSize(width: 400, height: chrome + 215))
    window.contentController.view.layoutSubtreeIfNeeded()

    let report = await fixture.opener.openNearest(
      [try fixture.stuck("one.txt")], from: fixture.routing.windows.launchAnchor())

    window.contentController.view.layoutSubtreeIfNeeded()
    fixture.slow.comeBack()
    await report.waiting?.value

    XCTAssertEqual(window.paneIDs.count, 2)
    XCTAssertEqual(fixture.controllers.count, 1)
  }

  /// Catches a late file that opens in a window behind the one being typed in, with no sign of it.
  func testAWindowOpenedBehindIsNamedInTheFrontOne() async throws {
    let fixture = try fixture()
    let window = try fixture.routing.windows.open()

    let report = await fixture.opener.open(
      [try fixture.stuck("one.txt"), try fixture.stuck("two.txt")],
      from: fixture.routing.windows.launchAnchor())

    fixture.secondsSinceKey = 0
    fixture.clock = 30

    // The notice names the first late file to open, so one file answers before the other.
    fixture.slow.answer("one.txt")
    for _ in 0..<500 where fixture.opened.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(fixture.opened, ["one.txt"])

    fixture.slow.comeBack()
    await report.waiting?.value

    XCTAssertEqual(fixture.controllers.count, 2)
    XCTAssertEqual(
      window.statusCenter.history.map(\.text).filter { $0.contains("another window") },
      ["\u{201C}one.txt\u{201D} opened in another window."])
  }

  /// Catches a banner that leaves the user to find out which drive a file waits on.
  func testTheBannerNamesTheDriveOfAFileThatWaits() async throws {
    let fixture = try StuckFixture(namesDrive: true)
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    let window = try fixture.routing.windows.open()
    let drive = (fixture.slow.mount as NSString).lastPathComponent

    let report = await fixture.opener.openNearest(
      [try fixture.stuck("one.txt")], from: fixture.routing.windows.launchAnchor())

    XCTAssertEqual(
      window.openWaits.waitingText,
      "Still opening \u{201C}one.txt\u{201D} on \u{201C}\(drive)\u{201D}.")

    fixture.slow.comeBack()
    await report.waiting?.value
  }

  /// Catches a banner that names the drive of the path a program gave, and not the one that the
  /// present step of its open is on.
  func testTheBannerNamesTheDriveOfTheStepThatAProgramsOpenIsOn() async throws {
    let fixture = try StuckFixture(namesDrive: true)
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    let window = try fixture.routing.windows.open()
    let drive = (fixture.slow.mount as NSString).lastPathComponent
    let onShare = fixture.slow.mount + "/folder"
    let (first, endFirst) = AsyncStream.makeStream(of: Void.self)
    let (second, endSecond) = AsyncStream.makeStream(of: Void.self)

    let open = Task {
      await fixture.opener.noticed("link", at: "/Users/nobody/link", in: window) {
        await OpenSteps.current?.during(onShare) { for await _ in first {} }
        await OpenSteps.current?.during("/Users/nobody/file") { for await _ in second {} }

        return true
      }
    }

    let named = "Still opening \u{201C}link\u{201D} on \u{201C}\(drive)\u{201D}."

    for _ in 0..<500 where window.openWaits.waitingText != named {
      try await Task.sleep(for: .milliseconds(2))
    }

    XCTAssertEqual(window.openWaits.waitingText, named)

    endFirst.finish()

    for _ in 0..<500 where window.openWaits.waitingText == named {
      try await Task.sleep(for: .milliseconds(2))
    }

    XCTAssertEqual(window.openWaits.waitingText, "Still opening \u{201C}link\u{201D}.")

    endSecond.finish()
    _ = await open.value
    XCTAssertNil(window.openWaits.waitingText)
  }

  /// Catches a row whose icon takes the spare width, which leaves the name far from its symbol at
  /// the far side of the window.
  func testEachRowReadsFromItsSymbol() async throws {
    let fixture = try fixture()
    let window = try fixture.routing.windows.open()
    let banner = window.contentController.openWaitBanner

    _ = window.openWaits.add([(name: "report.csv", drive: nil, cancel: {})])
    window.contentController.view.layoutSubtreeIfNeeded()

    func descendants(of view: NSView) -> [NSView] {
      view.subviews + view.subviews.flatMap(descendants)
    }

    let shown = descendants(of: banner).filter { !$0.isHiddenOrHasHiddenAncestor }
    let icon = try XCTUnwrap(shown.first { $0 is NSImageView && !($0.superview is NSControl) })
    let label = try XCTUnwrap(shown.compactMap { $0 as? NSTextField }.first)
    let symbol = icon.convert(icon.bounds, to: banner)
    let name = label.convert(label.bounds, to: banner)

    XCTAssertLessThan(symbol.width, 32)
    XCTAssertLessThan(name.minX - symbol.maxX, 16)
  }

  /// Catches a banner that lies over the panes, hiding a prompt, a tab bar, or a pane's own banner.
  func testTheBannerHasSpaceOfItsOwnAboveThePanes() async throws {
    let fixture = try fixture()
    let window = try fixture.routing.windows.open()
    let content = window.contentController
    content.view.layoutSubtreeIfNeeded()
    let full = window.paneArea.convert(window.paneArea.bounds, to: content.view)

    let report = await fixture.opener.openNearest(
      [try fixture.stuck("one.txt")], from: fixture.routing.windows.launchAnchor())

    content.view.layoutSubtreeIfNeeded()
    let banner = content.openWaitBanner.convert(content.openWaitBanner.bounds, to: content.view)
    let panes = window.paneArea.convert(window.paneArea.bounds, to: content.view)

    XCTAssertGreaterThan(banner.height, 0)
    XCTAssertFalse(panes.intersects(banner), "panes \(panes), banner \(banner)")
    XCTAssertEqual(panes.height, full.height - banner.height, accuracy: 0.5)

    window.openWaits.cancelAll()
    await report.waiting?.value
    content.view.layoutSubtreeIfNeeded()

    XCTAssertEqual(window.paneArea.convert(window.paneArea.bounds, to: content.view), full)
  }
}
