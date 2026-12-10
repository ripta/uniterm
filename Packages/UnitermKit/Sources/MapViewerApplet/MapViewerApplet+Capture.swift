import AppKit
import AppletKit

/// The map viewer captures through the view hierarchy, and never through `MKMapSnapshotter`, so a
/// capture fetches no tile and shows the map as the screen does.
///
/// The tab is the map alone. The pane is the whole view, which adds the pin list, the place search,
/// and the box that explains a failed file.
///
/// Drawing the map view leaves out its annotation views, shown or not. So each visible live marker
/// view is drawn over the map image at its converted point, through the same view capture. No second
/// pin renderer exists, and a later marker style shows in every screenshot. The place search and
/// the failed-file box are ordinary subviews, so the pane's base image holds them. They are drawn
/// again only where a marker sits under them, so a marker never covers them.
///
/// A program whose read scope does not hold the map's file is refused with `outsideReadScope`, before
/// anything is drawn. Leaving out the file's markers, pin list, and failed-file box would not be
/// enough, since the map's region is fitted to the file's pins after a load. The image would still
/// show the file's extent. A map with no file, or one the caller may read, captures whole, with the
/// pins the pane holds.
///
/// A marker that fails to draw fails the capture, since an image without a pin is not the screen.
///
/// A map whose tiles failed to load shows no base map, and an image of it would pass for a plain
/// success, so it returns `tilesUnavailable`. A map still loading captures what the screen shows.
extension MapViewerApplet: PaneCapturing {
  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    if let refusal = request.refusal(tabs: publishedTabs) ?? readRefusal(for: request) {
      completion(.failure(refusal))
      return
    }

    guard selected.tileFailure == nil else {
      completion(.failure(CaptureFailure(.tilesUnavailable)))
      return
    }

    let view = selected.content
    let root: NSView = request.target == .pane ? container : view.mapView

    completion(renderingCapture(request) { draw(request, root: root, view: view) })
  }

  private func draw(_ request: CaptureRequest, root: NSView, view: MapViewerView) -> CaptureResult {
    let isPane = request.target == .pane
    let scale = request.scale
    let base: CGImage

    switch ViewCapture.image(of: root, scale: scale) {
    case .success(let image): base = image
    case .failure(let failure): return .failure(failure)
    }

    var layers = [ViewCapture.Layer(image: base, frame: root.bounds)]
    let markers = view.visibleMarkers

    for marker in markers {
      switch ViewCapture.image(of: marker, scale: scale) {
      case .success(let image):
        layers.append(.init(image: image, frame: marker.convert(marker.bounds, to: root)))
      case .failure(let failure):
        return .failure(failure)
      }
    }

    if isPane {
      switch overlapsOverMarkers(markers, in: view, root: root, scale: scale) {
      case .success(let found): layers += found
      case .failure(let failure): return .failure(failure)
      }
    }

    return ViewCapture.composite(
      layers, region: root.bounds, parentIsFlipped: root.isFlipped, scale: scale
    ).map { CapturedImage(image: $0, scale: scale) }
  }

  /// The parts of the place search and the failed-file box that a marker sits under, drawn again so
  /// they land above the marker.
  private func overlapsOverMarkers(
    _ markers: [MapMarkerView], in view: MapViewerView, root: NSView, scale: CGFloat
  ) -> Result<[ViewCapture.Layer], CaptureFailure> {
    var layers: [ViewCapture.Layer] = []

    for overlay in view.viewsOverMap {
      for marker in markers {
        let shared = marker.convert(marker.bounds, to: view).intersection(overlay.frame)

        guard !shared.isEmpty else { continue }

        let local = view.convert(shared, to: overlay)

        switch ViewCapture.image(of: overlay, in: local, scale: scale) {
        case .success(let image):
          layers.append(.init(image: image, frame: view.convert(shared, to: root)))
        case .failure(let failure): return .failure(failure)
        }
      }
    }

    return .success(layers)
  }
}
