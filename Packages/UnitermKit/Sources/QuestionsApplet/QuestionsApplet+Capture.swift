import AppKit
import AppletKit

/// The questions applet captures its form through its own views. The tab's content is the selected
/// form, with the answers typed so far. The pane adds the tab bar.
extension QuestionsApplet: PaneCapturing {
  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    if let refusal = request.refusal(selectedTab: publishedTabs.selected) {
      completion(.failure(refusal))
      return
    }

    let rendered =
      request.target == .tab
      ? content.contentImage(scale: request.scale)
      : ViewCapture.image(of: content, scale: request.scale)

    completion(rendered.map { CapturedImage(image: $0, scale: request.scale) })
  }
}
