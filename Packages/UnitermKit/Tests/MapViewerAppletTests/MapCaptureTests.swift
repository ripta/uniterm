import AppKit
import AppletKit
import AppletTestSupport
import GeoData
import MapKit
import SourceAccess
import Theme
import XCTest

@testable import MapViewerApplet

/// Stands in for the map's delegate, so no tile outcome from the network reaches the applet. It
/// paints every overlay solid, which blanks the base map with a color the tiles cannot decide.
/// Markers still come from the view's own factory, so a test captures the real marker views.
@MainActor
private final class ControlledMap: NSObject, MKMapViewDelegate {
  let view: MapViewerView
  let fill: NSColor

  init(view: MapViewerView, fill: NSColor) {
    self.view = view
    self.fill = fill
  }

  func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
    let renderer = MKPolygonRenderer(polygon: overlay as! MKPolygon)
    renderer.fillColor = fill

    return renderer
  }

  func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
    view.mapView(mapView, viewFor: annotation)
  }
}

/// The map viewer's screenshot. These read pixels and need no network. They cannot prove the tiles
/// themselves, which the user checks in the real app.
@MainActor
final class MapCaptureTests: XCTestCase {
  private var windows: [NSWindow] = []
  private var delegates: [ControlledMap] = []

  private let gray = ThemeColor(hex: 0x808080)
  private let red = ThemeColor(hex: 0xFF0000)

  private func shown(width: Double = 600, height: Double = 400) -> MapViewerApplet {
    let applet = MapViewerApplet(startDirectory: nil)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.contentView = applet.content
    windows.append(window)

    applet.content.show(
      region: GeoRegion(
        center: GeoCoordinate(latitude: 37.33, longitude: -122.03),
        span: GeoSpan(latitudeDelta: 0.1, longitudeDelta: 0.1))!)
    applet.content.layoutSubtreeIfNeeded()

    return applet
  }

  /// A map with its delegate under the test's control, and a solid overlay over the whole base map
  /// when `fill` is given.
  private func controlled(_ applet: MapViewerApplet, fill: NSColor? = nil) {
    let delegate = ControlledMap(view: applet.content, fill: fill ?? .clear)
    delegates.append(delegate)
    applet.content.mapView.delegate = delegate

    guard fill != nil else { return }

    applet.content.mapView.addOverlay(
      MKPolygon(
        coordinates: [
          CLLocationCoordinate2D(latitude: 36, longitude: -124),
          CLLocationCoordinate2D(latitude: 36, longitude: -120),
          CLLocationCoordinate2D(latitude: 38.5, longitude: -120),
          CLLocationCoordinate2D(latitude: 38.5, longitude: -124),
        ], count: 4))
  }

  private func waitFor(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(10)

    while Date() < deadline {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(20))
    }

