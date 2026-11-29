import AppKit
import AppletKit

/// The questions applet captures its form through its own views. The tab's content is the selected
/// form, with the answers typed so far. The pane adds the tab bar.
///
/// A program never captures a questions pane. Its tabs belong to the requesters that asked, and
/// each shows the answers the user has typed so far, which no program may read before they are
/// submitted. The pane holds no program's tabs, so a program's scope here is empty.
extension QuestionsApplet: PaneCapturing, TabScoping {
  public func tabScope(of caller: CaptureCaller) -> Set<AppletTabID> {
    caller.identity == nil ? Set(publishedTabs.all.map(\.id)) : []
  }

  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    if let refusal = request.refusal(tabs: publishedTabs)
      ?? request.scopeRefusal(
        shown: [request.tab ?? publishedTabs.selected], scope: tabScope(of: request.caller))
    {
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
