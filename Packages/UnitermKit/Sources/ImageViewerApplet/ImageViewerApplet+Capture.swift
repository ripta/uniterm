import AppKit
import AppletKit

/// The image viewer captures its own views. A tab capture is the selected tab's content. A pane
/// capture is the pane with its tab bar.
///
/// The image and its tiles are raw layers with images for contents. `cacheDisplay` draws views,
/// not those layers, and would save the backdrop alone. So a tab that shows an image renders the
/// layer tree, and a tab that shows a message and its buttons renders the view hierarchy. A pane
/// capture draws the views of the pane, then draws the tab's layer image over its place.
///
/// A program's capture is refused when its read scope does not hold the selected tab's source, or
/// the real path of the image on screen. Those are the two paths the viewer's replies check before
/// they say where the image is, so a capture never shows a program what a reply withholds. The tab
/// bar's titles of tabs the program may not read are drawn blank.
extension ImageViewerApplet: PaneCapturing {
  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    if let refusal = request.refusal(tabs: publishedTabs) {
      completion(.failure(refusal))
      return
    }

    if let refusal = readRefusal(for: request) ?? selected.imageRefusal(for: request) {
      completion(.failure(refusal))
      return
    }

    let rendered = renderingCapture(request) {
      request.target == .tab
        ? selected.captureContent(scale: request.scale) : capturePane(scale: request.scale)
    }

    completion(rendered.map { CapturedImage(image: $0, scale: request.scale) })
  }

  /// The pane's views, and the tab's image over its place when the tab shows one.
  private func capturePane(scale: CGFloat) -> Result<CGImage, CaptureFailure> {
    let content = selected.content

    guard content.showsImage else { return ViewCapture.image(of: container, scale: scale) }

    let base: CGImage

    switch ViewCapture.image(of: container, scale: scale) {
    case .success(let image): base = image
    case .failure(let failure): return .failure(failure)
    }

    let layer: CGImage

    switch ViewCapture.layerImage(of: content, scale: scale) {
    case .success(let image): layer = image
    case .failure(let failure): return .failure(failure)
    }

    return ViewCapture.composite(
      [
        ViewCapture.Layer(image: base, frame: container.bounds),
        ViewCapture.Layer(image: layer, frame: container.convert(content.bounds, from: content)),
      ], region: container.bounds, parentIsFlipped: container.isFlipped, scale: scale)
  }
}

extension ImageTab {
  /// The tab's content as an image.
  func captureContent(scale: CGFloat) -> Result<CGImage, CaptureFailure> {
    content.showsImage
      ? ViewCapture.layerImage(of: content, scale: scale)
      : ViewCapture.image(of: content, scale: scale)
  }

  /// The refusal for a program that may read the tab's source but not the image the source opened,
  /// which a link can lead out of the scope. An image the system named no real path for is one no
  /// scope can be shown to hold.
  fileprivate func imageRefusal(for request: CaptureRequest) -> CaptureFailure? {
    guard let access = request.caller.readAccess, let shot else { return nil }

    if let real = shot.realPath, access.mayShow(source: real) { return nil }

    return CaptureFailure(.outsideReadScope)
  }
}
