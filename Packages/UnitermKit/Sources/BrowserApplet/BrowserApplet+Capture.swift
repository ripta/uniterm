import AppKit
import AppletKit

/// The browser captures its selected tab through WebKit, and draws its own views around the page.
///
/// A web view draws in a process of its own, so a view capture of it is blank. The page comes from
/// `takeSnapshot`, which gives the viewport. The full page comes from a PDF of the content size,
/// since `takeSnapshot` leaves everything past the viewport blank. See `WebPageCapture`.
///
/// The tab's content is the page with whatever covers it: the error page, or a page dialog. It
/// leaves out the tab bar and the toolbar. The pane is the whole view, with both. The error page is
/// a native view above the page, so the capture draws it over the snapshot, and the image shows
/// what the screen shows.
///
/// A full page capture while the error page covers the page returns the tab capture. The document
/// is not what the screen shows then, and an overlay pinned to the top of a long image is neither.
///
/// A tab that has loaded nothing has no page to capture. WebKit fails a snapshot of one, so every
/// target is refused with `noContent` instead of an image of nothing. A tab whose first load failed
/// shows the error page, which is a capture of its own, so it is not refused.
///
/// A page that waits on one of its own dialogs is refused with `pageBlocked`. The page's process is
/// stopped in the dialog, and `takeSnapshot` and `createPDF` do not complete until the dialog is
/// answered. Waiting would run the host's time bound out, and a late image would never be used.
///
/// The image is composed from what the screen showed when the command ran. The views are drawn
/// before WebKit starts, so a page that changes while the snapshot runs does not mix two moments.
extension BrowserApplet: PaneCapturing {
  public var capturesFullPage: Bool { true }

  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    if let refusal = request.refusal(selectedTab: publishedTabs.selected, takesFullPage: true) {
      completion(.failure(refusal))
      return
    }

    guard dialogs.first(for: tab) == nil else {
      completion(.failure(CaptureFailure(.pageBlocked)))
      return
    }

    let web = tab.webView

    guard web.url != nil || !content.errorPage.isHidden else {
      completion(.failure(CaptureFailure(.noContent)))
      return
    }

    content.layoutSubtreeIfNeeded()
    let overlays = overlayLayers(scale: request.scale)

    if request.target == .fullPage, overlays.isEmpty {
      webCapture.fullPage(of: web, scale: request.scale) { result in
        completion(
          result.map {
            CapturedImage(image: $0.image, scale: request.scale, isClamped: $0.isClamped)
          })
      }

      return
    }

    let webFrame = web.frame
    let isFlipped = content.isFlipped
    let region =
      request.target == .pane
      ? content.bounds : webFrame.intersection(content.bounds)

    var base: [ViewCapture.Layer] = []

    if request.target == .pane {
      switch ViewCapture.image(of: content, scale: request.scale) {
      case .success(let image): base.append(.init(image: image, frame: content.bounds))
      case .failure(let failure):
        completion(.failure(failure))
        return
      }
    }

    webCapture.viewport(of: web, scale: request.scale) { result in
      switch result {
      case .failure(let failure):
        completion(.failure(failure))

      case .success(let page):
        let layers = base + [.init(image: page, frame: webFrame)] + overlays

        completion(
          ViewCapture.composite(
            layers, region: region, parentIsFlipped: isFlipped, scale: request.scale
          ).map { CapturedImage(image: $0, scale: request.scale) })
      }
    }
  }

  /// The error page, drawn as it shows now. A view that is hidden or empty contributes nothing.
  private func overlayLayers(scale: CGFloat) -> [ViewCapture.Layer] {
    [content.errorPage].compactMap { overlay in
      guard !overlay.isHidden,
        case .success(let image) = ViewCapture.image(of: overlay, scale: scale)
      else { return nil }

      return ViewCapture.Layer(image: image, frame: overlay.frame)
    }
  }
}
