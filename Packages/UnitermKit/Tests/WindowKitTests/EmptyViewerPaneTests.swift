import AppKit
import AppletKit
import DirectoryTestSupport
import GeoData
import PaneModel
import SourceTestSupport
import XCTest

@testable import DataViewerApplet
@testable import ImageViewerApplet
@testable import MapViewerApplet
@testable import TextViewerApplet
@testable import WindowKit

@MainActor
private final class Focusable: NSView {
  override var acceptsFirstResponder: Bool { true }
}

/// Stands in for the system's open panel. It counts each ask and answers with `answer`. While
/// `holds` is true, the panel stays up until `finish(with:)` answers it, as a user who has not
/// chosen yet.
@MainActor
private final class PanelProbe {
  private(set) var asked = 0
  private(set) var windows: [NSWindow?] = []
  var answer: [URL] = []
  var holds = false
  private var waiting: CheckedContinuation<[URL], Never>?

  var picker: OpenPicker {
    { [weak self] _, window in
      guard let self else { return [] }

      asked += 1
      windows.append(window)

      guard holds else { return answer }

      return await withCheckedContinuation { waiting = $0 }
    }
  }

  var isUp: Bool { waiting != nil }

  func finish(with urls: [URL]) {
    waiting?.resume(returning: urls)
    waiting = nil
  }
}

/// An empty viewer pane: how it takes the keyboard, and the open panel it shows when the user makes
/// it. The four viewers are real, and the open panel is a probe, so no real panel ever shows.
///
/// A test window never becomes key, so the window's focus mark never follows the responder here.
/// These prove where the keyboard goes. The UI tests prove the mark and the shortcut on screen.
@MainActor
final class EmptyViewerPaneTests: XCTestCase {
  private var folder: URL!

  private static let choices: [AppletChoice] = [
    .textViewer, .imageViewer, .dataViewer, .mapViewer(region: nil),
  ]

  /// The viewers whose empty pane shows an Open button. The map has none, since it is usable with
  /// no file, so it never asks.
  private static let asking: [AppletChoice] = [.textViewer, .imageViewer, .dataViewer]

  override func setUp() async throws {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-empty-viewer-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("# one".utf8).write(to: folder.appendingPathComponent("a.md"))
    try Data("x\n1\n".utf8).write(to: folder.appendingPathComponent("a.csv"))
    try Data("not an image".utf8).write(to: folder.appendingPathComponent("a.png"))

    self.folder = folder

    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
  }

  /// A window whose first pane is a fake applet, and whose viewer choices make real viewers that
  /// ask `probe` for a file.
  private func makeFixture(_ probe: PanelProbe) throws -> WindowFixture {
    let path = folder.path
    let directories = DirectoryResolver.testing()
    let picker = probe.picker

    let fixture = try WindowFixture(
      makeChoice: { choice in
        switch choice {
        case .textViewer:
          return TextViewerApplet(
            startDirectory: path, directories: directories, sources: .testing(), picker: picker)
        case .imageViewer:
          return ImageViewerApplet(
            startDirectory: path, directories: directories, sources: .testing(), picker: picker)
        case .dataViewer:
          return DataViewerApplet(
            startDirectory: path, directories: directories, sources: .testing(), picker: picker)
        case .mapViewer(let region):
          return MapViewerApplet(
            startDirectory: path, region: region, directories: directories, sources: .testing(),
            picker: picker)
        default:
          return nil
        }
      },
      restorers: AppletRestorers([
        TextViewerApplet.restoration(directories: directories, sources: .testing(), picker: picker)
      ]))

    addTeardownBlock { @MainActor in
      for applet in fixture.controller.paneArea.applets { applet.close() }

      fixture.cleanUp()
    }

    return fixture
  }

  /// The file a choice's viewer opens, by its kind.
  private func file(for choice: AppletChoice) -> URL {
    switch choice {
    case .imageViewer: return folder.appendingPathComponent("a.png")
    case .dataViewer: return folder.appendingPathComponent("a.csv")
    default: return folder.appendingPathComponent("a.md")
    }
  }

  /// True while the viewer still holds only its placeholder tab, which shows the empty state.
  private func holdsOnlyThePlaceholder(_ applet: (any Applet)?) -> Bool {
    switch applet {
    case let text as TextViewerApplet:
      return text.publishedTabs.all.count == 1 && text.selected.holdsNothing
    case let image as ImageViewerApplet:
      return image.publishedTabs.all.count == 1 && image.selected.holdsNothing
    case let data as DataViewerApplet:
      return data.publishedTabs.all.count == 1 && data.displayed.path == nil
    default:
      return false
    }
  }

