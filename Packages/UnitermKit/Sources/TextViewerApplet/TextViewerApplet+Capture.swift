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
/// A Markdown document renders in a web view, which `cacheDisplay` leaves blank. That capture
/// returns `unsupportedContent` until the browser's snapshot route captures it.
extension TextViewerApplet: PaneCapturing {
  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    if let refusal = request.refusal(selectedTab: publishedTabs.selected) {
      completion(.failure(refusal))
      return
    }

    if content.body == .markdown {
      completion(.failure(CaptureFailure(.unsupportedContent)))
      return
    }

    let source: NSView = request.target == .tab ? content.documentArea : content

    var rendered = ViewCapture.image(of: source, scale: request.scale)

    if content.body == .pdf, case .success(let base) = rendered {
      rendered = PDFPageOverlay.draw(
        pagesOf: content.pdfView, over: base, in: source, scale: request.scale)
    }

    completion(rendered.map { CapturedImage(image: $0, scale: request.scale) })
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
    guard
      let context = CGContext(
        data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return .failure(CaptureFailure(.renderFailed)) }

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
