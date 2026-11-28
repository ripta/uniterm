import AppKit

/// Renders an AppKit view into an image. An applet calls it for views that draw their own content.
/// It is never a default: a web view, a map view, and a Metal layer draw elsewhere, and this
/// would save a blank area for them and report success.
///
/// It draws from the live view tree, so it never returns a frame an earlier render left behind.
@MainActor
public enum ViewCapture {
  /// The most pixels one capture may hold. A bitmap past it is refused before it is made.
  public static let maximumPixels = 50_000_000

  /// Draws `rect` of `view`, in the view's own coordinates, at `scale` pixels per point. A nil rect
  /// draws the whole view.
  ///
  /// The view may be in no window. A view that is hidden or has no size has nothing to draw.
  public static func image(of view: NSView, in rect: NSRect? = nil, scale: CGFloat)
    -> Result<CGImage, CaptureFailure>
  {
    let area = (rect ?? view.bounds).intersection(view.bounds)

    guard !area.isEmpty, area.width.isFinite, area.height.isFinite, scale > 0 else {
      return .failure(CaptureFailure(.noContent))
    }

    let width = Int((area.width * scale).rounded(.up))
    let height = Int((area.height * scale).rounded(.up))

    guard width > 0, height > 0 else { return .failure(CaptureFailure(.noContent)) }

    guard width <= maximumPixels / height else { return .failure(CaptureFailure(.tooLarge)) }

    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
        bytesPerRow: 0, bitsPerPixel: 32)
    else { return .failure(CaptureFailure(.renderFailed)) }

    rep.size = area.size

    layOut(view)
    view.cacheDisplay(in: area, to: rep)

    guard let image = rep.cgImage else { return .failure(CaptureFailure(.renderFailed)) }

    return .success(image)
  }

  /// Draws the view's layer tree at `scale` pixels per point. It is the route for a view whose
  /// content is raw layers, such as tiles with images for contents, which `cacheDisplay` leaves
  /// out. It shows what the layers hold now, and it starts no display pass of its own.
  public static func layerImage(of view: NSView, scale: CGFloat) -> Result<CGImage, CaptureFailure>
  {
    let size = view.bounds.size

    guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite, scale > 0,
      let layer = view.layer
    else { return .failure(CaptureFailure(.noContent)) }

    let width = Int((size.width * scale).rounded(.up))
    let height = Int((size.height * scale).rounded(.up))

    guard width <= maximumPixels / height else { return .failure(CaptureFailure(.tooLarge)) }

    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return .failure(CaptureFailure(.renderFailed)) }

    context.scaleBy(x: scale, y: scale)

    if view.isFlipped {
      context.translateBy(x: 0, y: size.height)
      context.scaleBy(x: 1, y: -1)
    }

    layOut(view)
    layer.render(in: context)

    guard let image = context.makeImage() else { return .failure(CaptureFailure(.renderFailed)) }

    return .success(image)
  }

  /// Lays out the view's whole tree from its root. A view's size can come from constraints that
  /// its ancestors own, so laying out the view alone leaves it at zero.
  private static func layOut(_ view: NSView) {
    var root = view

    while let parent = root.superview { root = parent }

    root.updateConstraintsForSubtreeIfNeeded()
    root.layoutSubtreeIfNeeded()
  }
}
