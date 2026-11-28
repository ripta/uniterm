import AppKit
import AppletKit

/// The image viewer captures its own view. The pane is one view with no chrome of its own, so the
/// tab's content and the pane are the same image.
///
/// The image and its tiles are raw layers with images for contents. `cacheDisplay` draws views,
/// not those layers, and would save the backdrop alone. So a pane that shows an image renders the
/// layer tree, and a pane that shows a message and its buttons renders the view hierarchy.
extension ImageViewerApplet: PaneCapturing {
  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    if let refusal = request.refusal(selectedTab: publishedTabs.selected) {
      completion(.failure(refusal))
      return
    }

    let rendered =
      content.showsImage
      ? ViewCapture.layerImage(of: content, scale: request.scale)
      : ViewCapture.image(of: content, scale: request.scale)

    completion(rendered.map { CapturedImage(image: $0, scale: request.scale) })
  }
}
