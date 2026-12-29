import AppKit
import AppletKit
import PDFKit

/// The text viewer captures plain text, RTF and Word text, and PDF through its own views. The
/// tab's content is the document area, or the message that stands in for it. It leaves out the find
/// bar and the contents sidebar. The pane is the whole view, with both.
///
/// PDFKit draws a page's content in tiles of its own, and `cacheDisplay` of the view leaves the
/// pages white, with their text missing. So the capture draws the view, then draws each visible page
/// over it from the page itself. A selection or a find highlight is the view's overlay, and the
/// pages cover it.
///
/// A Markdown document renders in a web view, which `cacheDisplay` leaves blank. That capture takes
/// the browser's viewport snapshot of the page and draws it over the view capture of the rest, so
/// the find bar and the sidebar of a pane capture stay. The page is the viewport, as the user sees
/// it. A document that has not rendered yet has nothing to show, and is refused instead of saved as
/// a white page. The full page is the browser's alone.
extension TextViewerApplet: PaneCapturing {
  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    if let refusal = request.refusal(tabs: publishedTabs) ?? readRefusal(for: request) {
      completion(.failure(refusal))
      return
    }

    let source: NSView = request.target == .tab ? content.documentArea : container

    if content.body == .markdown {
      captureMarkdown(request, source: source, completion: completion)
      return
    }

    var rendered = renderingCapture(request) {
      ViewCapture.image(of: source, scale: request.scale)
    }

    if content.body == .pdf, case .success(let base) = rendered {
      rendered = renderingCapture(request) {
        PDFPageOverlay.draw(
          pagesOf: content.pdfView, over: base, in: source, scale: request.scale)
      }
    }

    completion(rendered.map { CapturedImage(image: $0, scale: request.scale) })
  }
}

extension TextViewerApplet {
  fileprivate func captureMarkdown(
    _ request: CaptureRequest, source: NSView,
    completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    guard let markdown = content.markdownView, markdown.isRendered else {
      completion(.failure(CaptureFailure(.noContent)))
      return
    }

    // The tab whose page is drawn, and the path of the document in it. The user can switch tabs, or
    // another file take the document's place, before the page has drawn.
    let drawn = selected
    let drawnPath = drawn.record.path

    if let refusal = drawnRefusal(for: request, of: drawn, at: drawnPath) {
      completion(.failure(refusal))
      return
    }

    let base: CGImage

    switch renderingCapture(request, { ViewCapture.image(of: source, scale: request.scale) }) {
    case .success(let image): base = image
    case .failure(let failure):
      completion(.failure(failure))
      return
    }

    let web = markdown.webView
    let frame = source.convert(web.bounds, from: web)

    webCapture.viewport(of: web, scale: request.scale) { [weak self] result in
      guard let self else {
        completion(.failure(CaptureFailure(.renderFailed)))
        return
      }

      switch result {
      case .failure(let failure):
        completion(.failure(failure))

      case .success(let page):
        // The file may have been replaced while the page drew, and an image read, so the scope is
        // asked again.
        if let refusal = self.readRefusal(for: request)
          ?? self.drawnRefusal(for: request, of: drawn, at: drawnPath)
        {
          completion(.failure(refusal))
          return
        }

        let layers = [
          ViewCapture.Layer(image: base, frame: source.bounds),
          ViewCapture.Layer(image: page, frame: frame),
        ]

        completion(
          ViewCapture.composite(
            layers, region: source.bounds, parentIsFlipped: source.isFlipped,
            scale: request.scale
          ).map { CapturedImage(image: $0, scale: request.scale) })
      }
    }
  }
}

extension TextViewerApplet {
  /// The refusal for a program whose read scope does not hold every file read for the page being
  /// drawn, or nil. A document may name images above its folder or through links. Only the pixels
  /// show them, so the program may still read the document's text and title.
  ///
  /// `drawn` was the path of the tab's document when the capture began. What was read for it is
  /// judged beside what was read for the path the tab has now, since either may be in the picture.
  fileprivate func drawnRefusal(
    for request: CaptureRequest, of tab: TextTab, at drawn: String?
  ) -> CaptureFailure? {
    guard let access = request.caller.readAccess else { return nil }

    let read = [drawn, tab.record.path].flatMap { path in
      tab.readTrail.realPaths(of: path) + tab.imageTrail.realPaths(of: path)
    }

    return read.allSatisfy { access.mayShow(source: $0) }
      ? nil : CaptureFailure(.outsideReadScope)
  }
}

/// Draws the pages a PDF view shows over an image of the view.
@MainActor
enum PDFPageOverlay {
  /// The most pixels one page's image may hold. A page zoomed past it draws softer, not larger.
  static let pagePixelLimit = 32_000_000

  static func draw(
    pagesOf pdfView: PDFView, over base: CGImage, in source: NSView, scale: CGFloat
  ) -> Result<CGImage, CaptureFailure> {
    let context: CGContext

    switch BitmapContext.make(width: base.width, height: base.height) {
    case .success(let made): context = made
    case .failure(let failure): return .failure(failure)
    }

    context.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))

    let height = source.bounds.height

    for page in pdfView.visiblePages {
      let inView = pdfView.convert(page.bounds(for: .cropBox), from: page)
      let inSource = source.convert(inView, from: pdfView)

      guard inSource.width > 0, inSource.height > 0, inSource.intersects(source.bounds) else {
        continue
      }

      let area = Double(inSource.width * scale) * Double(inSource.height * scale)
      let shrink = area > Double(pagePixelLimit) ? (Double(pagePixelLimit) / area).squareRoot() : 1
      let size = NSSize(
        width: (inSource.width * scale * shrink).rounded(),
        height: (inSource.height * scale * shrink).rounded())

      guard size.width >= 1, size.height >= 1,
        let image = page.thumbnail(of: size, for: .cropBox)
          .cgImage(forProposedRect: nil, context: nil, hints: nil)
      else { continue }

      let bottom = source.isFlipped ? height - inSource.maxY : inSource.minY

      context.draw(
        image,
        in: CGRect(
          x: inSource.minX * scale, y: bottom * scale, width: inSource.width * scale,
          height: inSource.height * scale))
    }

    guard let result = context.makeImage() else { return .failure(CaptureFailure(.renderFailed)) }

    return .success(result)
  }
}