  /// The path of the file the viewer's selected tab holds.
  private func shownPath(_ applet: (any Applet)?) -> String? {
    switch applet {
    case let text as TextViewerApplet: return text.selected.record.path
    case let image as ImageViewerApplet: return image.selected.record.path
    case let data as DataViewerApplet: return data.displayed.path
    default: return nil
    }
  }

  /// Picks `choice` in a new pane's launcher, as the user does. Returns the pane.
  private func choose(_ choice: AppletChoice, in fixture: WindowFixture) throws -> NodeID {
    let controller = fixture.controller
    let pane = try XCTUnwrap(controller.openLauncher(axis: .row))
    let launcher = try XCTUnwrap(controller.paneArea.applet(for: pane) as? LauncherApplet)

    try launcher.onChoose?(choice)
    fixture.layout()

    return pane
  }

  /// Proves `applet` asked for no panel since the probe counted `before`, with a positive control
  /// in place of a wait that could end before a wrong ask arrives.
  ///
  /// Each open the act started is a main-actor task queued before the barrier, so once the barrier
  /// runs, each has begun and holds the pane's open wait or is past it. Once the wait clears, a
  /// wrong ask has reached the probe, since nothing suspends between the wait and the panel. The
  /// viewer's own open then asks once, and it has asked once its own wait clears. A count past one
  /// more than `before` names a wrong ask, and a count of `before` names a control that never ran.
  private func assertAskedNothing(
    _ applet: (any Applet)?, since before: Int, probe: PanelProbe, _ what: String
  ) async throws {
    let viewer = try XCTUnwrap(applet as? any TabNavigating, "\(what) is no viewer")

    await Task { @MainActor in }.value

    let earlierDone = await waitUntil { !SourceOpening.isWaiting(viewer) }
    XCTAssertTrue(earlierDone, "\(what) never finished an open it started")

    viewer.openPanelForNewTab()

    await Task { @MainActor in }.value

    let controlDone = await waitUntil { !SourceOpening.isWaiting(viewer) }
    XCTAssertTrue(controlDone, "the control open on \(what) never finished")
    XCTAssertEqual(probe.asked, before + 1, "\(what) asked for a panel")
  }

  // MARK: The keyboard

  /// Catches an empty viewer pane that the next-pane key marks but gives no keyboard. The text
  /// viewer's empty message took no responder, so the keyboard stayed in the pane before, and the
  /// window's mark followed it back there. Every viewer holds the keyboard in its own pane.
  func testTheNextPaneKeyGivesAnEmptyViewerPaneTheKeyboard() throws {
    for choice in Self.choices {
      let probe = PanelProbe()
      let fixture = try makeFixture(probe)
      let controller = fixture.controller
      let window = try XCTUnwrap(controller.window)
      let first = controller.focusedPane
      let neighbor = Focusable(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

      try XCTUnwrap(controller.paneArea.applet(for: first)).view.addSubview(neighbor)

      let viewer = try XCTUnwrap(controller.openPane(choice, axis: .row))
      fixture.layout()

      controller.paneArea.focus(first)
      XCTAssertTrue(window.makeFirstResponder(neighbor))

      controller.dispatch(.focusNextPane)

      XCTAssertEqual(controller.focusedPane, viewer, "\(choice)")
      XCTAssertTrue(
        controller.paneArea.paneView(for: viewer)?.holdsKeyboard == true,
        "the empty \(choice) pane does not hold the keyboard: \(String(describing: window.firstResponder))"
      )
    }
  }

  /// Catches a click on an empty text viewer that focuses the pane only when it lands on the
  /// message's text. A press on the margin goes up to the pane, which asks the viewer for focus.
  /// The viewer must then take the keyboard, as the image and data viewers do.
  ///
  /// The press is handed to the view under the point. The window first offers that view the
  /// keyboard, which the body's margin refuses, so the hand-off loses nothing a live click does.
  func testAClickOnAnEmptyViewersMarginGivesThePaneTheKeyboard() throws {
    for choice in [AppletChoice.textViewer, .imageViewer, .dataViewer] {
      let probe = PanelProbe()
      let fixture = try makeFixture(probe)
      let controller = fixture.controller
      let window = try XCTUnwrap(controller.window)
      let first = controller.focusedPane
      let neighbor = Focusable(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

      try XCTUnwrap(controller.paneArea.applet(for: first)).view.addSubview(neighbor)

      let viewer = try XCTUnwrap(controller.openPane(choice, axis: .row))
      let applet = try XCTUnwrap(controller.paneArea.applet(for: viewer))
      fixture.layout()

      controller.paneArea.focus(first)
      XCTAssertTrue(window.makeFirstResponder(neighbor))

      let view = applet.view
      let point = view.convert(NSPoint(x: 8, y: view.isFlipped ? view.bounds.maxY - 8 : 8), to: nil)
      let content = try XCTUnwrap(window.contentView)
      let hit = try XCTUnwrap(content.hitTest(content.convert(point, from: nil)))

      XCTAssertTrue(hit.isDescendant(of: view), "the press missed the \(choice) pane")
      XCTAssertFalse(hit is NSControl, "the press landed on a control in the \(choice) pane")

      let press = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: 1))

      if hit.acceptsFirstResponder { window.makeFirstResponder(hit) }

      hit.mouseDown(with: press)

      XCTAssertTrue(
        controller.paneArea.paneView(for: viewer)?.holdsKeyboard == true,
        "a click on the empty \(choice) pane left the keyboard at "
          + "\(String(describing: window.firstResponder))")
    }
  }

