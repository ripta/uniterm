import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// Where a pane puts its applet's view.
@MainActor
final class PaneFrameViewTests: XCTestCase {
  /// Catches an applet frame that is not finite. A pane starts at zero size, before the first
  /// layout. Insetting zero bounds by the gutter gives the null rect, whose origin is infinite.
  /// AppKit then clamps that frame into a constraint and logs a warning on every launch.
  func testAPaneSmallerThanItsGutterGivesTheAppletAFiniteEmptyFrame() {
    for bounds in [NSRect.zero, NSRect(x: 0, y: 0, width: 3, height: 1)] {
      let frame = PaneFrameView.appletFrame(in: bounds)

      XCTAssertFalse(frame.isNull, "\(bounds)")
      XCTAssertTrue(frame.origin.x.isFinite && frame.origin.y.isFinite, "\(bounds)")
      XCTAssertEqual(frame.size, .zero, "\(bounds)")
    }
  }

  /// Catches a gutter that is lost once the pane has room. A 100 by 50 pane holds its applet 2
  /// points in from every edge.
  func testAPaneWithRoomInsetsItsAppletByTheGutter() {
    XCTAssertEqual(
      PaneFrameView.appletFrame(in: NSRect(x: 0, y: 0, width: 100, height: 50)),
      NSRect(x: 2, y: 2, width: 96, height: 46))
  }

  /// Catches a badge that hides on a disconnected pane while a controller acts from it. The user
  /// disconnects the terminal a controller started from. The controller keeps acting through the
  /// groups it owns. Pane chrome is then the only place that offers Revoke All Controllers on that
  /// pane. A pane with no controller and no other control stays in the default state, unbadged.
  func testADisconnectedPaneShowsItsBadgeWhileAControllerActsFromIt() {
    var mark = PaneControlMark(
      access: .disconnected, driver: .none, owner: nil, inUnownedGroup: false,
      enableAvailable: true, revokeAvailable: false)

    XCTAssertFalse(mark.isShown, "a default pane showed a badge")

    mark.controllers = ["script (PID 1)"]
    mark.revokeAvailable = true

    XCTAssertTrue(mark.isShown, "a live controller acting from the pane left it unbadged")
  }

  // MARK: Pane-level marker menu

  @MainActor
  private final class FlippedContainer: NSView {
    override var isFlipped: Bool { true }
  }

  private struct Cluster {
    let container: NSView
    let window: NSWindow
    let view: PaneFrameView
    let applet: FakeApplet
    let presented: Presented
  }

  @MainActor
  private final class Presented {
    var menus: [NSMenu] = []
    var events: [NSEvent?] = []
  }

