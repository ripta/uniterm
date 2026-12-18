import AppKit
import AppletKit

/// The canvas captures through the view hierarchy. The scene draws in the view's own `draw(_:)`,
/// so a view capture holds it, with the marker for an earlier run when it shows. The pane has one
/// tab and no chrome of its own, so the tab and the pane are the same image. The canvas shows no
/// file of the user's, so a program's capture needs only the capture power, which the host checks.
extension CanvasApplet: PaneCapturing {
  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    if let refusal = request.refusal(tabs: publishedTabs) {
      completion(.failure(refusal))
      return
    }

    completion(
      ViewCapture.image(of: canvas, scale: request.scale).map {
        CapturedImage(image: $0, scale: request.scale)
      })
  }
}
