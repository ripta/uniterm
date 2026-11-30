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
/// A program whose read scope does not hold the map's file gets the map without the file layer.
/// The file's markers are not drawn, and neither are the pin list and the box that explains a failed
/// file, since both come from the file. The program's own pins are another layer, and show. The map's
/// region is left as the user's view. After a file load it is fitted to the file's pins, so the image
/// shows the file's extent. Whether a caller that may not read the file should get that region is an
/// open question for the user.
///
/// A marker that fails to draw fails the capture, since an image without a pin is not the screen.
///
/// A map whose tiles failed to load shows no base map, and an image of it would pass for a plain
/// success, so it returns `tilesUnavailable`. A map still loading captures what the screen shows.
extension MapViewerApplet: PaneCapturing {
  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    if let refusal = request.refusal(tabs: publishedTabs) {
      completion(.failure(refusal))
      return
    }

    let redacted = readRefusal(for: request) != nil

    guard tileFailure == nil else {
      completion(.failure(CaptureFailure(.tilesUnavailable)))
      return
    }

    let root: NSView = request.target == .pane ? content : content.mapView
    let result =
      redacted
      ? content.withoutFileDetails { draw(request, root: root, redacted: true) }
      : draw(request, root: root, redacted: false)

    completion(result)
  }

  private func draw(_ request: CaptureRequest, root: NSView, redacted: Bool) -> CaptureResult {
    let isPane = request.target == .pane
    let scale = request.scale
    let base: CGImage

    switch ViewCapture.image(of: root, scale: scale) {
    case .success(let image): base = image
    case .failure(let failure): return .failure(failure)
    }

    var layers = [ViewCapture.Layer(image: base, frame: root.bounds)]
    let markers = content.visibleMarkers.filter { !redacted || !content.isFileMarker($0) }

    for marker in markers {
      switch ViewCapture.image(of: marker, scale: scale) {
      case .success(let image):
        layers.append(.init(image: image, frame: marker.convert(marker.bounds, to: root)))
      case .failure(let failure):
        return .failure(failure)
      }
    }

    if isPane {
      switch overlapsOverMarkers(markers, scale: scale) {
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
  private func overlapsOverMarkers(_ markers: [MapMarkerView], scale: CGFloat)
    -> Result<[ViewCapture.Layer], CaptureFailure>
  {
    var layers: [ViewCapture.Layer] = []

    for overlay in content.viewsOverMap {
      for marker in markers {
        let shared = marker.convert(marker.bounds, to: content).intersection(overlay.frame)

        guard !shared.isEmpty else { continue }

        let local = content.convert(shared, to: overlay)

        switch ViewCapture.image(of: overlay, in: local, scale: scale) {
        case .success(let image): layers.append(.init(image: image, frame: shared))
        case .failure(let failure): return .failure(failure)
        }
      }
    }

    return .success(layers)
  }
}
