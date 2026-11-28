import AppKit
import AppletKit
import WebKit

/// The size a full page capture settles on, after the pixel limits cut it.
///
/// A page reports its own content size, so the number is untrusted. Both limits apply before any
/// bitmap exists. A page that passes them is cropped to its top left, never scaled down and never
/// refused. The top of a page is what a reader looks for, and a scaled image of a long page is too
/// small to read.
public struct FullPageGeometry: Equatable, Sendable {
  /// The most pixels one full page image may hold. It is the view capture's limit.
  public static let maximumPixels = ViewCapture.maximumPixels

  /// The most pixels one side may hold. Without it a very wide page would pass the area limit as a
  /// sliver one pixel high.
  public static let maximumSide = 16_384

  /// The part of the page that is captured, in points from the top left.
  public let rect: CGRect

  public let pixelWidth: Int
  public let pixelHeight: Int

  /// True when the page held more than `rect` shows.
  public let isClamped: Bool

  /// The geometry for a page of `content` points at `scale` pixels per point, or the reason there
  /// is none.
  public static func make(
    content: CGSize, scale: CGFloat, maximumPixels: Int = FullPageGeometry.maximumPixels,
    maximumSide: Int = FullPageGeometry.maximumSide
  ) -> Result<FullPageGeometry, CaptureFailure> {
    guard content.width.isFinite, content.height.isFinite, scale.isFinite, scale > 0 else {
      return .failure(CaptureFailure(.renderFailed))
    }

    guard content.width > 0, content.height > 0 else {
      return .failure(CaptureFailure(.noContent))
    }

    let wantedWidth = (Double(content.width) * Double(scale)).rounded(.up)
    let wantedHeight = (Double(content.height) * Double(scale)).rounded(.up)
    let width = min(wantedWidth, Double(maximumSide))
    let rows = (Double(maximumPixels) / width).rounded(.down)
    let height = min(wantedHeight, Double(maximumSide), rows)

    guard width >= 1, height >= 1 else { return .failure(CaptureFailure(.tooLarge)) }

    let pixelWidth = Int(width)
    let pixelHeight = Int(height)

    return .success(
      FullPageGeometry(
        rect: CGRect(
          x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale),
        pixelWidth: pixelWidth, pixelHeight: pixelHeight,
        isClamped: width < wantedWidth || height < wantedHeight))
  }
}

/// How the browser and the Markdown viewer take an image of a web view.
///
/// The viewport comes from `takeSnapshot`. A full page cannot: with a rect past the viewport,
/// `takeSnapshot` returns the visible part and leaves the rest blank. So the full page route reads
/// the content size, asks WebKit for a PDF of that rect, and rasterizes the PDF off the main thread.
/// The PDF holds fixed, transformed, and canvas layers where the page draws them.
///
/// The steps that touch WebKit are closures, so a test stands in for a snapshot that never
/// completes, or one that completes late.
@MainActor
public struct WebPageCapture {
  public typealias ImageDone = @MainActor (CGImage?) -> Void
  public typealias FullPageResult = Result<(image: CGImage, isClamped: Bool), CaptureFailure>

  /// The visible part of the web view, at the screen's density.
  public var snapshot: @MainActor (WKWebView, @escaping ImageDone) -> Void

  /// The size of the page's whole document in points, read in a world the page cannot reach.
  public var contentSize: @MainActor (WKWebView, @escaping @MainActor (CGSize?) -> Void) -> Void

  /// A PDF of `rect`, in points from the page's top left.
  public var pdf: @MainActor (WKWebView, CGRect, @escaping @MainActor (Data?) -> Void) -> Void

  public var maximumPixels = FullPageGeometry.maximumPixels
  public var maximumSide = FullPageGeometry.maximumSide

  public init(
    snapshot: @escaping @MainActor (WKWebView, @escaping ImageDone) -> Void,
    contentSize: @escaping @MainActor (WKWebView, @escaping @MainActor (CGSize?) -> Void) -> Void,
    pdf: @escaping @MainActor (WKWebView, CGRect, @escaping @MainActor (Data?) -> Void) -> Void
  ) {
    self.snapshot = snapshot
    self.contentSize = contentSize
    self.pdf = pdf
  }

  static let world = WKContentWorld.world(name: "uniterm.capture")

  private static let sizeScript = """
    [Math.max(document.documentElement.scrollWidth, document.body ? document.body.scrollWidth : 0),
     Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0)]
    """