  // MARK: The open panel a new pane shows

  /// Catches a viewer the user picks for a new pane that waits for an Open click. It asks for a
  /// file at once, over its window, and the file it gets fills the pane's one tab.
  func testPickingAnEmptyViewerInTheLauncherShowsTheOpenPanelAtOnce() async throws {
    for choice in Self.asking {
      let probe = PanelProbe()
      let fixture = try makeFixture(probe)

      probe.answer = [file(for: choice)]

      let pane = try choose(choice, in: fixture)

      let asked = await waitUntil { probe.asked == 1 }
      XCTAssertTrue(asked, "the \(choice) pane showed no open panel")
      XCTAssertTrue(probe.windows.first ?? nil === fixture.controller.window)

      let applet = fixture.controller.paneArea.applet(for: pane)
      let filled = await waitUntil { self.shownPath(applet) == self.file(for: choice).path }

      XCTAssertTrue(filled, "the \(choice) pane did not open the chosen file")
      XCTAssertEqual(applet?.publishedTabs.all.count, 1, "the file did not replace the placeholder")
    }
  }

  /// Catches a cancelled panel that leaves anything but the empty pane. The pane keeps its one
  /// placeholder tab and its Open button, and asks again only when the user does.
  func testCancellingThePanelLeavesTheEmptyPane() async throws {
    for choice in Self.asking {
      let probe = PanelProbe()
      let fixture = try makeFixture(probe)
      let pane = try choose(choice, in: fixture)

      // The probe answers at once, so the open has returned by the time the count moves.
      let asked = await waitUntil { probe.asked == 1 }
      XCTAssertTrue(asked, "the \(choice) pane showed no open panel")

      let applet = fixture.controller.paneArea.applet(for: pane)

      XCTAssertTrue(holdsOnlyThePlaceholder(applet), "a cancel changed the \(choice) pane")
      XCTAssertEqual(probe.asked, 1)

      if let text = applet as? TextViewerApplet,
        case .message(_, let offersOpen, _) = text.content.body
      {
        XCTAssertTrue(offersOpen, "the cancelled text viewer offers no Open button")
      } else if applet is TextViewerApplet {
        XCTFail("the cancelled text viewer shows no message")
      }
    }
  }

  /// Catches a new pane's panel that handles a failed file differently from the pane's own Open
  /// button. A missing file and a file of the wrong kind each show the message and the Open button
  /// that the button's open shows, since both come from the same open.
  func testAFailedFileShowsWhatThePanesOwnOpenShows() async throws {
    let missing = folder.appendingPathComponent("gone.md")
    let wrong = folder.appendingPathComponent("a.csv")

    for answer in [missing, wrong] {
      let probe = PanelProbe()
      let fixture = try makeFixture(probe)

      probe.answer = [answer]

      let pane = try choose(.textViewer, in: fixture)
      let made = try XCTUnwrap(fixture.controller.paneArea.applet(for: pane) as? TextViewerApplet)

      let reference = TextViewerApplet(
        startDirectory: folder.path, directories: .testing(), sources: .testing(),
        picker: probe.picker)
      defer { reference.close() }

      reference.openPanelForNewTab()

      let settled = await waitUntil {
        probe.asked == 2 && Self.failed(made) && Self.failed(reference)
      }

      XCTAssertTrue(settled, "\(answer.lastPathComponent) did not fail in both panes")
      XCTAssertEqual(made.content.body, reference.content.body)

      if case .message(_, let offersOpen, _) = made.content.body {
        XCTAssertTrue(offersOpen, "the failed pane offers no Open button")
      }
    }
  }

