import CoreGraphics
import DocumentWire
import Foundation

/// Draws one page of a PDF as raw pixels with CoreGraphics alone.
///
/// The page is drawn on white, in the fixed pixel format the wire carries: four bytes each, red,
/// green, blue, and alpha, with alpha premultiplied, in sRGB. The transform is computed here from
/// the crop box and the page's rotation, so a page with a crop box or a turned page fits the box the
/// app asked for with no help from a viewer.
enum PDFPageReader {
  /// The page, counted from 1, drawn to fit inside `width` by `height` pixels. The picture keeps
  /// the page's shape, so one side is usually shorter than the box.
  static func draw(
    _ file: MappedDocument, page number: Int, width: Int, height: Int, maxPixels: Int
  ) throws -> RawImage {
    guard width > 0, height > 0, number >= 1 else {
      throw DocumentFailure(kind: .unreadable, text: "The page box is not usable.")
    }

    return try file.data.withUnsafeBytes { bytes in
      guard let base = bytes.baseAddress,
        let provider = CGDataProvider(
          dataInfo: nil, data: base, size: bytes.count, releaseData: { _, _, _ in }),
        let document = CGPDFDocument(provider)
      else { throw DocumentFailure(kind: .unreadable, text: "The file is not a PDF.") }

      guard !document.isEncrypted || document.isUnlocked else {
        throw DocumentFailure(kind: .unreadable, text: "The PDF is locked.")
      }

      guard number <= document.numberOfPages, let page = document.page(at: number) else {
        throw DocumentFailure(kind: .unreadable, text: "The PDF has no such page.")
      }

      return try render(page, width: width, height: height, maxPixels: maxPixels)
    }
  }

  /// The page's size as shown, and the transform from the crop box to a drawing of that size.
  struct Placement: Equatable {
    var box: CGRect
    var rotation: Int
    var shown: CGSize

    /// The rotation as a multiple of 90, turned clockwise. Anything else draws unturned.
    static func normalized(_ degrees: Int) -> Int {
      let turned = ((degrees % 360) + 360) % 360

      return turned % 90 == 0 ? turned : 0
    }

    init?(box: CGRect, rotation: Int) {
      let box = box.standardized

      guard box.width.isFinite, box.height.isFinite, box.origin.x.isFinite, box.origin.y.isFinite,
        box.width >= 1, box.height >= 1
      else { return nil }

      self.box = box
      self.rotation = Self.normalized(rotation)

      let turnsSides = self.rotation == 90 || self.rotation == 270

      shown = turnsSides ? CGSize(width: box.height, height: box.width) : box.size
    }

    /// Maps page space, with the crop box's corner at the origin, to the page as shown.
    var turn: CGAffineTransform {
      switch rotation {
      case 90: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: box.width)
      case 180: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: box.width, ty: box.height)
      case 270: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: box.height, ty: 0)
      default: return .identity
      }
    }
  }

  /// The pixel size that fits the shown page inside the box and the pixel cap.
  static func fit(_ shown: CGSize, width: Int, height: Int, maxPixels: Int) -> (
    width: Int, height: Int
  )? {
    var scale = min(Double(width) / shown.width, Double(height) / shown.height)
    let area = shown.width * shown.height * scale * scale

    if area > Double(maxPixels) { scale *= (Double(maxPixels) / area).squareRoot() }

    var fitted = (
      width: min(width, max(1, Int((shown.width * scale).rounded()))),
      height: min(height, max(1, Int((shown.height * scale).rounded())))
    )

    while fitted.width * fitted.height > maxPixels {
      fitted.width = max(1, fitted.width - 1)
      fitted.height = max(1, fitted.height - 1)

      if fitted.width == 1 && fitted.height == 1 { break }
    }

    guard fitted.width * fitted.height <= maxPixels, scale.isFinite, scale > 0 else { return nil }

    return fitted
  }

  private static func render(
    _ page: CGPDFPage, width: Int, height: Int, maxPixels: Int
  ) throws -> RawImage {
    guard
      let placement = Placement(box: page.getBoxRect(.cropBox), rotation: Int(page.rotationAngle))
    else { throw DocumentFailure(kind: .unreadable, text: "The page has no usable size.") }

    guard
      let size = fit(placement.shown, width: width, height: height, maxPixels: maxPixels),
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
        bytesPerRow: size.width * DocumentProtocol.bytesPerPixel, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw DocumentFailure(kind: .unreadable, text: "The page could not be drawn.") }

    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))

    context.interpolationQuality = .high
    context.scaleBy(
      x: CGFloat(size.width) / placement.shown.width,
      y: CGFloat(size.height) / placement.shown.height)
    context.concatenate(placement.turn)
    context.translateBy(x: -placement.box.minX, y: -placement.box.minY)
    context.clip(to: placement.box)
    context.drawPDFPage(page)

    guard let pixels = context.data else {
      throw DocumentFailure(kind: .unreadable, text: "The page could not be drawn.")
    }

    let count = size.width * size.height * DocumentProtocol.bytesPerPixel

    return RawImage(
      width: size.width, height: size.height, pixels: Data(bytes: pixels, count: count))
  }
}