  private func makeCluster() -> Cluster {
    let applet = FakeApplet()
    let view = PaneFrameView(
      paneID: NodeID(rawValue: 1), applet: applet,
      frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let presented = Presented()
    let menu = NSMenu()
    let container = FlippedContainer(frame: view.frame)
    let window = NSWindow(
      contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)

    window.contentView = container
    container.addSubview(view)

    view.tabMenu = { menu }
    view.presentMenu = { menu, event, _ in
      presented.menus.append(menu)
      presented.events.append(event)
    }
    view.paneMarkers = [AppletMarker(kind: .authority), AppletMarker(kind: .chip)]

    return Cluster(
      container: container, window: window, view: view, applet: applet, presented: presented)
  }

  private func event(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags = []) throws
    -> NSEvent
  {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
  }

  /// What a click at a point of the pane lands on, found as the window finds it.
  private func hit(_ cluster: Cluster, at point: NSPoint) -> NSView? {
    let inFrame = cluster.container.convert(point, to: cluster.container.superview)

    return cluster.container.superview?.hitTest(inFrame)
  }

  private func markers(_ view: PaneFrameView) -> [AppletMarkerView] {
    view.subviews.compactMap { $0 as? AppletMarkerView }.sorted { $0.frame.minX < $1.frame.minX }
  }

  /// Catches a gap between two pane-level markers that hands a right-click to the applet beneath.
  /// The point between the markers belongs to the cluster, and a right-click there opens the menu.
  func testARightClickInTheGapBetweenMarkersOpensTheMenu() throws {
    let cluster = makeCluster()
    let pair = markers(cluster.view)

    XCTAssertEqual(pair.count, 2)

    let gap = NSPoint(x: (pair[0].frame.maxX + pair[1].frame.minX) / 2, y: pair[0].frame.midY)

    XCTAssertFalse(pair.contains { $0.frame.contains(gap) }, "the point is on a marker")

    let landed = try XCTUnwrap(hit(cluster, at: gap))

    XCTAssertTrue(landed is PaneMarkerCluster)
    XCTAssertFalse(landed.isDescendant(of: cluster.applet.view), "the click reached the applet")

    landed.rightMouseDown(with: try event(.rightMouseDown))

    XCTAssertEqual(cluster.presented.menus.count, 1)
  }

  /// Catches a left-click on a marker or in a gap that opens a menu or reaches the applet. Neither
  /// opens anything, and a plain left-click is not a Control-click.
  func testALeftClickOnTheClusterOpensNothingAndStopsThere() throws {
    let cluster = makeCluster()
    let pair = markers(cluster.view)
    let gap = NSPoint(x: (pair[0].frame.maxX + pair[1].frame.minX) / 2, y: pair[0].frame.midY)

    for point in [gap, NSPoint(x: pair[0].frame.midX, y: pair[0].frame.midY)] {
      let landed = try XCTUnwrap(hit(cluster, at: point))

      XCTAssertFalse(landed.isDescendant(of: cluster.applet.view))

      landed.mouseDown(with: try event(.leftMouseDown))
    }

    XCTAssertEqual(cluster.presented.menus.count, 0)
  }

  /// Catches a Control-click on a marker or a gap that does nothing, though it is a right-click on
  /// a Mac.
  func testAControlClickOnAMarkerOrAGapOpensTheMenu() throws {
    let cluster = makeCluster()
    let pair = markers(cluster.view)
    let gap = NSPoint(x: (pair[0].frame.maxX + pair[1].frame.minX) / 2, y: pair[0].frame.midY)

    for point in [gap, NSPoint(x: pair[1].frame.midX, y: pair[1].frame.midY)] {
      let landed = try XCTUnwrap(hit(cluster, at: point))

      landed.mouseDown(with: try event(.leftMouseDown, flags: .control))
    }

    XCTAssertEqual(cluster.presented.menus.count, 2)
  }

  /// Catches a cluster that swallows the applet's own pixels. A click just outside the markers'
  /// span, on either side, reaches the applet.
  func testAClickJustOutsideTheMarkersReachesTheApplet() throws {
    let cluster = makeCluster()
    let pair = markers(cluster.view)
    let y = pair[0].frame.midY

    for x in [pair[0].frame.minX - 1, pair[1].frame.maxX + 1] {
      let landed = try XCTUnwrap(hit(cluster, at: NSPoint(x: x, y: y)))

      XCTAssertFalse(landed is PaneMarkerCluster, "x \(x)")
    }
  }

  /// Catches a marker that VoiceOver cannot open the menu from, or a menu that opens with no tab.
  /// The show-menu action opens it under the cluster with no event. A pane with no markers has no
  /// cluster to hit, and a window with no menu opens nothing.
  func testShowMenuOpensTheMenuAndAPaneWithNoMarkersHasNoCluster() throws {
    let cluster = makeCluster()

    XCTAssertTrue(try XCTUnwrap(markers(cluster.view).first).accessibilityPerformShowMenu())
    XCTAssertEqual(cluster.presented.menus.count, 1)
    XCTAssertNil(cluster.presented.events[0])

    cluster.view.tabMenu = { nil }

    XCTAssertFalse(try XCTUnwrap(markers(cluster.view).first).accessibilityPerformShowMenu())
    XCTAssertEqual(cluster.presented.menus.count, 1)

    cluster.view.paneMarkers = []

    let corner = PaneFrameView.badgeFrame(in: cluster.view.bounds)
    let landed = hit(cluster, at: NSPoint(x: corner.midX - 30, y: corner.midY))

    XCTAssertFalse(landed is PaneMarkerCluster)
  }
}