    return condition()
  }

  /// Waits until MapKit shows a marker view for each of the map's `count` pins. MapKit adds a new
  /// marker view to the window hidden and shows it a moment later, and a capture leaves out a hidden
  /// marker, as the screen does. So a view in the window is not yet a pin on screen.
  private func waitForShownMarkers(_ applet: MapViewerApplet, count: Int) async throws {
    let map = applet.content.mapView
    let shown = await waitFor {
      let markers = map.annotations.compactMap { $0 as? MapPinAnnotation }

      return markers.count == count
        && markers.allSatisfy { annotation in
          guard let view = map.view(for: annotation), view.window != nil else { return false }

          return !view.isHiddenOrHasHiddenAncestor
        }
    }

    try XCTSkipUnless(shown, "MapKit never showed the marker views in the test window")
  }

  private func count(
    in image: CGImage, near color: ThemeColor, rows: Range<Int>? = nil, columns: Range<Int>? = nil
  ) -> Int {
    let pixels = CapturePixels(image)
    var found = 0

    for y in rows ?? 0..<pixels.height {
      for x in columns ?? 0..<pixels.width
      where pixels.isNear(x, y, [color.red, color.green, color.blue], tolerance: 40) {
        found += 1
      }
    }

    return found
  }

  private func take(_ applet: MapViewerApplet, _ target: CaptureTarget) throws -> CGImage {
    try XCTUnwrap(captureNow(applet, CaptureRequest(target: target, scale: 2))).get().image
  }

  /// The pixel rows and columns that `rect`, in `owner`, covers in an image of `owner`.
  private func pixels(of rect: NSRect, in owner: NSView) -> (
    rows: Range<Int>, columns: Range<Int>
  ) {
    let top = owner.isFlipped ? rect.minY : owner.bounds.height - rect.maxY

    return (
      Int(top * 2)..<Int((top + rect.height) * 2), Int(rect.minX * 2)..<Int(rect.maxX * 2)
    )
  }

  private func blankedWithPaint(_ applet: MapViewerApplet, fill: NSColor, near color: ThemeColor)
    async -> Bool
  {
    controlled(applet, fill: fill)

    return await waitFor { [self] in
      guard let tab = try? take(applet, .tab) else { return false }

      return count(in: tab, near: color) > 600_000
    }
  }

  /// Catches a view capture that leaves out what MapKit draws itself, which would save a blank map
  /// as a success. A solid overlay stands in for the map's own drawing, so the check needs no
  /// network. It covers both targets, since the pane draws the map as a child of its own view. It
  /// cannot say that tiles render, which the user checks on screen.
  func testMapKitsOwnDrawingReachesTheTabAndThePaneCapture() async throws {
    let applet = shown()
    let painted = await blankedWithPaint(applet, fill: .red, near: red)

    XCTAssertTrue(painted, "the tab capture never held the overlay")

    let tab = try take(applet, .tab)
    let pane = try take(applet, .pane)

    XCTAssertEqual(tab.width, 1200)
    XCTAssertEqual(tab.height, 800)
    XCTAssertEqual(pane.width, 1200)
    XCTAssertGreaterThan(count(in: pane, near: red), 600_000)
  }

  /// Catches a pin that is missing from the image, or one drawn at the wrong place. The base map is
  /// blanked to gray, so only the marker view can put the accent in the marker's square, in the tab
  /// and in the pane. A map without the pin has no such pixels.
  func testAPinInTheImageIsTheLiveMarkerAtItsPlace() async throws {
    let applet = shown()
    let painted = await blankedWithPaint(
      applet, fill: NSColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1), near: gray)
    XCTAssertTrue(painted, "the overlay never painted")

    let accent = ThemePalette.latte[.red]
    let map = applet.content.mapView

    let empty = try take(applet, .tab)
    XCTAssertEqual(count(in: empty, near: accent), 0, "the blank map holds the accent")

    applet.content.replacePins(
      layer: .file,
      pins: [
        GeoPin(
          id: "a", coordinate: GeoCoordinate(latitude: 37.33, longitude: -122.03), label: "Pin",
          accent: .red)
      ], defaultAccent: .blue)

    let annotation = try XCTUnwrap(map.annotations.compactMap { $0 as? MapPinAnnotation }.first)
    let built = await waitFor { map.view(for: annotation)?.window != nil }
    try XCTSkipUnless(built, "MapKit built no marker view in the test window")

    let marker = try XCTUnwrap(map.view(for: annotation) as? MapMarkerView)

    for (target, owner) in [(CaptureTarget.tab, map as NSView), (.pane, applet.content as NSView)] {
      let image = try take(applet, target)
      let rect = marker.artView.convert(marker.artView.bounds, to: owner)
      let area = pixels(of: rect, in: owner)

      XCTAssertGreaterThan(
        count(in: image, near: accent, rows: area.rows, columns: area.columns), 100,
        "\(target) shows no marker at \(rect)")
      XCTAssertEqual(
        count(in: image, near: accent),
        count(in: image, near: accent, rows: area.rows, columns: area.columns),
        "\(target) shows the accent outside the marker")
    }
  }

  /// Catches a marker drawn over the box that explains a failed file. On screen the box sits above
  /// the markers, so a pin under it must not show through in the pane. The tab has no box, so the
  /// same pin shows there. The live marker test covers MapKit's placement of annotation views.
  func testAMarkerUnderTheFailedFileBoxDoesNotCoverIt() async throws {
    let applet = shown()
    let painted = await blankedWithPaint(
      applet, fill: NSColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1), near: gray)
    XCTAssertTrue(painted, "the overlay never painted")

    applet.content.show(explanation: ["The file could not be opened."])

    let box = try XCTUnwrap(applet.content.viewsOverMap.first)

    box.heightAnchor.constraint(equalToConstant: 60).isActive = true
    applet.content.layoutSubtreeIfNeeded()
    let map = applet.content.mapView
    let center = map.convert(NSPoint(x: box.frame.midX, y: box.frame.midY), from: applet.content)
    let annotation = MapPinAnnotation(
      pin: GeoPin(
        id: "a", coordinate: GeoCoordinate(latitude: 37.33, longitude: -122.03), label: "Pin",
        accent: .red), layer: .file, layerAccent: .blue)
    let marker = MapMarkerView(annotation: annotation, reuseIdentifier: MapMarkerView.pinReuse)

    marker.setFrameOrigin(
      NSPoint(x: center.x - marker.frame.width / 2, y: center.y - marker.frame.height / 2))
    map.addSubview(marker)

    let paneRect = marker.artView.convert(marker.artView.bounds, to: applet.content)
    XCTAssertTrue(
      box.frame.contains(paneRect), "the box \(box.frame) does not cover the marker at \(paneRect)")

    let tabArea = pixels(of: marker.artView.convert(marker.artView.bounds, to: map), in: map)
    let paneArea = pixels(of: paneRect, in: applet.content)
    let accent = ThemePalette.latte[.red]
    let tab = try take(applet, .tab)
    let pane = try take(applet, .pane)

    XCTAssertGreaterThan(
      count(in: tab, near: accent, rows: tabArea.rows, columns: tabArea.columns), 100)
    XCTAssertEqual(
      count(in: pane, near: accent, rows: paneArea.rows, columns: paneArea.columns),
      0, "the marker shows through the box")
  }

  /// Catches a pane capture without the pin list, and a tab capture that holds it. The list takes
  /// 260 points from the map's width, so the tab is narrower than the pane by that much. A pane with
  /// the list also differs from one without it, so the list is drawn into the image.
  func testThePinListIsInThePaneAndNotInTheTab() throws {
    let applet = shown()

    applet.content.setPinList(visible: true)
    applet.content.layoutSubtreeIfNeeded()

    let tab = try take(applet, .tab)
    let pane = try take(applet, .pane)

    XCTAssertEqual(pane.width, 1200)
    XCTAssertEqual(tab.width, 1200 - Int(PinListView.width) * 2)

    let plain = try take(shown(), .pane)

    XCTAssertGreaterThan(
      CapturePixels(pane).differences(from: CapturePixels(plain)), 10_000,
      "a pane with the list matches a pane without it")
  }

  /// Catches a failed tile load that never reaches the capture. MapKit's own delegate call, with an
  /// error, must make both targets return the reason, and the next finished load must clear it.
  func testMapKitsFailedLoadMakesTheCaptureReturnTilesUnavailableUntilALoadFinishes() throws {
    let applet = shown()
    let map = applet.content.mapView

    controlled(applet)

    XCTAssertNotNil(try captureNow(applet, CaptureRequest(target: .tab, scale: 2))?.get())

    applet.content.mapViewDidFailLoadingMap(
      map, withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))

    for target in [CaptureTarget.tab, .pane] {
      XCTAssertEqual(
        captureNow(applet, CaptureRequest(target: target, scale: 2))?.errorValue?.reason,
        .tilesUnavailable)
    }

    applet.content.mapViewDidFinishLoadingMap(map)

    XCTAssertNotNil(try captureNow(applet, CaptureRequest(target: .tab, scale: 2))?.get())
  }

  /// Catches a capture that hands over an image for a pane the host says is hidden or minimized,
  /// or for a tab that is not the selected one. The map keeps no frame, so each is refused. A full
  /// page request is refused too, since the map has no page.
  func testStatesTheCheckDidNotProveAreRefused() {
    let applet = shown()

    func reason(_ request: CaptureRequest) -> CaptureReason? {
      captureNow(applet, request)?.errorValue?.reason
    }

    XCTAssertEqual(reason(CaptureRequest(target: .tab, state: .hidden)), .paneHidden)
    XCTAssertEqual(reason(CaptureRequest(target: .pane, state: .minimized)), .windowMinimized)
    XCTAssertEqual(reason(CaptureRequest(target: .tab, tab: AppletTabID.make())), .unknownTab)
    XCTAssertEqual(reason(CaptureRequest(target: .fullPage)), .unsupportedContent)
  }

  // MARK: Read scope

  private func pin(_ id: String, _ latitude: Double, _ accent: ThemeToken) -> GeoPin {
    GeoPin(
      id: id, coordinate: GeoCoordinate(latitude: latitude, longitude: -122.03), label: id,
      accent: accent)
  }

  private func program(reading scope: ReadScope?) -> CaptureCaller {
    CaptureCaller(
      identity: AppletCaller(grant: "connection 1"),
      access: ReadAccess(scope: scope, resolvedDirectories: scope?.resolvedDirectories() ?? [:]))
  }

  /// A blanked map that shows the user's file with a red pin, and a program's own layer with a blue
  /// one, each as a live marker view.
  private func withTwoLayers() async throws -> MapViewerApplet {
    let applet = shown()
    let painted = await blankedWithPaint(
      applet, fill: NSColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1), near: gray)
    XCTAssertTrue(painted, "the overlay never painted")

    applet.record.path = "/synthetic/user/places.geojson"
    applet.content.replacePins(
      layer: .file, pins: [pin("mine", 37.36, .red)], defaultAccent: .green)
    applet.content.replacePins(
      layer: .command("own"), pins: [pin("own", 37.30, .blue)], defaultAccent: .green)

    try await waitForShownMarkers(applet, count: 2)

    return applet
  }

  /// Catches a capture that shows the user's file to a program that may not read it. The map's region
  /// is fitted to the file's pins, so any image of the map shows the file's extent. The capture is
  /// refused before anything is drawn, for the tab and the pane alike. The user's own capture and a
  /// program whose scope holds the file get both layers, so the check is about the scope.
  func testAProgramThatMayNotReadTheMapsFileIsRefusedAndAReaderGetsTheFileLayer() async throws {
    let applet = try await withTwoLayers()
    let red = ThemePalette.latte[.red]
    let blue = ThemePalette.latte[.blue]
    let held = try ReadScope(directories: ["/synthetic/user"])
    let other = try ReadScope(directories: ["/synthetic/elsewhere"])

    func result(_ caller: CaptureCaller, _ target: CaptureTarget) throws -> CaptureResult {
      try XCTUnwrap(captureNow(applet, CaptureRequest(target: target, caller: caller, scale: 2)))
    }

    for target in [CaptureTarget.tab, .pane] {
      for caller in [program(reading: other), program(reading: nil)] {
        XCTAssertEqual(
          try result(caller, target).errorValue?.reason, .outsideReadScope,
          "\(target) drew a map that shows a file the program may not read")
      }

      for caller in [CaptureCaller.user, program(reading: held)] {
        let image = try result(caller, target).get().image

        XCTAssertGreaterThan(count(in: image, near: red), 100, "\(target) lost the file's pin")
        XCTAssertGreaterThan(count(in: image, near: blue), 100, "\(target) lost the own pin")
      }
    }
  }

  /// Catches a refusal that reaches a map with no file. Its pins are the program's own, so a
  /// program that reads nothing still gets them.
  func testAMapWithNoFileStillCapturesAProgramsOwnPins() async throws {
    let applet = shown()
    let painted = await blankedWithPaint(
      applet, fill: NSColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1), near: gray)
    XCTAssertTrue(painted, "the overlay never painted")

    applet.content.replacePins(
      layer: .command("own"), pins: [pin("own", 37.30, .blue)], defaultAccent: .green)

    try await waitForShownMarkers(applet, count: 1)

    let blue = ThemePalette.latte[.blue]

    for target in [CaptureTarget.tab, .pane] {
      let image = try XCTUnwrap(
        captureNow(
          applet, CaptureRequest(target: target, caller: program(reading: nil), scale: 2))
      ).get().image

      XCTAssertGreaterThan(count(in: image, near: blue), 100, "\(target) lost the program's pin")
    }
  }
}