  public static let live = WebPageCapture(
    snapshot: { web, done in
      let configuration = WKSnapshotConfiguration()
      configuration.snapshotWidth = NSNumber(value: Double(web.bounds.width))

      web.takeSnapshot(with: configuration) { image, _ in
        done(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
      }
    },
    contentSize: { web, done in
      web.evaluateJavaScript(sizeScript, in: nil, in: world) { result in
        guard case .success(let value) = result, let numbers = value as? [NSNumber],
          numbers.count == 2
        else {
          done(nil)
          return
        }

        done(CGSize(width: numbers[0].doubleValue, height: numbers[1].doubleValue))
      }
    },
    pdf: { web, rect, done in
      let configuration = WKPDFConfiguration()
      configuration.rect = rect

      web.createPDF(configuration: configuration) { result in
        done(try? result.get())
      }
    })

  // MARK: Viewport

  /// The visible part of the web view. The pixel area is checked before WebKit renders.
  public func viewport(
    of web: WKWebView, scale: CGFloat,
    completion: @escaping @MainActor (Result<CGImage, CaptureFailure>) -> Void
  ) {
    let size = web.bounds.size

    guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else {
      completion(.failure(CaptureFailure(.noContent)))
      return
    }

    let density = Double(max(scale, web.window?.backingScaleFactor ?? scale))
    let area = Double(size.width) * density * Double(size.height) * density

    guard area <= Double(ViewCapture.maximumPixels) else {
      completion(.failure(CaptureFailure(.tooLarge)))
      return
    }

    snapshot(web) { image in
      guard let image else {
        completion(.failure(CaptureFailure(.renderFailed)))
        return
      }

      completion(.success(image))
    }
  }

  // MARK: Full page

  /// The whole document, cropped to the pixel limits. `isClamped` is true when it was cut.
  public func fullPage(
    of web: WKWebView, scale: CGFloat,
    completion: @escaping @MainActor (FullPageResult) -> Void
  ) {
    let limits = (pixels: maximumPixels, side: maximumSide)
    let pdf = pdf

    contentSize(web) { size in
      guard let size else {
        completion(.failure(CaptureFailure(.renderFailed)))
        return
      }

      switch FullPageGeometry.make(
        content: size, scale: scale, maximumPixels: limits.pixels, maximumSide: limits.side)
      {
      case .failure(let failure):
        completion(.failure(failure))

      case .success(let geometry):
        pdf(web, geometry.rect) { data in
          guard let data else {
            completion(.failure(CaptureFailure(.renderFailed)))
            return
          }

          Task { @MainActor in
            let image = await Task.detached(priority: .userInitiated) {
              PDFRasterizer.image(of: data, geometry: geometry, scale: scale).map(
                CapturedImage.Box.init)
            }.value

            guard let image else {
              completion(.failure(CaptureFailure(.renderFailed)))
              return
            }

            completion(.success((image.image, geometry.isClamped)))
          }
        }
      }
    }
  }
}

extension CapturedImage {
  /// Carries an image from the task that drew it back to the main thread.
  struct Box: @unchecked Sendable {
    let image: CGImage
  }
}

/// Draws a PDF into a bitmap of known size. It holds no state and runs on any thread.
enum PDFRasterizer {
  /// The pages stacked top to bottom on white, as a page shows on screen. WebKit is asked for one
  /// rect, so one page is expected. Stacking keeps a second page in the image if one arrives.
  static func image(of data: Data, geometry: FullPageGeometry, scale: CGFloat) -> CGImage? {
    guard let provider = CGDataProvider(data: data as CFData),
      let document = CGPDFDocument(provider), document.numberOfPages >= 1,
      let context = CGContext(
        data: nil, width: geometry.pixelWidth, height: geometry.pixelHeight, bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }

    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: geometry.pixelWidth, height: geometry.pixelHeight))
    context.scaleBy(x: scale, y: scale)

    var top = CGFloat(geometry.pixelHeight) / scale

    for number in 1...document.numberOfPages {
      guard let page = document.page(at: number) else { continue }

      let box = page.getBoxRect(.mediaBox)

      context.saveGState()
      context.translateBy(x: -box.minX, y: top - box.height - box.minY)
      context.clip(to: box)
      context.drawPDFPage(page)
      context.restoreGState()

      top -= box.height

      if top <= 0 { break }
    }

    return context.makeImage()
  }
}
