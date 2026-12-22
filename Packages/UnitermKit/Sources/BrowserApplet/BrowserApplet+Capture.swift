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
/// A page whose content process serves a waiting dialog is refused with `pageBlocked`, by the rule
/// in `PageWaits`. That is a page under its own dialog, or one that shares its process with another
/// tab's, such as a pop-up whose opener waits in `alert()`. The process is stopped in the dialog, and
/// `takeSnapshot` and `createPDF` do not complete until the dialog is answered. Waiting would run
/// the host's time bound out, and a late image would never be used. The refusal names the waiting
/// tab as much as the caller may be told, and carries the user's version too, for the notice the
/// user reads of a program's failure.
///
/// A program's capture shows only tabs it opened. A tab capture shows the selected tab, and a pane
/// capture also shows every title in the tab bar, so each of them must be the caller's own. The
/// scope is asked again when the page lands, since a tab the user opened meanwhile would show its
/// title in the bar.
///
/// The image is composed from what the screen showed when the command ran. The views are drawn
/// before WebKit starts, so a page that changes while the snapshot runs does not mix two moments.
extension BrowserApplet: PaneCapturing, TabScoping {
  public var capturesFullPage: Bool { true }

  /// The tabs the caller opened. The browser is never a program's source tab, so a source tab adds
  /// nothing. The user's own command has no scope.
  public func tabScope(of caller: CaptureCaller) -> Set<AppletTabID> {
    let all = publishedTabs.all.map(\.id)

    guard let identity = caller.identity else { return Set(all) }

    return Set(all.filter { tabOwners[$0] == identity })
  }

  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    if let refusal = request.refusal(tabs: publishedTabs, takesFullPage: true) {
      completion(.failure(refusal))
      return
    }

    if let refusal = request.scopeRefusal(
      shown: shownTabs(for: request), scope: tabScope(of: request.caller))
    {
      completion(.failure(refusal))
      return
    }

    if let block = pageBlock(of: tab, for: request.caller.identity) {
      let user = request.caller.identity == nil ? nil : pageBlock(of: tab, for: nil)

      completion(.failure(CaptureFailure(pageBlocked: block, user: user)))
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
      webCapture.fullPage(of: web, scale: request.scale) { [weak self] result in
        guard let self else {
          completion(.failure(CaptureFailure(.renderFailed)))
          return
        }

        if case .success = result, let refusal = self.landedRefusal(for: request) {
          completion(.failure(refusal))
          return
        }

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

    webCapture.viewport(of: web, scale: request.scale) { [weak self] result in
      switch result {
      case .failure(let failure):
        completion(.failure(failure))

      case .success(let page):
        guard let self else {
          completion(.failure(CaptureFailure(.renderFailed)))
          return
        }

        if let refusal = self.landedRefusal(for: request) {
          completion(.failure(refusal))
          return
        }

        let layers = base + [.init(image: page, frame: webFrame)] + overlays

        completion(
          ViewCapture.composite(
            layers, region: region, parentIsFlipped: isFlipped, scale: request.scale
          ).map { CapturedImage(image: $0, scale: request.scale) })
      }
    }
  }

  /// The tabs whose content or title the image shows: the tab named, or the selected one, and for a
  /// pane every tab, since the whole tab bar is in the image.
  private func shownTabs(for request: CaptureRequest) -> [AppletTabID] {
    request.target == .pane
      ? publishedTabs.all.map(\.id) : [request.tab ?? publishedTabs.selected]
  }

  /// The refusal for a capture whose scope no longer holds once the page landed, or nil. The tabs
  /// are read as they are then.
  private func landedRefusal(for request: CaptureRequest) -> CaptureFailure? {
    request.scopeRefusal(shown: shownTabs(for: request), scope: tabScope(of: request.caller))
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
