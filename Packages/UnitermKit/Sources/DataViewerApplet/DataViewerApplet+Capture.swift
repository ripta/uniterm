import AppKit
import AppletKit

/// The data viewer captures its table through its own views. The tab's content is the table, or
/// the message that stands in for it. The pane adds the tab bar, the file row, the filter and find
/// rows, and the sheet picker. A pane capture draws a blank title for each tab whose file the
/// caller may not read.
extension DataViewerApplet: PaneCapturing {
  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    if let refusal = request.refusal(tabs: publishedTabs) ?? readRefusal(for: request) {
      completion(.failure(refusal))
      return
    }

    let rendered = renderingCapture(request) {
      request.target == .tab
        ? content.contentImage(scale: request.scale)
        : ViewCapture.image(of: container, scale: request.scale)
    }

    completion(rendered.map { CapturedImage(image: $0, scale: request.scale) })
  }
}
