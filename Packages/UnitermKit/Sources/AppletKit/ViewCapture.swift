import AppKit

/// Renders an AppKit view into an image. An applet calls it for views that draw their own content.
/// It is never a default: a web view, a map view, and a Metal layer draw elsewhere, and this
/// would save a blank area for them and report success.
///
/// It draws from the live view tree, so it never returns a frame an earlier render left behind.
@MainActor
public enum ViewCapture {
  /// The most pixels one capture may hold. A bitmap past it is refused before it is made.
  public nonisolated static let maximumPixels = 50_000_000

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

  /// One drawn part of a composite, placed by its frame in the parent view's coordinates.
  public struct Layer: @unchecked Sendable {
    public let image: CGImage
    public let frame: NSRect

    public init(image: CGImage, frame: NSRect) {
      self.image = image
      self.frame = frame
    }
  }

  /// Draws `layers` in order, later ones on top, into one image of `region`. The region and every
  /// frame are in the parent's coordinates. A layer is drawn at the size its frame gives, so an
  /// image at another density is resampled. It is the route for a view that mixes kinds, such as a
  /// toolbar over a web view: the toolbar is a view capture, the page is a snapshot, and an overlay
  /// drawn above the page goes last.
  public static func composite(
    _ layers: [Layer], region: NSRect, parentIsFlipped: Bool, scale: CGFloat
  ) -> Result<CGImage, CaptureFailure> {
    guard !region.isEmpty, region.width.isFinite, region.height.isFinite, scale > 0 else {
      return .failure(CaptureFailure(.noContent))
    }

    let width = Int((region.width * scale).rounded(.up))
    let height = Int((region.height * scale).rounded(.up))

    guard width > 0, height > 0 else { return .failure(CaptureFailure(.noContent)) }

    guard width <= maximumPixels / height else { return .failure(CaptureFailure(.tooLarge)) }

    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return .failure(CaptureFailure(.renderFailed)) }

    context.interpolationQuality = .high

    for layer in layers {
      let bottom = parentIsFlipped ? region.maxY - layer.frame.maxY : layer.frame.minY - region.minY

      context.draw(
        layer.image,
        in: CGRect(
          x: (layer.frame.minX - region.minX) * scale, y: bottom * scale,
          width: layer.frame.width * scale, height: layer.frame.height * scale))
    }

    guard let image = context.makeImage() else { return .failure(CaptureFailure(.renderFailed)) }

    return .success(image)
  }

  /// Draws `view`, then `content` over `contentView`'s place, then each shown overlay above it. It is
  /// the route for a view that holds a surface it cannot draw itself, such as a terminal's Metal
  /// layer: the view capture leaves that area empty, `content` fills it, and an overlay that sits
  /// over the surface is drawn again so the surface does not cover it.
  public static func image(
    of view: NSView, laying content: CGImage, over contentView: NSView,
    above overlays: [NSView] = [],
    scale: CGFloat
  ) -> Result<CGImage, CaptureFailure> {
    let base: CGImage

    switch image(of: view, scale: scale) {
    case .success(let image): base = image
    case .failure(let failure): return .failure(failure)
    }

    func place(_ subview: NSView) -> NSRect { view.convert(subview.bounds, from: subview) }

    var layers = [
      Layer(image: base, frame: view.bounds), Layer(image: content, frame: place(contentView)),
    ]

    for overlay in overlays where !overlay.isHidden {
      if case .success(let drawn) = image(of: overlay, scale: scale) {
        layers.append(Layer(image: drawn, frame: place(overlay)))
      }
    }

    return composite(layers, region: view.bounds, parentIsFlipped: view.isFlipped, scale: scale)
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