  private static func failed(_ applet: TextViewerApplet) -> Bool {
    guard case .message(let text, _, _) = applet.content.body else { return false }

    return !text.isEmpty && text != "Opening\u{2026}" && text != TextViewerApplet.emptyText
  }

  /// Catches a panel that a pane the user did not make empty shows. A pane the window opens for a
  /// choice without the launcher, as a program's split does, a routed pane, and a map the user
  /// opened at a picked place each start with no panel.
  ///
  /// The plain map from the launcher shows no panel either. Its pane has no Open button, and it is
  /// usable with no file.
  func testOnlyTheUsersLauncherPickOfAnEmptyViewerShowsThePanel() async throws {
    for choice in Self.choices {
      let probe = PanelProbe()
      let fixture = try makeFixture(probe)

      let pane = try XCTUnwrap(fixture.controller.openPane(choice, axis: .row))

      try await assertAskedNothing(
        fixture.controller.paneArea.applet(for: pane), since: 0, probe: probe,
        "a \(choice) pane opened without the launcher")
    }

    let probe = PanelProbe()
    let fixture = try makeFixture(probe)
    let routed = TextViewerApplet(
      startDirectory: folder.path, directories: .testing(), sources: .testing(),
      picker: probe.picker)

    XCTAssertNotNil(
      fixture.controller.placeRouted(routed, beside: fixture.controller.focusedPane))

    let paris = try XCTUnwrap(
      GeoRegion(
        center: GeoCoordinate(latitude: 48.85, longitude: 2.35),
        span: GeoSpan(latitudeDelta: 0.2, longitudeDelta: 0.2)))

    let placed = try choose(.mapViewer(region: paris), in: fixture)

    try await assertAskedNothing(routed, since: 0, probe: probe, "a routed pane")
    try await assertAskedNothing(
      fixture.controller.paneArea.applet(for: placed), since: 1, probe: probe,
      "a map at a picked place")

    let mapProbe = PanelProbe()
    let mapFixture = try makeFixture(mapProbe)
    let plain = try choose(.mapViewer(region: nil), in: mapFixture)

    XCTAssertTrue(mapFixture.controller.paneArea.applet(for: plain) is MapViewerApplet)

    try await assertAskedNothing(
      mapFixture.controller.paneArea.applet(for: plain), since: 0, probe: mapProbe,
      "a plain map picked in the launcher")
  }

  /// Catches a pane reopened after its close that shows the panel again. The user made it once,
  /// and its reopen restores it.
  func testAReopenedPaneShowsNoPanel() async throws {
    let probe = PanelProbe()
    let fixture = try makeFixture(probe)
    let controller = fixture.controller
    let made = try choose(.textViewer, in: fixture)

    let asked = await waitUntil { probe.asked == 1 }
    XCTAssertTrue(asked)

    controller.closePane(made, appletEnded: false)
    XCTAssertFalse(controller.paneIDs.contains(made))

    await controller.reopenClosed()

    let back = try XCTUnwrap(
      controller.paneArea.applets.first { $0 is TextViewerApplet },
      "the closed text viewer did not come back")

    try await assertAskedNothing(back, since: 1, probe: probe, "the reopened pane")
  }

  /// Catches a file chosen in the panel that loads into a pane closed while the panel was up, or a
  /// crash when the panel answers. The closed viewer adds no tab and loads nothing.
  func testAPaneClosedWhileThePanelIsUpLoadsNothing() async throws {
    for choice in Self.asking {
      let probe = PanelProbe()
      let fixture = try makeFixture(probe)

      probe.holds = true

      let pane = try choose(choice, in: fixture)
      let applet = try XCTUnwrap(fixture.controller.paneArea.applet(for: pane))

      let up = await waitUntil { probe.isUp }
      XCTAssertTrue(up, "the \(choice) pane showed no open panel")

      fixture.controller.closePane(pane, appletEnded: false)
      XCTAssertFalse(fixture.controller.paneIDs.contains(pane))

      let adding = try XCTUnwrap(applet as? any TabAdding)

      probe.finish(with: [file(for: choice)])

      // The answer resumes the open on the main actor ahead of the barrier, and the open queues
      // its add before it returns. The add is decided once nothing waits.
      await Task { @MainActor in }.value

      let decided = await waitUntil { adding.sourceAdds.waiting == 0 }
      XCTAssertTrue(decided, "the closed \(choice) pane's add never ended")

      XCTAssertNil(shownPath(applet), "the closed \(choice) pane loaded the chosen file")
    }
  }
}
