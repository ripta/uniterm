import AppKit
import AppletKit

/// The image viewer captures its own view. The pane is one view with no chrome of its own, so the
/// tab's content and the pane are the same image.
///
/// The image and its tiles are raw layers with images for contents. `cacheDisplay` draws views,
/// not those layers, and would save the backdrop alone. So a pane that shows an image renders the
/// layer tree, and a pane that shows a message and its buttons renders the view hierarchy.
///
/// A program's capture is refused when its read scope does not hold the pane's source, or the real
/// path of the image on screen. Those are the two paths the viewer's replies check before they say
/// where the image is, so a capture never shows a program what a reply withholds.
extension ImageViewerApplet: PaneCapturing {
  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    if let refusal = request.refusal(tabs: publishedTabs) {
      completion(.failure(refusal))
      return
    }

    if let refusal = readRefusal(for: request) ?? imageRefusal(for: request) {
      completion(.failure(refusal))
      return
    }

    let rendered = renderingCapture(request) {
      content.showsImage
        ? ViewCapture.layerImage(of: content, scale: request.scale)
        : ViewCapture.image(of: content, scale: request.scale)
    }

    completion(rendered.map { CapturedImage(image: $0, scale: request.scale) })
  }
}

extension ImageViewerApplet {
  /// The refusal for a program that may read the pane's source but not the image the source opened,
  /// which a link can lead out of the scope.
  fileprivate func imageRefusal(for request: CaptureRequest) -> CaptureFailure? {
    guard let access = request.caller.readAccess, let real = shot?.realPath,
      !access.mayShow(source: real)
    else { return nil }

    return CaptureFailure(.outsideReadScope)
  }
}
